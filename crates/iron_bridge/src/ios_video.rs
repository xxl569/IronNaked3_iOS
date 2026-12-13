//! iOS 真机原生 H.264 视频硬解节点 `IronAvVideoBridge`（仅在 `target_os = "ios"` 编译注册）。
//! - 复用单一 `ImageTexture` 显存对象（原地 `update()` 更新，零逐帧新建纹理）；
//! - 所有 `#[func]` 均包裹 `catch_unwind` 防火墙，严禁 panic 跨越 FFI 边界。

#![cfg(target_os = "ios")]

use godot::classes::image::Format as ImageFormat;
use godot::classes::{IRefCounted, Image, ImageTexture, RefCounted};
use godot::prelude::*;
use std::ffi::{c_char, c_void, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};

const MAX_VIDEO_W: usize = 1280;
const MAX_VIDEO_H: usize = 720;
const MAX_RGBA_BYTES: usize = MAX_VIDEO_W * MAX_VIDEO_H * 4;

extern "C" {
    fn iron_av_create() -> *mut c_void;
    fn iron_av_destroy(ctx: *mut c_void);
    fn iron_av_play(ctx: *mut c_void, path_utf8: *const c_char, loop_play: i32) -> i32;
    fn iron_av_stop(ctx: *mut c_void);
    fn iron_av_pause(ctx: *mut c_void);
    fn iron_av_resume(ctx: *mut c_void);
    fn iron_av_set_volume(ctx: *mut c_void, volume: f32);
    fn iron_av_copy_frame_rgba(
        ctx: *mut c_void,
        out_rgba: *mut u8,
        max_bytes: u32,
        out_w: *mut u32,
        out_h: *mut u32,
    ) -> i32;
}

#[derive(GodotClass)]
#[class(base=RefCounted)]
pub struct IronAvVideoBridge {
    base: Base<RefCounted>,
    ctx: *mut c_void,
    rgba_buf: Vec<u8>,
    tex_w: u32,
    tex_h: u32,
    texture: Option<Gd<ImageTexture>>,
}

impl Drop for IronAvVideoBridge {
    fn drop(&mut self) {
        if !self.ctx.is_null() {
            unsafe { iron_av_destroy(self.ctx) };
            self.ctx = std::ptr::null_mut();
        }
    }
}

#[godot_api]
impl IRefCounted for IronAvVideoBridge {
    fn init(base: Base<RefCounted>) -> Self {
        let ctx = unsafe { iron_av_create() };
        Self {
            base,
            ctx,
            rgba_buf: vec![0u8; MAX_RGBA_BYTES],
            tex_w: 0,
            tex_h: 0,
            texture: None,
        }
    }
}

#[godot_api]
impl IronAvVideoBridge {
    #[func]
    fn play_loop(&mut self, path: GString, loop_play: bool) -> bool {
        catch_unwind(AssertUnwindSafe(|| {
            if self.ctx.is_null() {
                return false;
            }
            let Ok(cpath) = CString::new(path.to_string()) else {
                return false;
            };
            let ok = unsafe { iron_av_play(self.ctx, cpath.as_ptr(), i32::from(loop_play)) };
            ok != 0
        }))
        .unwrap_or_else(|_| {
            godot_error!("[IronAvVideoBridge] play_loop panic intercepted");
            false
        })
    }

    #[func]
    fn stop(&mut self) {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            if !self.ctx.is_null() {
                unsafe { iron_av_stop(self.ctx) };
            }
        }));
    }

    #[func]
    fn pause(&mut self) {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            if !self.ctx.is_null() {
                unsafe { iron_av_pause(self.ctx) };
            }
        }));
    }

    #[func]
    fn resume(&mut self) {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            if !self.ctx.is_null() {
                unsafe { iron_av_resume(self.ctx) };
            }
        }));
    }

    #[func]
    fn set_volume(&mut self, linear_vol: f32) {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            if !self.ctx.is_null() {
                unsafe { iron_av_set_volume(self.ctx, linear_vol.clamp(0.0, 1.0)) };
            }
        }));
    }

    #[func]
    fn poll_texture(&mut self) -> Option<Gd<ImageTexture>> {
        catch_unwind(AssertUnwindSafe(|| {
            if self.ctx.is_null() {
                return None;
            }
            let mut out_w: u32 = 0;
            let mut out_h: u32 = 0;
            let copied = unsafe {
                iron_av_copy_frame_rgba(
                    self.ctx,
                    self.rgba_buf.as_mut_ptr(),
                    self.rgba_buf.len() as u32,
                    &mut out_w,
                    &mut out_h,
                )
            };
            if copied == 0 || out_w == 0 || out_h == 0 {
                return None;
            }

            let byte_len = (out_w as usize) * (out_h as usize) * 4;
            if byte_len > self.rgba_buf.len() {
                return None;
            }
            let packed = PackedByteArray::from(&self.rgba_buf[..byte_len]);
            let Some(img) = Image::create_from_data(
                out_w as i32,
                out_h as i32,
                false,
                ImageFormat::RGBA8,
                &packed,
            ) else {
                return None;
            };

            if self.tex_w == out_w && self.tex_h == out_h {
                if let Some(tex) = self.texture.as_mut() {
                    tex.update(&img);
                    return Some(tex.clone());
                }
            }
            let new_tex = ImageTexture::create_from_image(&img)?;
            self.tex_w = out_w;
            self.tex_h = out_h;
            self.texture = Some(new_tex.clone());
            Some(new_tex)
        }))
        .unwrap_or_else(|_| {
            godot_error!("[IronAvVideoBridge] poll_texture panic intercepted");
            None
        })
    }
}
