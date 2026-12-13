//! 64MB 严格水位 LRU 图像解码缓存 + 1280x720 内存内多层 RGBA8 合成器（Dirty Flag 复用）。

use crate::tables::SystemTables;
use crate::vpak::{VpakEntry, VpakReader};
use crate::{IronError, IronResult};
use std::collections::{HashMap, VecDeque};

pub const STAGE_WIDTH: u32 = 1280;
pub const STAGE_HEIGHT: u32 = 720;
pub const STAGE_RGBA_BYTES: usize = (STAGE_WIDTH as usize) * (STAGE_HEIGHT as usize) * 4;
/// 师父裁决红线：Rust CPU 解码缓冲上限 <= 64MB（iPhone 8 Plus 3GB RAM 保活）。
pub const DEFAULT_CPU_LRU_BYTES: usize = 64 * 1024 * 1024;

/// 已解码的 Top-Down RGBA8 图层切片。
#[derive(Debug, Clone)]
pub struct DecodedImage {
    pub canvas_w: u16,
    pub canvas_h: u16,
    pub dst_x: u16,
    pub dst_y: u16,
    pub w: u16,
    pub h: u16,
    pub is_empty: bool,
    /// 长度 = w * h * 4（空图为空 Vec）。
    pub rgba: Vec<u8>,
}

impl DecodedImage {
    pub fn byte_size(&self) -> usize {
        self.rgba.len()
    }
}

/// 严格按字节预算淘汰的纯 Rust LRU 图像解码缓存。
pub struct LruImageCache {
    max_bytes: usize,
    cur_bytes: usize,
    map: HashMap<String, DecodedImage>,
    order: VecDeque<String>,
}

impl LruImageCache {
    pub fn new(max_bytes: usize) -> Self {
        Self {
            max_bytes,
            cur_bytes: 0,
            map: HashMap::new(),
            order: VecDeque::new(),
        }
    }

    pub fn current_bytes(&self) -> usize {
        self.cur_bytes
    }

    pub fn max_bytes(&self) -> usize {
        self.max_bytes
    }

    pub fn len(&self) -> usize {
        self.map.len()
    }

    pub fn is_empty(&self) -> bool {
        self.map.is_empty()
    }

    /// 切场景或收到系统内存警告时立即排空 CPU 解码缓存。
    pub fn clear(&mut self) {
        self.map.clear();
        self.order.clear();
        self.cur_bytes = 0;
    }

    /// 获取或按需 pread + WebP 解码目标图像（自动维护 LRU 字节上限）。
    pub fn get_or_decode(
        &mut self,
        vpak: &VpakReader,
        name: &str,
    ) -> IronResult<Option<&DecodedImage>> {
        let Some(entry) = vpak.resolve_image_entry(name) else {
            return Ok(None);
        };
        let key = entry.key.clone();
        if self.map.contains_key(&key) {
            self.touch(&key);
            return Ok(self.map.get(&key));
        }

        let decoded = decode_vpak_image(vpak, entry)?;
        let sz = decoded.byte_size();
        self.evict_until(sz);
        self.cur_bytes += sz;
        self.map.insert(key.clone(), decoded);
        self.order.push_back(key.clone());
        Ok(self.map.get(&key))
    }

    fn touch(&mut self, key: &str) {
        if let Some(pos) = self.order.iter().position(|k| k == key) {
            self.order.remove(pos);
        }
        self.order.push_back(key.to_string());
    }

    fn evict_until(&mut self, incoming: usize) {
        while self.cur_bytes + incoming > self.max_bytes {
            if let Some(oldest) = self.order.pop_front() {
                if let Some(removed) = self.map.remove(&oldest) {
                    self.cur_bytes = self.cur_bytes.saturating_sub(removed.byte_size());
                }
            } else {
                break;
            }
        }
    }
}

/// 通过按需 pread 读取 WebP 载荷并由纯 Rust `image` crate 解码为 Top-Down RGBA8。
fn decode_vpak_image(vpak: &VpakReader, entry: &VpakEntry) -> IronResult<DecodedImage> {
    if entry.is_empty() || entry.data_len == 0 {
        return Ok(DecodedImage {
            canvas_w: entry.canvas_w,
            canvas_h: entry.canvas_h,
            dst_x: 0,
            dst_y: 0,
            w: 0,
            h: 0,
            is_empty: true,
            rgba: Vec::new(),
        });
    }
    let raw = vpak.read_entry_bytes(entry)?;
    let dyn_img = image::load_from_memory_with_format(&raw, image::ImageFormat::WebP)
        .map_err(|e| IronError::ImageDecode {
            key: entry.key.clone(),
            msg: e.to_string(),
        })?;
    let rgba_img = dyn_img.to_rgba8();
    let (w, h) = rgba_img.dimensions();
    Ok(DecodedImage {
        canvas_w: entry.canvas_w,
        canvas_h: entry.canvas_h,
        dst_x: entry.dst_x,
        dst_y: entry.dst_y,
        w: w as u16,
        h: h as u16,
        is_empty: false,
        rgba: rgba_img.into_raw(),
    })
}

/// 单个待合成图层条目（支持偏移微调，如立绘左右 ±300px）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CompositeLayerSpec {
    pub name: String,
    pub offset_x: i32,
    pub offset_y: i32,
}

/// 1280×720 内存舞台合成器：仅在脏标记触发时重绘，避免每帧重复合成与新建纹理。
pub struct StageCompositor {
    frame_rgba: Vec<u8>,
    frame_rev: u64,
    dirty: bool,
    cache: LruImageCache,
}

impl StageCompositor {
    pub fn new(max_cache_bytes: usize) -> Self {
        Self {
            frame_rgba: vec![0u8; STAGE_RGBA_BYTES],
            frame_rev: 0,
            dirty: true,
            cache: LruImageCache::new(max_cache_bytes),
        }
    }

    pub fn mark_dirty(&mut self) {
        self.dirty = true;
    }

    pub fn is_dirty(&self) -> bool {
        self.dirty
    }

    pub fn frame_rev(&self) -> u64 {
        self.frame_rev
    }

    pub fn frame_rgba(&self) -> &[u8] {
        &self.frame_rgba
    }

    pub fn cache(&self) -> &LruImageCache {
        &self.cache
    }

    pub fn cache_mut(&mut self) -> &mut LruImageCache {
        &mut self.cache
    }

    /// 当且仅当脏标记置位时，将背景宏 + 全部前景立绘/断面槽位在内存一次合成为扁平 1280×720 RGBA8。
    /// 若本帧未发生变更返回 `Ok(false)`，调用方可跳过 GPU `ImageTexture::update()`。
    pub fn compose_if_dirty(
        &mut self,
        img_vpak: &VpakReader,
        tables: &SystemTables,
        bg_target: Option<&str>,
        slots: &[CompositeLayerSpec],
        sys_pubic_hide: bool,
        transparent_bg: bool,
    ) -> IronResult<bool> {
        if !self.dirty {
            return Ok(false);
        }

        // 清空画布：有底层视频时用全透明 (0,0,0,0) 供叠层，否则不透明纯黑 (0,0,0,255)
        if transparent_bg {
            self.frame_rgba.fill(0);
        } else {
            for px in self.frame_rgba.as_chunks_mut::<4>().0 {
                px[0] = 0;
                px[1] = 0;
                px[2] = 0;
                px[3] = 255;
            }
        }

        // 1. 背景 / HCG 宏展开合成（支持 EventCGFlagCheck 陰毛自动替换）
        if !transparent_bg {
            if let Some(bg) = bg_target {
                for layer_name in tables.expand_image_layers(bg, sys_pubic_hide) {
                    if let Some(img) = self.cache.get_or_decode(img_vpak, &layer_name)?.cloned() {
                        blit_source_over(&mut self.frame_rgba, &img, 0, 0);
                    }
                }
            }
        }

        // 2. 依次合成立绘 / 断面 / 叠加层槽位
        for slot in slots {
            for layer_name in tables.expand_image_layers(&slot.name, sys_pubic_hide) {
                if let Some(img) = self.cache.get_or_decode(img_vpak, &layer_name)?.cloned() {
                    blit_source_over(&mut self.frame_rgba, &img, slot.offset_x, slot.offset_y);
                }
            }
        }

        self.dirty = false;
        self.frame_rev = self.frame_rev.wrapping_add(1);
        Ok(true)
    }

    /// 离屏按需合成一张 1280×720 预览图（CG 鉴赏 / 立绘鉴赏专用，不污染主舞台脏标记与帧缓冲）。
    pub fn compose_preview_rgba(
        &mut self,
        img_vpak: &VpakReader,
        tables: &SystemTables,
        bg_target: Option<&str>,
        chara_target: Option<&str>,
        sys_pubic_hide: bool,
    ) -> IronResult<Vec<u8>> {
        let mut buf = vec![0u8; STAGE_RGBA_BYTES];
        for px in buf.as_chunks_mut::<4>().0 {
            px[3] = 255;
        }
        if let Some(bg) = bg_target {
            for layer_name in tables.expand_image_layers(bg, sys_pubic_hide) {
                if let Some(img) = self.cache.get_or_decode(img_vpak, &layer_name)?.cloned() {
                    blit_source_over(&mut buf, &img, 0, 0);
                }
            }
        }
        if let Some(ch) = chara_target {
            for layer_name in tables.expand_image_layers(ch, sys_pubic_hide) {
                if let Some(img) = self.cache.get_or_decode(img_vpak, &layer_name)?.cloned() {
                    blit_source_over(&mut buf, &img, 0, 0);
                }
            }
        }
        Ok(buf)
    }

    /// 按需解码单张 UI 原始图像并返回 `(width, height, rgba)`（复用 LRU 缓存）。
    pub fn decode_single_rgba(
        &mut self,
        img_vpak: &VpakReader,
        name: &str,
    ) -> IronResult<Option<(u32, u32, Vec<u8>)>> {
        let Some(img) = self.cache.get_or_decode(img_vpak, name)? else {
            return Ok(None);
        };
        if img.is_empty || img.w == 0 || img.h == 0 {
            return Ok(None);
        }
        Ok(Some((img.w as u32, img.h as u32, img.rgba.clone())))
    }
}

/// 将 1280×720 RGBA8 快速下采样为指定尺寸缩略图（用于 CG 鉴赏分页网格，严控显存占用）。
pub fn downsample_rgba(
    src: &[u8],
    src_w: u32,
    src_h: u32,
    dst_w: u32,
    dst_h: u32,
) -> Vec<u8> {
    if dst_w == 0 || dst_h == 0 || src_w == 0 || src_h == 0 {
        return Vec::new();
    }
    let mut out = vec![0u8; (dst_w as usize) * (dst_h as usize) * 4];
    for dy in 0..dst_h {
        let sy0 = (dy as u64 * src_h as u64 / dst_h as u64) as u32;
        let sy1 = ((sy0 + 1).min(src_h - 1)) as usize;
        let sy0 = sy0 as usize;
        for dx in 0..dst_w {
            let sx0 = (dx as u64 * src_w as u64 / dst_w as u64) as u32;
            let sx1 = ((sx0 + 1).min(src_w - 1)) as usize;
            let sx0 = sx0 as usize;
            let p00 = (sy0 * src_w as usize + sx0) * 4;
            let p10 = (sy0 * src_w as usize + sx1) * 4;
            let p01 = (sy1 * src_w as usize + sx0) * 4;
            let p11 = (sy1 * src_w as usize + sx1) * 4;
            let dp = (dy as usize * dst_w as usize + dx as usize) * 4;
            for c in 0..4 {
                let sum = src[p00 + c] as u32
                    + src[p10 + c] as u32
                    + src[p01 + c] as u32
                    + src[p11 + c] as u32;
                out[dp + c] = ((sum + 2) >> 2) as u8;
            }
        }
    }
    out
}

/// 标准 Porter-Duff Source-Over 像素混合到 1280×720 目标画布（已 Top-Down 对齐）。
fn blit_source_over(dst: &mut [u8], src: &DecodedImage, extra_ox: i32, extra_oy: i32) {
    if src.is_empty || src.w == 0 || src.h == 0 {
        return;
    }
    let ox = src.dst_x as i32 + extra_ox;
    let oy = src.dst_y as i32 + extra_oy;
    let sw = src.w as i32;
    let sh = src.h as i32;
    let dw = STAGE_WIDTH as i32;
    let dh = STAGE_HEIGHT as i32;

    let x_start = 0.max(-ox);
    let y_start = 0.max(-oy);
    let x_end = sw.min(dw - ox);
    let y_end = sh.min(dh - oy);
    if x_start >= x_end || y_start >= y_end {
        return;
    }

    for sy in y_start..y_end {
        let dy = oy + sy;
        let src_row_off = (sy * sw) as usize * 4;
        let dst_row_off = (dy * dw) as usize * 4;
        for sx in x_start..x_end {
            let sp = src_row_off + (sx as usize) * 4;
            let sa = src.rgba[sp + 3] as u32;
            if sa == 0 {
                continue;
            }
            let dp = dst_row_off + ((ox + sx) as usize) * 4;
            if sa == 255 {
                dst[dp..dp + 4].copy_from_slice(&src.rgba[sp..sp + 4]);
            } else {
                let inv_a = 255 - sa;
                let sr = src.rgba[sp] as u32;
                let sg = src.rgba[sp + 1] as u32;
                let sb = src.rgba[sp + 2] as u32;
                let dr = dst[dp] as u32;
                let dg = dst[dp + 1] as u32;
                let db = dst[dp + 2] as u32;
                let da = dst[dp + 3] as u32;

                dst[dp] = ((sr * sa + dr * inv_a + 127) / 255) as u8;
                dst[dp + 1] = ((sg * sa + dg * inv_a + 127) / 255) as u8;
                dst[dp + 2] = ((sb * sa + db * inv_a + 127) / 255) as u8;
                dst[dp + 3] = (sa + (da * inv_a + 127) / 255).min(255) as u8;
            }
        }
    }
}
