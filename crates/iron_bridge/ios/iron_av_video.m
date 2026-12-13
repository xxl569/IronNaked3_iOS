// 《鉄と裸III》iOS 原生 H.264 MP4 硬解桥接（AVPlayer + AVPlayerItemVideoOutput）
// - 锁定 kCVPixelFormatType_32BGRA 输出，按 30fps 抽帧拷贝至 Rust 预分配 RGBA8 缓冲；
// - 严格处理 CVPixelBuffer bytesPerRow 步长对齐，零对象泄漏；
// - pause() 立即暂停并摘除 VideoOutput 释放解码缓冲，防 iPhone 8 Plus (3GB RAM) Jetsam 查杀。

#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>
#import <CoreMedia/CoreMedia.h>
#import <QuartzCore/QuartzCore.h>
#import <stdint.h>
#import <string.h>

@interface IronAvVideoController : NSObject
@property (nonatomic, strong) AVPlayer *player;
@property (nonatomic, strong) AVPlayerItem *item;
@property (nonatomic, strong) AVPlayerItemVideoOutput *videoOutput;
@property (nonatomic, strong) id endObserver;
@property (nonatomic, copy) NSString *currentPath;
@property (nonatomic, assign) BOOL loopEnabled;
@property (nonatomic, assign) BOOL paused;
@property (nonatomic, assign) float volume;
@property (nonatomic, assign) CFTimeInterval lastCopyHostTime;
@end

@implementation IronAvVideoController

- (instancetype)init {
    self = [super init];
    if (self) {
        _volume = 0.9f;
        _loopEnabled = YES;
        _paused = NO;
        _lastCopyHostTime = 0.0;
    }
    return self;
}

- (NSDictionary *)pixelBufferAttributes {
    return @{
        (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
    };
}

- (void)detachOutputLocked {
    if (self.item != nil && self.videoOutput != nil) {
        [self.item removeOutput:self.videoOutput];
    }
    self.videoOutput = nil;
}

- (void)attachOutputLocked {
    if (self.item == nil) {
        return;
    }
    if (self.videoOutput == nil) {
        AVPlayerItemVideoOutput *output =
            [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:[self pixelBufferAttributes]];
        output.suppressesPlayerRendering = YES;
        [self.item addOutput:output];
        self.videoOutput = output;
    }
}

- (void)stop {
    @synchronized (self) {
        if (self.endObserver != nil) {
            [[NSNotificationCenter defaultCenter] removeObserver:self.endObserver];
            self.endObserver = nil;
        }
        if (self.player != nil) {
            [self.player pause];
            [self.player replaceCurrentItemWithPlayerItem:nil];
        }
        [self detachOutputLocked];
        self.item = nil;
        self.player = nil;
        self.currentPath = nil;
        self.paused = NO;
        self.lastCopyHostTime = 0.0;
    }
}

- (BOOL)playPath:(NSString *)path loop:(BOOL)loopPlay {
    if (path == nil || path.length == 0) {
        [self stop];
        return NO;
    }
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        return NO;
    }

    @synchronized (self) {
        [self stop];
        self.currentPath = path;
        self.loopEnabled = loopPlay;
        self.paused = NO;

        NSURL *url = [NSURL fileURLWithPath:path];
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:nil];
        AVPlayerItem *playerItem = [AVPlayerItem playerItemWithAsset:asset];
        // 限制前向预缓冲为 1.0 秒，控制 720p H.264 解码内存水位
        playerItem.preferredForwardBufferDuration = 1.0;

        AVPlayer *player = [AVPlayer playerWithPlayerItem:playerItem];
        player.actionAtItemEnd = AVPlayerActionAtItemEndNone;
        player.volume = self.volume;
        player.automaticallyWaitsToMinimizeStalling = NO;

        self.item = playerItem;
        self.player = player;
        [self attachOutputLocked];

        __weak typeof(self) weakSelf = self;
        self.endObserver = [[NSNotificationCenter defaultCenter]
            addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
                        object:playerItem
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification * _Nonnull note) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (strongSelf == nil || !strongSelf.loopEnabled || strongSelf.paused) {
                return;
            }
            @synchronized (strongSelf) {
                if (strongSelf.player != nil && strongSelf.item == note.object) {
                    [strongSelf.player seekToTime:kCMTimeZero
                                  toleranceBefore:kCMTimeZero
                                   toleranceAfter:kCMTimeZero
                                completionHandler:^(BOOL finished) {
                        if (finished && !strongSelf.paused && strongSelf.player != nil) {
                            [strongSelf.player play];
                        }
                    }];
                }
            }
        }];

        [self.player play];
        return YES;
    }
}

- (void)pause {
    @synchronized (self) {
        self.paused = YES;
        if (self.player != nil) {
            [self.player pause];
        }
        // 切后台或暂停时立即摘除 VideoOutput，促使底层 VideoToolbox 释放帧缓冲
        [self detachOutputLocked];
    }
}

- (void)resume {
    @synchronized (self) {
        if (!self.paused) {
            return;
        }
        self.paused = NO;
        if (self.player != nil && self.item != nil) {
            [self attachOutputLocked];
            self.player.volume = self.volume;
            [self.player play];
        }
    }
}

- (void)setPlayerVolume:(float)vol {
    if (vol < 0.0f) vol = 0.0f;
    if (vol > 1.0f) vol = 1.0f;
    @synchronized (self) {
        self.volume = vol;
        if (self.player != nil) {
            self.player.volume = vol;
        }
    }
}

- (int32_t)copyFrameRgba:(uint8_t *)outRgba
                maxBytes:(uint32_t)maxBytes
                    outW:(uint32_t *)outW
                    outH:(uint32_t *)outH {
    if (outRgba == NULL || outW == NULL || outH == NULL) {
        return 0;
    }

    @synchronized (self) {
        if (self.paused || self.player == nil || self.videoOutput == nil) {
            return 0;
        }

        // 限制最高 30fps 抽帧，防止 60Hz 刷新下浪费 CPU/GPU 带宽
        CFTimeInterval nowHost = CACurrentMediaTime();
        if (nowHost - self.lastCopyHostTime < (1.0 / 32.0)) {
            return 0;
        }

        CMTime itemTime = [self.videoOutput itemTimeForHostTime:nowHost];
        if (!CMTIME_IS_VALID(itemTime) || ![self.videoOutput hasNewPixelBufferForItemTime:itemTime]) {
            return 0;
        }

        CVPixelBufferRef pixelBuffer = [self.videoOutput copyPixelBufferForItemTime:itemTime itemTimeForDisplay:NULL];
        if (pixelBuffer == NULL) {
            return 0;
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
        size_t w = CVPixelBufferGetWidth(pixelBuffer);
        size_t h = CVPixelBufferGetHeight(pixelBuffer);
        size_t bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer);
        const uint8_t *srcBase = (const uint8_t *)CVPixelBufferGetBaseAddress(pixelBuffer);

        size_t needed = w * h * 4;
        int32_t copied = 0;
        if (srcBase != NULL && w > 0 && h > 0 && needed <= (size_t)maxBytes) {
            for (size_t y = 0; y < h; y++) {
                const uint8_t *srcRow = srcBase + y * bytesPerRow;
                uint8_t *dstRow = outRgba + y * w * 4;
                for (size_t x = 0; x < w; x++) {
                    size_t o = x * 4;
                    dstRow[o + 0] = srcRow[o + 2]; // R <- B
                    dstRow[o + 1] = srcRow[o + 1]; // G <- G
                    dstRow[o + 2] = srcRow[o + 0]; // B <- R
                    dstRow[o + 3] = 255;           // A 固定不透明
                }
            }
            *outW = (uint32_t)w;
            *outH = (uint32_t)h;
            self.lastCopyHostTime = nowHost;
            copied = 1;
        }

        CVPixelBufferUnlockBaseAddress(pixelBuffer, kCVPixelBufferLock_ReadOnly);
        CVPixelBufferRelease(pixelBuffer);
        return copied;
    }
}

- (void)dealloc {
    [self stop];
}

@end

// === C ABI 导出供 Rust iron_bridge 静态链接调用 ===

void *iron_av_create(void) {
    @autoreleasepool {
        IronAvVideoController *ctrl = [[IronAvVideoController alloc] init];
        return (__bridge_retained void *)ctrl;
    }
}

void iron_av_destroy(void *ctx) {
    if (ctx == NULL) return;
    @autoreleasepool {
        IronAvVideoController *ctrl = (__bridge_transfer IronAvVideoController *)ctx;
        [ctrl stop];
        ctrl = nil;
    }
}

int32_t iron_av_play(void *ctx, const char *path_utf8, int32_t loop_play) {
    if (ctx == NULL || path_utf8 == NULL) return 0;
    @autoreleasepool {
        IronAvVideoController *ctrl = (__bridge IronAvVideoController *)ctx;
        NSString *nsPath = [NSString stringWithUTF8String:path_utf8];
        return [ctrl playPath:nsPath loop:(loop_play != 0)] ? 1 : 0;
    }
}

void iron_av_stop(void *ctx) {
    if (ctx == NULL) return;
    @autoreleasepool {
        IronAvVideoController *ctrl = (__bridge IronAvVideoController *)ctx;
        [ctrl stop];
    }
}

void iron_av_pause(void *ctx) {
    if (ctx == NULL) return;
    @autoreleasepool {
        IronAvVideoController *ctrl = (__bridge IronAvVideoController *)ctx;
        [ctrl pause];
    }
}

void iron_av_resume(void *ctx) {
    if (ctx == NULL) return;
    @autoreleasepool {
        IronAvVideoController *ctrl = (__bridge IronAvVideoController *)ctx;
        [ctrl resume];
    }
}

void iron_av_set_volume(void *ctx, float volume) {
    if (ctx == NULL) return;
    @autoreleasepool {
        IronAvVideoController *ctrl = (__bridge IronAvVideoController *)ctx;
        [ctrl setPlayerVolume:volume];
    }
}

int32_t iron_av_copy_frame_rgba(
    void *ctx,
    uint8_t *out_rgba,
    uint32_t max_bytes,
    uint32_t *out_w,
    uint32_t *out_h
) {
    if (ctx == NULL) return 0;
    @autoreleasepool {
        IronAvVideoController *ctrl = (__bridge IronAvVideoController *)ctx;
        return [ctrl copyFrameRgba:out_rgba maxBytes:max_bytes outW:out_w outH:out_h];
    }
}
