//! 单向数据流核心桥接节点 `GdIronEngine`：
//! - 全部 `#[func]` 包裹 `std::panic::catch_unwind` 防火墙，严禁 panic 穿透 C ABI；
//! - 主舞台与离屏预览均固定复用 `ImageTexture::update()`，仅当脏标记置位时提交新帧；
//! - 所有音频 Ogg 按需 `pread` 后直传 `AudioStreamOggVorbis::load_from_buffer` 并设置采样级循环点。

use godot::classes::image::Format as ImageFormat;
use godot::classes::{AudioStreamOggVorbis, Image, ImageTexture, INode, Node};
use godot::prelude::*;
use iron_core::compositor::{STAGE_HEIGHT, STAGE_WIDTH};
use iron_core::script::Language;
use iron_core::vm::{GlobalPersistentData, IronVm, VmEvent, VmWaitState};
use serde_json::json;
use std::panic::{catch_unwind, AssertUnwindSafe};

#[derive(GodotClass)]
#[class(base = Node)]
pub struct GdIronEngine {
    base: Base<Node>,
    vm: Option<IronVm>,
    stage_texture: Option<Gd<ImageTexture>>,
    preview_texture: Option<Gd<ImageTexture>>,
}

#[godot_api]
impl INode for GdIronEngine {
    fn init(base: Base<Node>) -> Self {
        Self {
            base,
            vm: None,
            stage_texture: None,
            preview_texture: None,
        }
    }
}

#[godot_api]
impl GdIronEngine {
    /// VM 交互停驻态或系统开关发生变更时推送完整轻量 JSON 快照。
    #[signal]
    fn state_changed(state_json: GString);

    /// 仅当 Rust 内存合成器脏标记重绘并完成 `ImageTexture::update()` 后发射。
    #[signal]
    fn stage_frame_updated(frame_rev: i64);

    /// 瞬时事件（音频/视频/闪烁/震动），双语热切绝不触发。
    #[signal]
    fn vm_event_emitted(event_json: GString);

    /// 挂载外置 BYOA 资产目录（由 Godot 动态传入 `user://assets` 或 PC 本地绝对路径）。
    #[func]
    fn init_engine(&mut self, assets_dir: GString) -> bool {
        self.guarded_bool("init_engine", |this| {
            let dir = assets_dir.to_string();
            let vm = IronVm::open_assets_dir(&dir)?;
            this.vm = Some(vm);
            this.ensure_stage_texture();
            this.sync_stage_and_signals(false)?;
            Ok(true)
        })
    }

    /// 获取唯一复用的 1280×720 主舞台纹理引用（Godot 侧一次绑定即可）。
    #[func]
    fn get_stage_texture(&mut self) -> Option<Gd<ImageTexture>> {
        self.guarded_opt_mut("get_stage_texture", |this| {
            this.ensure_stage_texture();
            Ok(this.stage_texture.clone())
        })
    }

    /// 获取唯一复用的 1280×720 鉴赏预览纹理引用。
    #[func]
    fn get_preview_texture(&mut self) -> Option<Gd<ImageTexture>> {
        self.guarded_opt_mut("get_preview_texture", |this| {
            this.ensure_preview_texture();
            Ok(this.preview_texture.clone())
        })
    }

    /// 加载持久化全局配置 JSON（音量、语言、四大开关、H 偏好、解锁集、Full Open）。
    #[func]
    fn load_global_data_json(&mut self, json_str: GString) -> bool {
        self.guarded_bool("load_global_data_json", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok(false);
            };
            let parsed: GlobalPersistentData = serde_json::from_str(&json_str.to_string())?;
            vm.set_global_data(parsed);
            this.sync_stage_and_signals(false)?;
            Ok(true)
        })
    }

    /// 导出持久化全局配置 JSON。
    #[func]
    fn export_global_data_json(&self) -> GString {
        self.guarded_gstring("export_global_data_json", |this| {
            let Some(vm) = this.vm.as_ref() else {
                return Ok("{}".to_string());
            };
            Ok(serde_json::to_string_pretty(vm.global_data())?)
        })
    }

    /// 开启全新主线剧情（跳转 `00_00` 并推进至首个交互点）。
    #[func]
    fn start_new_game(&mut self) -> bool {
        self.guarded_bool("start_new_game", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok(false);
            };
            vm.start_new_game()?;
            this.sync_stage_and_signals(true)?;
            Ok(true)
        })
    }

    /// 返回标题界面（复位现场并播放标题 BGM 01）。
    #[func]
    fn return_to_title(&mut self) {
        let _ = self.guarded_bool("return_to_title", |this| {
            if let Some(vm) = this.vm.as_mut() {
                vm.return_to_title();
                this.sync_stage_and_signals(true)?;
            }
            Ok(true)
        });
    }

    /// 直跳指定脚本与可选标签（支持本地直跳断点 `--script` / `--block`）。
    #[func]
    fn jump_to_script(&mut self, script: GString, label: GString) -> bool {
        self.guarded_bool("jump_to_script", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok(false);
            };
            let s = script.to_string();
            let lbl = label.to_string();
            let lbl_opt = if lbl.trim().is_empty() {
                None
            } else {
                Some(lbl.as_str())
            };
            vm.jump_to_script(&s, lbl_opt)?;
            vm.advance()?;
            this.sync_stage_and_signals(true)?;
            Ok(true)
        })
    }

    /// 进入 H 回想室指定场景脚本。
    #[func]
    fn enter_recollection(&mut self, hsc_script: GString) -> bool {
        self.guarded_bool("enter_recollection", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok(false);
            };
            vm.enter_recollection(&hsc_script.to_string())?;
            this.sync_stage_and_signals(true)?;
            Ok(true)
        })
    }

    /// 推进一句对白或等待态。
    #[func]
    fn advance(&mut self) -> bool {
        self.guarded_bool("advance", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok(false);
            };
            vm.advance()?;
            this.sync_stage_and_signals(true)?;
            Ok(true)
        })
    }

    /// 提交剧情分支选项索引。
    #[func]
    fn choose_option(&mut self, idx: i32) -> bool {
        self.guarded_bool("choose_option", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok(false);
            };
            if idx < 0 {
                return Ok(false);
            }
            vm.choose_option(idx as usize)?;
            this.sync_stage_and_signals(true)?;
            Ok(true)
        })
    }

    /// 提交热区菜单目标标签。
    #[func]
    fn choose_hot_label(&mut self, label: GString) -> bool {
        self.guarded_bool("choose_hot_label", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok(false);
            };
            vm.choose_hot_label(&label.to_string())?;
            this.sync_stage_and_signals(true)?;
            Ok(true)
        })
    }

    /// 按 1280×720 画布坐标命中测试原版热区菜单。
    #[func]
    fn hot_menu_click(&mut self, x: i32, y: i32) -> bool {
        self.guarded_bool("hot_menu_click", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok(false);
            };
            let hit = vm.hot_menu_click(x, y)?;
            if hit {
                this.sync_stage_and_signals(true)?;
            }
            Ok(hit)
        })
    }

    /// 右键/返回键取消当前原版热区菜单。
    #[func]
    fn hot_menu_cancel(&mut self) -> bool {
        self.guarded_bool("hot_menu_cancel", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok(false);
            };
            let hit = vm.hot_menu_cancel()?;
            if hit {
                this.sync_stage_and_signals(true)?;
            }
            Ok(hit)
        })
    }

    /// 无副作用双语热切换（`"cn"` / `"jp"`）：严禁发射任何音频或变量副作用事件。
    #[func]
    fn set_language(&mut self, lang: GString) -> bool {
        self.guarded_bool("set_language", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok(false);
            };
            let parsed = match lang.to_string().to_ascii_lowercase().as_str() {
                "jp" | "ja" => Language::Jp,
                _ => Language::Cn,
            };
            vm.set_language(parsed)?;
            // 红线：绝不 emit_events，仅同步当前文本状态
            this.sync_stage_and_signals(false)?;
            Ok(true)
        })
    }

    /// 切换淫语标红（原地无副作用重建当前对白 BBCode）。
    #[func]
    fn set_vulgar_highlight(&mut self, enabled: bool) -> bool {
        self.guarded_bool("set_vulgar_highlight", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok(false);
            };
            vm.set_vulgar_highlight(enabled)?;
            this.sync_stage_and_signals(false)?;
            Ok(true)
        })
    }

    /// 陰毛开关（同步 `sys[200]` / `sys[14]` 并即时触发舞台补绘）。
    #[func]
    fn set_pubic_hair_hidden(&mut self, hidden: bool) {
        let _ = self.guarded_bool("set_pubic_hair_hidden", |this| {
            if let Some(vm) = this.vm.as_mut() {
                vm.set_pubic_hair_hidden(hidden);
                this.sync_stage_and_signals(false)?;
            }
            Ok(true)
        });
    }

    /// 断面开关（`sys[220]`）。
    #[func]
    fn set_cross_section_hidden(&mut self, hidden: bool) {
        let _ = self.guarded_bool("set_cross_section_hidden", |this| {
            if let Some(vm) = this.vm.as_mut() {
                vm.set_cross_section_hidden(hidden);
                this.sync_stage_and_signals(false)?;
            }
            Ok(true)
        });
    }

    /// 动态动画开关（`sys[221]`，`true` 为关闭动画走静态差分）。
    #[func]
    fn set_anime_disabled(&mut self, disabled: bool) {
        let _ = self.guarded_bool("set_anime_disabled", |this| {
            if let Some(vm) = this.vm.as_mut() {
                vm.set_anime_disabled(disabled);
                this.sync_stage_and_signals(false)?;
            }
            Ok(true)
        });
    }

    /// 排便剧情过滤开关（`sys[222]`）。
    #[func]
    fn set_scat_filter(&mut self, enabled: bool) {
        let _ = self.guarded_bool("set_scat_filter", |this| {
            if let Some(vm) = this.vm.as_mut() {
                vm.set_scat_filter(enabled);
                this.sync_stage_and_signals(false)?;
            }
            Ok(true)
        });
    }

    /// 四大 H 偏好预设（`idx: 0..3`, `val: 0..2`）。
    #[func]
    fn set_h_preference(&mut self, idx: i32, val: i32) {
        let _ = self.guarded_bool("set_h_preference", |this| {
            if let Some(vm) = this.vm.as_mut() {
                if idx >= 0 {
                    vm.set_h_preference(idx as u16, val.max(0) as u16);
                    this.sync_stage_and_signals(false)?;
                }
            }
            Ok(true)
        });
    }

    /// Full Open 一键全解锁。
    #[func]
    fn set_full_open(&mut self, unlock: bool) {
        let _ = self.guarded_bool("set_full_open", |this| {
            if let Some(vm) = this.vm.as_mut() {
                vm.set_full_open(unlock);
                this.sync_stage_and_signals(false)?;
            }
            Ok(true)
        });
    }

    /// 年代记 Reset：清空全部 CG/回想解锁记录并关闭 Full Open。
    #[func]
    fn reset_gallery_unlocks(&mut self) {
        let _ = self.guarded_bool("reset_gallery_unlocks", |this| {
            if let Some(vm) = this.vm.as_mut() {
                vm.reset_gallery_unlocks();
                this.sync_stage_and_signals(false)?;
            }
            Ok(true)
        });
    }

    /// 写入 4 通道音量至唯一真源 `GlobalPersistentData`。
    #[func]
    fn set_audio_volumes(&mut self, bgm: f32, se: f32, voice: f32, video: f32) {
        let _ = self.guarded_bool("set_audio_volumes", |this| {
            if let Some(vm) = this.vm.as_mut() {
                let g = vm.global_data_mut();
                g.bgm_volume = bgm.clamp(0.0, 1.0);
                g.se_volume = se.clamp(0.0, 1.0);
                g.voice_volume = voice.clamp(0.0, 1.0);
                g.video_volume = video.clamp(0.0, 1.0);
                this.sync_stage_and_signals(false)?;
            }
            Ok(true)
        });
    }

    /// 写入单名角色独立语音音量（idx 0..8 对应 `_system` `[CHARACTER]`）。
    #[func]
    fn set_chara_voice_volume(&mut self, idx: i32, vol: f32) {
        let _ = self.guarded_bool("set_chara_voice_volume", |this| {
            if let Some(vm) = this.vm.as_mut() {
                if (0..8).contains(&idx) {
                    vm.global_data_mut().chara_voice_volumes[idx as usize] = vol.clamp(0.0, 1.0);
                    this.sync_stage_and_signals(false)?;
                }
            }
            Ok(true)
        });
    }

    /// 写入阅读速度、自动播放延迟与快进未读开关（text_speed >= 999 为瞬间全文显示）。
    #[func]
    fn set_read_options(&mut self, text_speed: i32, auto_speed_ms: i32, skip_unread: bool) {
        let _ = self.guarded_bool("set_read_options", |this| {
            if let Some(vm) = this.vm.as_mut() {
                let g = vm.global_data_mut();
                g.text_speed = text_speed.clamp(10, 1000) as u32;
                g.auto_speed_ms = auto_speed_ms.clamp(300, 6000) as u32;
                g.skip_unread = skip_unread;
                this.sync_stage_and_signals(false)?;
            }
            Ok(true)
        });
    }

    /// 写入文章与演出设置（选项后保持、字体风格、已读变色、翻页停语音、射精计数、淡入效果、全屏、窗口透明度）。
    #[func]
    #[allow(clippy::too_many_arguments)]
    fn set_text_effect_options(
        &mut self,
        keep_after_choice: bool,
        font_style: i32,
        read_text_color: bool,
        voice_cut: bool,
        ecstasy_navi: bool,
        fade_effect: bool,
        fullscreen: bool,
        window_opacity: f32,
    ) {
        let _ = self.guarded_bool("set_text_effect_options", |this| {
            if let Some(vm) = this.vm.as_mut() {
                {
                    let g = vm.global_data_mut();
                    g.keep_auto_skip_after_choice = keep_after_choice;
                    g.font_style = font_style.clamp(0, 2) as u8;
                    g.read_text_color = read_text_color;
                    g.voice_cut_on_advance = voice_cut;
                    g.fade_effect_enabled = fade_effect;
                    g.fullscreen_window = fullscreen;
                    g.window_opacity = window_opacity.clamp(0.15, 1.0);
                }
                vm.set_ecstasy_navi_enabled(ecstasy_navi);
                this.sync_stage_and_signals(false)?;
            }
            Ok(true)
        });
    }

    /// 写入存读档二次确认弹窗开关。
    #[func]
    fn set_confirm_options(&mut self, confirm_save: bool, confirm_load: bool) {
        let _ = self.guarded_bool("set_confirm_options", |this| {
            if let Some(vm) = this.vm.as_mut() {
                let g = vm.global_data_mut();
                g.confirm_save = confirm_save;
                g.confirm_load = confirm_load;
                this.sync_stage_and_signals(false)?;
            }
            Ok(true)
        });
    }

    /// 拉取当前唯一真源完整轻量状态 JSON（供 UI 初始化或自动化验收核查）。
    #[func]
    fn get_state_json(&self) -> GString {
        self.guarded_gstring("get_state_json", |this| Ok(this.build_state_json()))
    }

    /// 导出跨语种存档槽 JSON（180 格 + 快速/自动存档通用）。
    #[func]
    fn save_slot_json(&mut self, slot_id: i32, timestamp: GString) -> GString {
        self.guarded_gstring_mut("save_slot_json", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok(String::new());
            };
            Ok(vm.save_slot_json(slot_id, timestamp.to_string())?)
        })
    }

    /// 加载跨语种存档槽 JSON 并同步舞台补绘与音视频恢复事件。
    #[func]
    fn load_slot_json(&mut self, json_str: GString) -> bool {
        self.guarded_bool("load_slot_json", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok(false);
            };
            vm.load_slot_json(&json_str.to_string())?;
            this.sync_stage_and_signals(true)?;
            Ok(true)
        })
    }

    /// 按当前语言实时解析全部履历对白 JSON。
    #[func]
    fn get_backlog_json(&mut self) -> GString {
        self.guarded_gstring_mut("get_backlog_json", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok("[]".to_string());
            };
            let items = vm.resolve_backlog()?;
            Ok(serde_json::to_string(&items)?)
        })
    }

    /// 获取音乐室 9 曲列表 JSON（含第 9 首特典广播剧）。
    #[func]
    fn get_bgm_tracks_json(&self) -> GString {
        self.guarded_gstring("get_bgm_tracks_json", |this| {
            let Some(vm) = this.vm.as_ref() else {
                return Ok("[]".to_string());
            };
            Ok(serde_json::to_string(vm.list_bgm_tracks())?)
        })
    }

    /// 获取 CG 鉴赏分页 JSON（共 2,510 条，兼容旧接口）。
    #[func]
    fn get_hcg_page_json(&self, page: i32, page_size: i32) -> GString {
        self.guarded_gstring("get_hcg_page_json", |this| {
            let Some(vm) = this.vm.as_ref() else {
                return Ok("{\"total\":0,\"items\":[]}".to_string());
            };
            let (total, items) = vm.list_hcg_page(page.max(0) as usize, page_size.max(1) as usize);
            Ok(json!({ "total": total, "items": items }).to_string())
        })
    }

    /// 获取按事件场景分组的 CG 鉴赏分页 JSON（共 100 组，点击单组后逐张浏览组内差分）。
    #[func]
    fn get_hcg_groups_page_json(&self, chara_filter: GString, page: i32, page_size: i32) -> GString {
        self.guarded_gstring("get_hcg_groups_page_json", |this| {
            let Some(vm) = this.vm.as_ref() else {
                return Ok("{\"total_groups\":0,\"total_cgs\":0,\"unlocked_cgs\":0,\"all_groups_count\":0,\"chara_counts\":[],\"groups\":[]}".to_string());
            };
            let res = vm.list_hcg_groups_page(
                &chara_filter.to_string(),
                page.max(0) as usize,
                page_size.max(1) as usize,
            );
            Ok(serde_json::to_string(&res)?)
        })
    }

    /// 获取 H 回想室分页 JSON（共 147 条）。
    #[func]
    fn get_hsc_page_json(&self, page: i32, page_size: i32) -> GString {
        self.guarded_gstring("get_hsc_page_json", |this| {
            let Some(vm) = this.vm.as_ref() else {
                return Ok("{\"total\":0,\"items\":[]}".to_string());
            };
            let (total, items) = vm.list_hsc_page(page.max(0) as usize, page_size.max(1) as usize);
            Ok(json!({ "total": total, "items": items }).to_string())
        })
    }

    /// 获取立绘鉴赏 `_charaview` 结构化目录 JSON（37 背景 + 6 角色服装与表情）。
    #[func]
    fn get_charaview_catalog_json(&self) -> GString {
        self.guarded_gstring("get_charaview_catalog_json", |this| {
            let Some(vm) = this.vm.as_ref() else {
                return Ok("{\"bgs\":[],\"charas\":[]}".to_string());
            };
            Ok(serde_json::to_string(&vm.tables().chara_view)?)
        })
    }

    /// 按需读取 BGM Ogg 流并精确配置采样级循环点（`loop_start_sample / sample_rate`）。
    #[func]
    fn load_bgm_stream(&self, track_id: GString, loop_enabled: bool) -> Option<Gd<AudioStreamOggVorbis>> {
        self.guarded_opt("load_bgm_stream", |this| {
            let Some(vm) = this.vm.as_ref() else {
                return Ok(None);
            };
            let (bytes, loop_sample, sr) = vm.read_bgm_ogg(&track_id.to_string())?;
            let pba = PackedByteArray::from(bytes.as_slice());
            let Some(mut stream) = AudioStreamOggVorbis::load_from_buffer(&pba) else {
                return Ok(None);
            };
            stream.set_loop(loop_enabled);
            let sr_f = if sr == 0 { 44_100.0 } else { sr as f64 };
            stream.set_loop_offset((loop_sample as f64) / sr_f);
            Ok(Some(stream))
        })
    }

    /// 按需读取 SE 音效 Ogg 流。
    #[func]
    fn load_se_stream(&self, name: GString) -> Option<Gd<AudioStreamOggVorbis>> {
        self.guarded_opt("load_se_stream", |this| {
            let Some(vm) = this.vm.as_ref() else {
                return Ok(None);
            };
            let bytes = vm.read_se_ogg(&name.to_string())?;
            let pba = PackedByteArray::from(bytes.as_slice());
            let Some(mut stream) = AudioStreamOggVorbis::load_from_buffer(&pba) else {
                return Ok(None);
            };
            stream.set_loop(false);
            Ok(Some(stream))
        })
    }

    /// 按需读取循环 H 音效 SSE Ogg 流。
    #[func]
    fn load_hse_stream(&self, name: GString) -> Option<Gd<AudioStreamOggVorbis>> {
        self.guarded_opt("load_hse_stream", |this| {
            let Some(vm) = this.vm.as_ref() else {
                return Ok(None);
            };
            let bytes = vm.read_hse_ogg(&name.to_string())?;
            let pba = PackedByteArray::from(bytes.as_slice());
            let Some(mut stream) = AudioStreamOggVorbis::load_from_buffer(&pba) else {
                return Ok(None);
            };
            stream.set_loop(true);
            Ok(Some(stream))
        })
    }

    /// 按需读取角色语音 Ogg 流。
    #[func]
    fn load_voice_stream(&self, voice_id: GString) -> Option<Gd<AudioStreamOggVorbis>> {
        self.guarded_opt("load_voice_stream", |this| {
            let Some(vm) = this.vm.as_ref() else {
                return Ok(None);
            };
            let bytes = vm.read_voice_ogg(&voice_id.to_string())?;
            let pba = PackedByteArray::from(bytes.as_slice());
            let Some(mut stream) = AudioStreamOggVorbis::load_from_buffer(&pba) else {
                return Ok(None);
            };
            stream.set_loop(false);
            Ok(Some(stream))
        })
    }

    /// 按需解码原版单张 UI 图像（如 `a/title_00`, `a/sys_window_base`, `a/sys_window_frame`）。
    #[func]
    fn load_ui_texture(&mut self, name: GString) -> Option<Gd<ImageTexture>> {
        self.guarded_opt_mut("load_ui_texture", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok(None);
            };
            let Some((w, h, rgba)) = vm.decode_ui_image_rgba(&name.to_string())? else {
                return Ok(None);
            };
            let pba = PackedByteArray::from(rgba.as_slice());
            let Some(img) = Image::create_from_data(w as i32, h as i32, false, ImageFormat::RGBA8, &pba) else {
                return Ok(None);
            };
            Ok(ImageTexture::create_from_image(&img))
        })
    }

    /// 离屏更新唯一复用的 1280×720 鉴赏预览纹理（CG 大图 / 立绘组合，严禁污染主舞台）。
    #[func]
    fn update_preview_texture(&mut self, bg_name: GString, chara_name: GString) -> bool {
        self.guarded_bool("update_preview_texture", |this| {
            this.ensure_preview_texture();
            let Some(vm) = this.vm.as_mut() else {
                return Ok(false);
            };
            let bg_s = bg_name.to_string();
            let ch_s = chara_name.to_string();
            let bg_opt = if bg_s.trim().is_empty() {
                None
            } else {
                Some(bg_s.as_str())
            };
            let ch_opt = if ch_s.trim().is_empty() {
                None
            } else {
                Some(ch_s.as_str())
            };
            let rgba = vm.render_preview_rgba(bg_opt, ch_opt)?;
            let pba = PackedByteArray::from(rgba.as_slice());
            if let Some(img) = Image::create_from_data(
                STAGE_WIDTH as i32,
                STAGE_HEIGHT as i32,
                false,
                ImageFormat::RGBA8,
                &pba,
            ) {
                if let Some(tex) = this.preview_texture.as_mut() {
                    tex.update(&img);
                    return Ok(true);
                }
            }
            Ok(false)
        })
    }

    /// 离屏合成并下采样生成低显存 HCG 缩略图纹理。
    #[func]
    fn render_hcg_thumb_texture(
        &mut self,
        hcg_name: GString,
        thumb_w: i32,
        thumb_h: i32,
    ) -> Option<Gd<ImageTexture>> {
        self.guarded_opt_mut("render_hcg_thumb_texture", |this| {
            let Some(vm) = this.vm.as_mut() else {
                return Ok(None);
            };
            let tw = thumb_w.clamp(64, 640) as u32;
            let th = thumb_h.clamp(36, 360) as u32;
            let rgba = vm.render_hcg_thumbnail_rgba(&hcg_name.to_string(), tw, th)?;
            let pba = PackedByteArray::from(rgba.as_slice());
            let Some(img) =
                Image::create_from_data(tw as i32, th as i32, false, ImageFormat::RGBA8, &pba)
            else {
                return Ok(None);
            };
            Ok(ImageTexture::create_from_image(&img))
        })
    }

    /// 清空 Rust 64MB CPU 图像解码缓存（切后台/切场景保活）。
    #[func]
    fn clear_cpu_cache(&mut self) {
        let _ = self.guarded_bool("clear_cpu_cache", |this| {
            if let Some(vm) = this.vm.as_mut() {
                vm.clear_cpu_cache();
            }
            Ok(true)
        });
    }

    /// 查询当前 Rust CPU 图像解码缓存字节数（自动化测试用于验证 <= 64MB 红线）。
    #[func]
    fn get_cpu_cache_bytes(&self) -> i64 {
        catch_unwind(AssertUnwindSafe(|| {
            self.vm.as_ref().map(|v| v.cpu_cache_bytes() as i64).unwrap_or(0)
        }))
        .unwrap_or_default()
    }

    /// 查询舞台合成帧修订号（自动化测试用于校验无脏变更时不重绘）。
    #[func]
    fn get_stage_frame_rev(&self) -> i64 {
        catch_unwind(AssertUnwindSafe(|| {
            self.vm.as_ref().map(|v| v.stage_frame_rev() as i64).unwrap_or(0)
        }))
        .unwrap_or_default()
    }
}

impl GdIronEngine {
    fn ensure_stage_texture(&mut self) {
        if self.stage_texture.is_some() {
            return;
        }
        let blank = PackedByteArray::from(vec![0u8; (STAGE_WIDTH * STAGE_HEIGHT * 4) as usize].as_slice());
        if let Some(img) = Image::create_from_data(
            STAGE_WIDTH as i32,
            STAGE_HEIGHT as i32,
            false,
            ImageFormat::RGBA8,
            &blank,
        ) {
            self.stage_texture = ImageTexture::create_from_image(&img);
        }
    }

    fn ensure_preview_texture(&mut self) {
        if self.preview_texture.is_some() {
            return;
        }
        let blank = PackedByteArray::from(vec![0u8; (STAGE_WIDTH * STAGE_HEIGHT * 4) as usize].as_slice());
        if let Some(img) = Image::create_from_data(
            STAGE_WIDTH as i32,
            STAGE_HEIGHT as i32,
            false,
            ImageFormat::RGBA8,
            &blank,
        ) {
            self.preview_texture = ImageTexture::create_from_image(&img);
        }
    }

    /// 按脏标记同步舞台显存纹理，并发射增量状态与事件信号。
    fn sync_stage_and_signals(&mut self, emit_events: bool) -> Result<(), Box<dyn std::error::Error>> {
        let mut stage_updated_rev: Option<i64> = None;
        let mut drained: Vec<VmEvent> = Vec::new();

        if let Some(vm) = self.vm.as_mut() {
            if vm.compose_stage_if_dirty()? {
                let pba = PackedByteArray::from(vm.stage_rgba());
                if let Some(img) = Image::create_from_data(
                    STAGE_WIDTH as i32,
                    STAGE_HEIGHT as i32,
                    false,
                    ImageFormat::RGBA8,
                    &pba,
                ) {
                    if let Some(tex) = self.stage_texture.as_mut() {
                        tex.update(&img);
                        stage_updated_rev = Some(vm.stage_frame_rev() as i64);
                    }
                }
            }
            if emit_events {
                drained = vm.drain_events();
            }
        }

        if let Some(rev) = stage_updated_rev {
            self.base_mut()
                .emit_signal("stage_frame_updated", &[rev.to_variant()]);
        }
        for ev in drained {
            let ev_json = serialize_vm_event(&ev);
            self.base_mut()
                .emit_signal("vm_event_emitted", &[ev_json.to_variant()]);
        }

        let state_json = self.build_state_json();
        self.base_mut()
            .emit_signal("state_changed", &[state_json.to_variant()]);
        Ok(())
    }

    fn build_state_json(&self) -> String {
        let Some(vm) = self.vm.as_ref() else {
            return json!({ "initialized": false }).to_string();
        };
        let lang_str = match vm.language() {
            Language::Cn => "cn",
            Language::Jp => "jp",
        };
        let (wait_kind, wait_payload) = match vm.wait_state() {
            VmWaitState::Running => ("running", json!(null)),
            VmWaitState::Dialogue(d) => (
                "dialogue",
                json!({
                    "script": d.script,
                    "pc": d.pc,
                    "speaker": d.speaker,
                    "text": d.text,
                    "bbcode_text": d.bbcode_text,
                    "voice_id": d.voice_id,
                    "is_read": d.is_read,
                }),
            ),
            VmWaitState::Select(choices) => ("select", json!(choices)),
            VmWaitState::HotMenu(hm) => ("hot_menu", json!(hm)),
            VmWaitState::WaitMs(ms) => ("wait_ms", json!({ "ms": ms })),
            VmWaitState::SystemOverlay(kind) => ("system_overlay", json!(kind)),
            VmWaitState::Ended => ("ended", json!(null)),
        };

        let g = vm.global_data();
        let st = vm.stage();
        json!({
            "initialized": true,
            "script": vm.current_script(),
            "pc": vm.pc(),
            "call_stack_depth": vm.call_stack().len(),
            "wait_kind": wait_kind,
            "wait_payload": wait_payload,
            "language": lang_str,
            "in_title": st.in_title,
            "in_recollection": vm.in_recollection(),
            "text_window_visible": st.text_window_visible,
            "save_enabled": st.save_enabled,
            "skip_enabled": st.skip_enabled,
            "active_video_id": st.active_video_id,
            "stage_frame_rev": vm.stage_frame_rev(),
            "config": {
                "vulgar_highlight": g.vulgar_highlight,
                "pubic_hair_hidden": vm.is_pubic_hair_hidden(),
                "cross_section_hidden": vm.is_cross_section_hidden(),
                "anime_disabled": vm.is_anime_disabled(),
                "scat_filter": vm.is_scat_filter(),
                "h_prefs": [
                    vm.get_h_preference(0),
                    vm.get_h_preference(1),
                    vm.get_h_preference(2),
                    vm.get_h_preference(3),
                ],
                "full_open": g.full_open,
                "bgm_volume": g.bgm_volume,
                "se_volume": g.se_volume,
                "voice_volume": g.voice_volume,
                "video_volume": g.video_volume,
                "chara_voice_volumes": g.chara_voice_volumes,
                "text_speed": g.text_speed,
                "auto_speed_ms": g.auto_speed_ms,
                "skip_unread": g.skip_unread,
                "keep_auto_skip_after_choice": g.keep_auto_skip_after_choice,
                "font_style": g.font_style,
                "read_text_color": g.read_text_color,
                "voice_cut_on_advance": g.voice_cut_on_advance,
                "ecstasy_navi_enabled": g.ecstasy_navi_enabled,
                "fade_effect_enabled": g.fade_effect_enabled,
                "fullscreen_window": g.fullscreen_window,
                "window_opacity": g.window_opacity,
                "confirm_save": g.confirm_save,
                "confirm_load": g.confirm_load,
            }
        })
        .to_string()
    }

    fn guarded_bool<F>(&mut self, name: &str, f: F) -> bool
    where
        F: FnOnce(&mut Self) -> Result<bool, Box<dyn std::error::Error>>,
    {
        match catch_unwind(AssertUnwindSafe(|| f(self))) {
            Ok(Ok(v)) => v,
            Ok(Err(e)) => {
                godot_error!("[GdIronEngine::{name}] 运行错误: {e}");
                false
            }
            Err(_) => {
                godot_error!("[GdIronEngine::{name}] 捕获 Rust panic，已安全拦截防止崩溃");
                false
            }
        }
    }

    fn guarded_gstring<F>(&self, name: &str, f: F) -> GString
    where
        F: FnOnce(&Self) -> Result<String, Box<dyn std::error::Error>>,
    {
        match catch_unwind(AssertUnwindSafe(|| f(self))) {
            Ok(Ok(v)) => GString::from(&v),
            Ok(Err(e)) => {
                godot_error!("[GdIronEngine::{name}] 运行错误: {e}");
                GString::new()
            }
            Err(_) => {
                godot_error!("[GdIronEngine::{name}] 捕获 Rust panic，已安全拦截防止崩溃");
                GString::new()
            }
        }
    }

    fn guarded_gstring_mut<F>(&mut self, name: &str, f: F) -> GString
    where
        F: FnOnce(&mut Self) -> Result<String, Box<dyn std::error::Error>>,
    {
        match catch_unwind(AssertUnwindSafe(|| f(self))) {
            Ok(Ok(v)) => GString::from(&v),
            Ok(Err(e)) => {
                godot_error!("[GdIronEngine::{name}] 运行错误: {e}");
                GString::new()
            }
            Err(_) => {
                godot_error!("[GdIronEngine::{name}] 捕获 Rust panic，已安全拦截防止崩溃");
                GString::new()
            }
        }
    }

    fn guarded_opt<T, F>(&self, name: &str, f: F) -> Option<T>
    where
        F: FnOnce(&Self) -> Result<Option<T>, Box<dyn std::error::Error>>,
    {
        match catch_unwind(AssertUnwindSafe(|| f(self))) {
            Ok(Ok(v)) => v,
            Ok(Err(e)) => {
                godot_error!("[GdIronEngine::{name}] 运行错误: {e}");
                None
            }
            Err(_) => {
                godot_error!("[GdIronEngine::{name}] 捕获 Rust panic，已安全拦截防止崩溃");
                None
            }
        }
    }

    fn guarded_opt_mut<T, F>(&mut self, name: &str, f: F) -> Option<T>
    where
        F: FnOnce(&mut Self) -> Result<Option<T>, Box<dyn std::error::Error>>,
    {
        match catch_unwind(AssertUnwindSafe(|| f(self))) {
            Ok(Ok(v)) => v,
            Ok(Err(e)) => {
                godot_error!("[GdIronEngine::{name}] 运行错误: {e}");
                None
            }
            Err(_) => {
                godot_error!("[GdIronEngine::{name}] 捕获 Rust panic，已安全拦截防止崩溃");
                None
            }
        }
    }
}

fn serialize_vm_event(ev: &VmEvent) -> String {
    match ev {
        VmEvent::PlayBgm { track_id, fade_ms } => {
            json!({ "type": "play_bgm", "track_id": track_id, "fade_ms": fade_ms })
        }
        VmEvent::StopBgm => json!({ "type": "stop_bgm" }),
        VmEvent::FadeBgm { fade_ms } => json!({ "type": "fade_bgm", "fade_ms": fade_ms }),
        VmEvent::PlaySe { name, param } => {
            json!({ "type": "play_se", "name": name, "param": param })
        }
        VmEvent::StopSe => json!({ "type": "stop_se" }),
        VmEvent::PlayHSe {
            channel,
            name,
            param,
        } => json!({ "type": "play_hse", "channel": channel, "name": name, "param": param }),
        VmEvent::StopHSe { channel } => json!({ "type": "stop_hse", "channel": channel }),
        VmEvent::PlayVoice { voice_id } => {
            json!({ "type": "play_voice", "voice_id": voice_id })
        }
        VmEvent::StopAllAudio => json!({ "type": "stop_all_audio" }),
        VmEvent::PlayVideo {
            video_id,
            raw_path,
            loop_play,
        } => json!({
            "type": "play_video",
            "video_id": video_id,
            "raw_path": raw_path,
            "loop_play": loop_play,
        }),
        VmEvent::StopVideo => json!({ "type": "stop_video" }),
        VmEvent::ScreenFlash {
            r,
            g,
            b,
            t1,
            t2,
            t3,
        } => json!({
            "type": "screen_flash",
            "r": r, "g": g, "b": b, "t1": t1, "t2": t2, "t3": t3,
        }),
        VmEvent::ScreenShake { param } => json!({ "type": "screen_shake", "param": param }),
    }
    .to_string()
}
