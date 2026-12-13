//! 确定性单向数据流虚拟机 IronVm（唯一真源：4 域变量、子脚本栈、四大开关、双语热切无副作用、跨语种存档）。

use crate::compositor::{
    downsample_rgba, CompositeLayerSpec, StageCompositor, DEFAULT_CPU_LRU_BYTES, STAGE_HEIGHT,
    STAGE_WIDTH,
};
use crate::script::{ChoiceItem, CmpOp, DualScriptBank, HotRectItem, Language, OpCode, VarWriteOp};
use crate::tables::SystemTables;
use crate::vpak::VpakReader;
use crate::{IronError, IronResult};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet, HashMap, VecDeque};
use std::path::Path;

pub const SCOPE_TEMP: u8 = 1;
pub const SCOPE_SCENARIO: u8 = 2;
pub const SCOPE_GLOBAL: u8 = 4;
pub const SCOPE_SYSTEM: u8 = 5;

pub const SYS_PUBIC_RENDER: u16 = 14;
pub const SYS_H_PREF_I: u16 = 110;
pub const SYS_H_PREF_F: u16 = 111;
pub const SYS_H_PREF_P: u16 = 112;
pub const SYS_H_PREF_E: u16 = 113;
pub const SYS_PUBIC_SWITCH: u16 = 200;
pub const SYS_DANMEN_HIDDEN: u16 = 220;
pub const SYS_NOANIME: u16 = 221;
pub const SYS_SCAT_FILTER: u16 = 222;

const MAX_BACKLOG: usize = 200;
const MAX_STEP_OPS: usize = 50_000;

/// 子脚本调用栈帧。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CallFrame {
    pub script: String,
    pub return_pc: usize,
}

/// 单条对白展现载荷（可按当前语言无副作用即时重建）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DialoguePayload {
    pub script: String,
    pub pc: usize,
    pub speaker: String,
    pub text: String,
    pub bbcode_text: String,
    pub voice_id: Option<String>,
    /// 本句在抵达前是否已被阅读过（驱动「已读文字变色」与「仅已读快进」）。
    #[serde(default)]
    pub is_read: bool,
}

/// 热区菜单状态（如标题页、服装选择、鉴赏页）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HotMenuPayload {
    pub base_img: String,
    pub hover_or_atlas_img: String,
    pub rects: Vec<HotRectItem>,
    pub right_cancel_label: Option<String>,
}

/// 系统级覆盖窗请求。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SystemOverlayKind {
    Config,
    Load,
    Readme,
    ExitGame,
}

/// VM 当前等待交互状态。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum VmWaitState {
    Running,
    Dialogue(DialoguePayload),
    Select(Vec<ChoiceItem>),
    HotMenu(HotMenuPayload),
    WaitMs(u32),
    SystemOverlay(SystemOverlayKind),
    Ended,
}

/// 单次推进产生的瞬时事件（音频、特效、视频），消费后清空；双语热切绝不重发。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum VmEvent {
    PlayBgm { track_id: String, fade_ms: u16 },
    StopBgm,
    FadeBgm { fade_ms: u16 },
    PlaySe { name: String, param: u16 },
    StopSe,
    PlayHSe { channel: u8, name: String, param: u16 },
    StopHSe { channel: u8 },
    PlayVoice { voice_id: String },
    StopAllAudio,
    PlayVideo { video_id: String, raw_path: String, loop_play: bool },
    StopVideo,
    ScreenFlash { r: u8, g: u8, b: u8, t1: u16, t2: u16, t3: u16 },
    ScreenShake { param: u16 },
}

/// 舞台持久快照（用于存读档精确补绘）。
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct StageState {
    pub bg: Option<String>,
    pub chara_layers: Vec<(String, i32, i32)>,
    pub ext_layer: Option<String>,
    pub ecstasy_navi: Option<String>,
    pub active_video_id: Option<String>,
    pub active_video_raw: Option<String>,
    pub text_window_visible: bool,
    pub save_enabled: bool,
    pub skip_enabled: bool,
    pub in_title: bool,
    pub shortcut_visible: [bool; 3],
}

/// 音频持久快照（用于读档恢复背景乐与循环 H 音效）。
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct AudioState {
    pub bgm_track: Option<String>,
    pub hse1: Option<String>,
    pub hse2: Option<String>,
}

/// 履历索引项（存脚本坐标锚点，支持履历页随中/日双语同步切换）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BacklogRef {
    pub script: String,
    pub pc: usize,
    pub voice_id: Option<String>,
}

/// 跨语种互通存档快照（仅记录脚本坐标、调用栈、变量与舞台/音频状态）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SaveSnapshot {
    pub schema_version: u32,
    pub script: String,
    pub pc: usize,
    pub call_stack: Vec<CallFrame>,
    pub temp_vars: BTreeMap<u16, u16>,
    pub scenario_vars: BTreeMap<u16, u16>,
    pub stage: StageState,
    pub audio: AudioState,
    pub backlog: Vec<BacklogRef>,
}

/// 存档槽展示元数据（支持 180 格 + 快速/自动存档，中/日双语摘要互通）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SaveSlotMeta {
    pub slot_id: i32,
    pub timestamp: String,
    pub script: String,
    pub pc: usize,
    pub preview_cn: String,
    pub preview_jp: String,
    pub in_subscript: bool,
}

/// 磁盘存档文件封装（元数据 + 跨语种状态快照）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SaveSlotFile {
    pub meta: SaveSlotMeta,
    pub snapshot: SaveSnapshot,
}

/// 音乐室曲目信息（8 首原版 BGM + 第 9 首特典广播剧）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BgmTrackInfo {
    pub id: String,
    pub key: String,
    pub title: String,
    pub sample_rate: u32,
    pub loop_start_sample: u64,
    pub is_bonus: bool,
}

/// 鉴赏分页条目（CG / 回想通用）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GalleryItemInfo {
    pub index: usize,
    pub id: String,
    pub unlocked: bool,
}

/// 单个事件 CG 分组摘要与组内差分列表（点击缩略图后按组逐张浏览差分）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HcgGroupInfo {
    pub index: usize,
    pub id: String,
    pub chara: String,
    pub cover_id: String,
    pub unlocked: bool,
    pub unlocked_count: usize,
    pub total_count: usize,
    pub items: Vec<GalleryItemInfo>,
}

/// 各角色 CG 分组计数汇总（供角色筛选栏使用）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CharaGroupCount {
    pub chara: String,
    pub group_count: usize,
    pub unlocked_groups: usize,
}

/// 分组 CG 鉴赏分页结果。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HcgGroupPage {
    pub total_groups: usize,
    pub total_cgs: usize,
    pub unlocked_cgs: usize,
    pub all_groups_count: usize,
    pub chara_counts: Vec<CharaGroupCount>,
    pub groups: Vec<HcgGroupInfo>,
}

fn default_vol_bgm() -> f32 {
    0.75
}
fn default_vol_se() -> f32 {
    0.85
}
fn default_vol_voice() -> f32 {
    1.0
}
fn default_vol_video() -> f32 {
    0.9
}
fn default_text_speed() -> u32 {
    50
}
fn default_auto_speed_ms() -> u32 {
    1800
}
fn default_chara_voice_volumes() -> [f32; 8] {
    [1.0; 8]
}
fn default_true() -> bool {
    true
}
fn default_window_opacity() -> f32 {
    0.85
}

/// 全局持久配置（跨存档共享：global/system 变量、鉴赏解锁集、语言偏好、全量 PC 3 页设置与已读追踪）。
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GlobalPersistentData {
    pub schema_version: u32,
    pub language: Language,
    pub vulgar_highlight: bool,
    pub global_vars: BTreeMap<u16, u16>,
    pub system_vars: BTreeMap<u16, u16>,
    pub unlocked_hcg: BTreeSet<String>,
    pub unlocked_hsc: BTreeSet<String>,
    pub full_open: bool,
    #[serde(default = "default_vol_bgm")]
    pub bgm_volume: f32,
    #[serde(default = "default_vol_se")]
    pub se_volume: f32,
    #[serde(default = "default_vol_voice")]
    pub voice_volume: f32,
    #[serde(default = "default_vol_video")]
    pub video_volume: f32,
    /// 8 组角色独立语音音量（对应 `_system` `[CHARACTER]`: c01..c05, c07=ノエル, c06=ナヴァーリ, etc）。
    #[serde(default = "default_chara_voice_volumes")]
    pub chara_voice_volumes: [f32; 8],
    #[serde(default = "default_text_speed")]
    pub text_speed: u32,
    #[serde(default = "default_auto_speed_ms")]
    pub auto_speed_ms: u32,
    #[serde(default)]
    pub skip_unread: bool,
    /// 选项后是否继续保持自动播放/快进（`S_SKIP_S_STOP`：false=停止, true=继续）。
    #[serde(default)]
    pub keep_auto_skip_after_choice: bool,
    /// 字体风格（0=默认黑体, 1=明朝衬线, 2=圆体）。
    #[serde(default)]
    pub font_style: u8,
    /// 已读文字变色（`S_READ_TEXT_COLOR`）。
    #[serde(default = "default_true")]
    pub read_text_color: bool,
    /// 翻页时是否打断上一句语音（`S_VOICE_CUT`）。
    #[serde(default = "default_true")]
    pub voice_cut_on_advance: bool,
    /// 射精倒计时导航（`S_ECSTACY_NAVI`）。
    #[serde(default = "default_true")]
    pub ecstasy_navi_enabled: bool,
    /// 画面淡入淡出/闪烁过渡效果（`S_GRAPHIC`）。
    #[serde(default = "default_true")]
    pub fade_effect_enabled: bool,
    /// PC 端全屏开关（`S_SCREEN`：false=窗口, true=全屏）。
    #[serde(default)]
    pub fullscreen_window: bool,
    /// 对话框不透明度（`S_WINDOW_STAT`：0.0..=1.0）。
    #[serde(default = "default_window_opacity")]
    pub window_opacity: f32,
    /// 存档确认弹窗（`S_MES_CONFIRM`）。
    #[serde(default = "default_true")]
    pub confirm_save: bool,
    /// 读档确认弹窗（`S_MES_CONFIRM`）。
    #[serde(default = "default_true")]
    pub confirm_load: bool,
    /// 已读对白坐标表（脚本名 -> 已读 pc 集合，跨存档共享）。
    #[serde(default)]
    pub read_lines: BTreeMap<String, BTreeSet<usize>>,
}

impl Default for GlobalPersistentData {
    fn default() -> Self {
        Self {
            schema_version: 2,
            language: Language::Cn,
            vulgar_highlight: true,
            global_vars: BTreeMap::new(),
            system_vars: BTreeMap::new(),
            unlocked_hcg: BTreeSet::new(),
            unlocked_hsc: BTreeSet::new(),
            full_open: false,
            bgm_volume: default_vol_bgm(),
            se_volume: default_vol_se(),
            voice_volume: default_vol_voice(),
            video_volume: default_vol_video(),
            chara_voice_volumes: default_chara_voice_volumes(),
            text_speed: default_text_speed(),
            auto_speed_ms: default_auto_speed_ms(),
            skip_unread: false,
            keep_auto_skip_after_choice: false,
            font_style: 0,
            read_text_color: true,
            voice_cut_on_advance: true,
            ecstasy_navi_enabled: true,
            fade_effect_enabled: true,
            fullscreen_window: false,
            window_opacity: default_window_opacity(),
            confirm_save: true,
            confirm_load: true,
            read_lines: BTreeMap::new(),
        }
    }
}

#[derive(Debug, Clone, Deserialize)]
struct ManifestBgmEntry {
    key: String,
    #[serde(default)]
    title: Option<String>,
    #[serde(default = "default_sample_rate")]
    sample_rate: u32,
    #[serde(default)]
    loop_start_sample: u64,
    #[serde(default)]
    is_bonus: bool,
}

fn default_sample_rate() -> u32 {
    44_100
}

#[derive(Debug, Default, Deserialize)]
struct ManifestSubset {
    #[serde(default)]
    movie_lookup: HashMap<String, String>,
    #[serde(default)]
    bgm_loops: BTreeMap<String, ManifestBgmEntry>,
}

/// 确定性单向状态机与资源中枢。
pub struct IronVm {
    scripts: DualScriptBank,
    tables: SystemTables,
    img_vpak: VpakReader,
    audio_vpak: VpakReader,
    compositor: StageCompositor,
    movie_lookup: HashMap<String, String>,
    bgm_tracks: Vec<BgmTrackInfo>,
    in_recollection: bool,

    current_script: String,
    pc: usize,
    call_stack: Vec<CallFrame>,

    temp_vars: BTreeMap<u16, u16>,
    scenario_vars: BTreeMap<u16, u16>,
    global_data: GlobalPersistentData,

    stage: StageState,
    audio: AudioState,
    wait_state: VmWaitState,
    pending_events: Vec<VmEvent>,
    backlog: VecDeque<BacklogRef>,

    // 临时热区菜单构建缓冲
    building_rects: Vec<HotRectItem>,
    building_right_cancel: Option<String>,
    rng_state: u64,
}

impl IronVm {
    /// 从外置资产目录挂载 `scripts.vpak`、`img.vpak`、`audio.vpak` 与 `manifest.json`。
    pub fn open_assets_dir<P: AsRef<Path>>(assets_dir: P) -> IronResult<Self> {
        let dir = assets_dir.as_ref();
        let scripts_vpak = VpakReader::open(dir.join("scripts.vpak"))?;
        let img_vpak = VpakReader::open(dir.join("img.vpak"))?;
        let audio_vpak = VpakReader::open(dir.join("audio.vpak"))?;
        let mut tables = SystemTables::load_from_vpak(&scripts_vpak)?;
        tables.populate_real_chara_view(&img_vpak);

        let manifest: ManifestSubset = match std::fs::read_to_string(dir.join("manifest.json")) {
            Ok(s) => serde_json::from_str::<ManifestSubset>(&s).unwrap_or_default(),
            Err(_) => ManifestSubset::default(),
        };
        let mut bgm_tracks = Vec::new();
        for (id, entry) in manifest.bgm_loops {
            let title = entry.title.unwrap_or_else(|| format!("BGM {id}"));
            bgm_tracks.push(BgmTrackInfo {
                id,
                key: entry.key,
                title,
                sample_rate: entry.sample_rate,
                loop_start_sample: entry.loop_start_sample,
                is_bonus: entry.is_bonus,
            });
        }
        if bgm_tracks.is_empty() {
            for i in 1..=8 {
                bgm_tracks.push(BgmTrackInfo {
                    id: format!("{i:02}"),
                    key: format!("bgm/{i:02}"),
                    title: format!("BGM {i:02}"),
                    sample_rate: 44_100,
                    loop_start_sample: 0,
                    is_bonus: false,
                });
            }
            if audio_vpak.get_entry("bgm/09_bonus").is_some() {
                bgm_tracks.push(BgmTrackInfo {
                    id: "09_bonus".to_string(),
                    key: "bgm/09_bonus".to_string(),
                    title: "イヨ_【太陽の痴女】".to_string(),
                    sample_rate: 48_000,
                    loop_start_sample: 0,
                    is_bonus: true,
                });
            }
        }

        Ok(Self {
            scripts: DualScriptBank::new(scripts_vpak),
            tables,
            img_vpak,
            audio_vpak,
            compositor: StageCompositor::new(DEFAULT_CPU_LRU_BYTES),
            movie_lookup: manifest.movie_lookup,
            bgm_tracks,
            in_recollection: false,
            current_script: "start".to_string(),
            pc: 0,
            call_stack: Vec::new(),
            temp_vars: BTreeMap::new(),
            scenario_vars: BTreeMap::new(),
            global_data: GlobalPersistentData::default(),
            stage: StageState {
                text_window_visible: true,
                save_enabled: true,
                skip_enabled: true,
                ..Default::default()
            },
            audio: AudioState::default(),
            wait_state: VmWaitState::Running,
            pending_events: Vec::new(),
            backlog: VecDeque::with_capacity(MAX_BACKLOG),
            building_rects: Vec::new(),
            building_right_cancel: None,
            rng_state: 0x9E37_79B9_7F4A_7C15,
        })
    }

    pub fn tables(&self) -> &SystemTables {
        &self.tables
    }

    pub fn scripts_mut(&mut self) -> &mut DualScriptBank {
        &mut self.scripts
    }

    pub fn img_vpak(&self) -> &VpakReader {
        &self.img_vpak
    }

    pub fn audio_vpak(&self) -> &VpakReader {
        &self.audio_vpak
    }

    pub fn current_script(&self) -> &str {
        &self.current_script
    }

    pub fn pc(&self) -> usize {
        self.pc
    }

    pub fn call_stack(&self) -> &[CallFrame] {
        &self.call_stack
    }

    pub fn stage(&self) -> &StageState {
        &self.stage
    }

    pub fn audio(&self) -> &AudioState {
        &self.audio
    }

    pub fn wait_state(&self) -> &VmWaitState {
        &self.wait_state
    }

    pub fn language(&self) -> Language {
        self.global_data.language
    }

    pub fn global_data(&self) -> &GlobalPersistentData {
        &self.global_data
    }

    pub fn set_global_data(&mut self, data: GlobalPersistentData) {
        self.global_data = data;
        self.compositor.mark_dirty();
    }

    pub fn global_data_mut(&mut self) -> &mut GlobalPersistentData {
        &mut self.global_data
    }

    pub fn in_recollection(&self) -> bool {
        self.in_recollection
    }

    /// 切换淫语标红开关并原地无副作用重建当前对白 BBCode。
    pub fn set_vulgar_highlight(&mut self, enabled: bool) -> IronResult<()> {
        if self.global_data.vulgar_highlight == enabled {
            return Ok(());
        }
        self.global_data.vulgar_highlight = enabled;
        if let VmWaitState::Dialogue(d) = self.wait_state.clone() {
            if let Some(mut rebuilt) = self.build_dialogue_at(&d.script, d.pc)? {
                rebuilt.is_read = d.is_read;
                self.wait_state = VmWaitState::Dialogue(rebuilt);
            }
        }
        Ok(())
    }

    /// 消费本轮推进产生的一次性事件。
    pub fn drain_events(&mut self) -> Vec<VmEvent> {
        std::mem::take(&mut self.pending_events)
    }

    // === 变量域读写 ===

    pub fn get_var(&self, scope: u8, id: u16) -> u16 {
        let map = match scope {
            SCOPE_TEMP => &self.temp_vars,
            SCOPE_SCENARIO => &self.scenario_vars,
            SCOPE_GLOBAL => &self.global_data.global_vars,
            SCOPE_SYSTEM => &self.global_data.system_vars,
            _ => return 0,
        };
        map.get(&id).copied().unwrap_or(0)
    }

    pub fn set_var(&mut self, scope: u8, id: u16, val: u16) {
        let map = match scope {
            SCOPE_TEMP => &mut self.temp_vars,
            SCOPE_SCENARIO => &mut self.scenario_vars,
            SCOPE_GLOBAL => &mut self.global_data.global_vars,
            SCOPE_SYSTEM => &mut self.global_data.system_vars,
            _ => return,
        };
        map.insert(id, val);
        if scope == SCOPE_SYSTEM && (id == SYS_PUBIC_SWITCH || id == SYS_PUBIC_RENDER) {
            self.compositor.mark_dirty();
        }
    }

    // === 四大特色开关与 H 偏好便捷控制 ===

    /// 陰毛开关（同步 `sys[200]` 与 `sys[14]` 并触发舞台补绘）。
    pub fn set_pubic_hair_hidden(&mut self, hidden: bool) {
        let v = u16::from(hidden);
        self.global_data.system_vars.insert(SYS_PUBIC_SWITCH, v);
        self.global_data.system_vars.insert(SYS_PUBIC_RENDER, v);
        self.compositor.mark_dirty();
    }

    pub fn is_pubic_hair_hidden(&self) -> bool {
        self.get_var(SCOPE_SYSTEM, SYS_PUBIC_RENDER) != 0
            || self.get_var(SCOPE_SYSTEM, SYS_PUBIC_SWITCH) != 0
    }

    /// 断面图开关（`sys[220]`：true=隐藏，false=显示）。
    pub fn set_cross_section_hidden(&mut self, hidden: bool) {
        self.set_var(SCOPE_SYSTEM, SYS_DANMEN_HIDDEN, u16::from(hidden));
    }

    pub fn is_cross_section_hidden(&self) -> bool {
        self.get_var(SCOPE_SYSTEM, SYS_DANMEN_HIDDEN) != 0
    }

    /// 动态动画开关（`sys[221]`：true=走 noanime 静态差分，false=播放动态 MP4）。
    pub fn set_anime_disabled(&mut self, disabled: bool) {
        self.set_var(SCOPE_SYSTEM, SYS_NOANIME, u16::from(disabled));
    }

    pub fn is_anime_disabled(&self) -> bool {
        self.get_var(SCOPE_SYSTEM, SYS_NOANIME) != 0
    }

    /// 排便剧情过滤开关（`sys[222]`：true=跳过过滤，false=完整演出）。
    pub fn set_scat_filter(&mut self, enabled: bool) {
        self.set_var(SCOPE_SYSTEM, SYS_SCAT_FILTER, u16::from(enabled));
    }

    pub fn is_scat_filter(&self) -> bool {
        self.get_var(SCOPE_SYSTEM, SYS_SCAT_FILTER) != 0
    }

    /// 四大 H 偏好预设（idx 0..4 对应 `sys[110..113]`，取值 0=询问 / 1=选项A / 2=选项B）。
    pub fn set_h_preference(&mut self, idx: u16, value: u16) {
        if idx < 4 {
            self.set_var(SCOPE_SYSTEM, SYS_H_PREF_I + idx, value.min(2));
        }
    }

    pub fn get_h_preference(&self, idx: u16) -> u16 {
        if idx < 4 {
            self.get_var(SCOPE_SYSTEM, SYS_H_PREF_I + idx).min(2)
        } else {
            0
        }
    }

    /// Full Open 一键全解锁或关闭。
    pub fn set_full_open(&mut self, unlock: bool) {
        self.global_data.full_open = unlock;
    }

    /// 年代记 Reset：清空全部 CG / H 回想解锁记录并关闭 Full Open。
    pub fn reset_gallery_unlocks(&mut self) {
        self.global_data.unlocked_hcg.clear();
        self.global_data.unlocked_hsc.clear();
        self.global_data.full_open = false;
    }

    /// 射精倒计时导航显示开关（控制 `EcstasyNavi` 叠加显隐并触发舞台补绘）。
    pub fn set_ecstasy_navi_enabled(&mut self, enabled: bool) {
        if self.global_data.ecstasy_navi_enabled != enabled {
            self.global_data.ecstasy_navi_enabled = enabled;
            self.compositor.mark_dirty();
        }
    }

    /// 查询某脚本坐标是否已被阅读过。
    pub fn is_line_read(&self, script: &str, pc: usize) -> bool {
        self.global_data
            .read_lines
            .get(&script.to_ascii_lowercase())
            .map(|set| set.contains(&pc))
            .unwrap_or(false)
    }

    /// 标记某脚本坐标为已读。
    pub fn mark_line_read(&mut self, script: &str, pc: usize) {
        self.global_data
            .read_lines
            .entry(script.to_ascii_lowercase())
            .or_default()
            .insert(pc);
    }

    pub fn is_hcg_unlocked(&self, name: &str) -> bool {
        self.global_data.full_open
            || self
                .global_data
                .unlocked_hcg
                .contains(&name.to_ascii_lowercase())
    }

    pub fn is_hsc_unlocked(&self, name: &str) -> bool {
        self.global_data.full_open
            || self
                .global_data
                .unlocked_hsc
                .contains(&name.to_ascii_lowercase())
    }

    /// 无副作用双语热切换：仅重读当前 `(script, pc)` 展示文本或选项，严禁重触发语音、变量或事件。
    pub fn set_language(&mut self, lang: Language) -> IronResult<()> {
        if self.global_data.language == lang {
            return Ok(());
        }
        self.global_data.language = lang;

        // 仅刷新当前停驻态的显示文案，严禁碰 pending_events / 变量 / 调用栈
        match self.wait_state.clone() {
            VmWaitState::Dialogue(d) => {
                if let Some(mut rebuilt) = self.build_dialogue_at(&d.script, d.pc)? {
                    rebuilt.is_read = d.is_read;
                    self.wait_state = VmWaitState::Dialogue(rebuilt);
                }
            }
            VmWaitState::Select(_) => {
                if let Some(inst) = self
                    .scripts
                    .get_instruction(lang, &self.current_script, self.pc)?
                {
                    if let OpCode::Select { choices } = inst.op {
                        self.wait_state = VmWaitState::Select(choices);
                    }
                }
            }
            _ => {}
        }
        Ok(())
    }

    /// 按当前语言实时解析全部履历对白。
    pub fn resolve_backlog(&mut self) -> IronResult<Vec<DialoguePayload>> {
        let refs: Vec<BacklogRef> = self.backlog.iter().cloned().collect();
        let mut out = Vec::with_capacity(refs.len());
        for r in refs {
            if let Some(d) = self.build_dialogue_at(&r.script, r.pc)? {
                out.push(d);
            }
        }
        Ok(out)
    }

    // === 直跳与推进 ===

    /// 跳转到指定脚本及可选标签（用于开局、回想室入口及本地直跳调试断点）。
    pub fn jump_to_script(&mut self, script_name: &str, label: Option<&str>) -> IronResult<()> {
        let lower = script_name.to_ascii_lowercase();
        let lang = self.global_data.language;
        let target_pc = {
            let sc = self.scripts.get_script(lang, &lower)?;
            match label {
                Some(lbl) => sc.labels.get(lbl).copied().ok_or_else(|| {
                    IronError::NotFound(format!("脚本 {lower} 缺少标签 {lbl}"))
                })?,
                None => 0,
            }
        };
        self.current_script = lower;
        self.pc = target_pc;
        self.wait_state = VmWaitState::Running;
        Ok(())
    }

    /// 用户点击推进（或等待结束）后继续执行至下一个交互停驻点。
    pub fn advance(&mut self) -> IronResult<&VmWaitState> {
        match self.wait_state {
            VmWaitState::Dialogue(_) | VmWaitState::WaitMs(_) | VmWaitState::SystemOverlay(_) => {
                self.pc += 1;
                self.wait_state = VmWaitState::Running;
            }
            VmWaitState::Running => {}
            VmWaitState::Select(_) | VmWaitState::HotMenu(_) | VmWaitState::Ended => {
                return Ok(&self.wait_state);
            }
        }
        self.run_until_wait()
    }

    /// 玩家选择分支选项（索引 `idx`）。
    pub fn choose_option(&mut self, idx: usize) -> IronResult<&VmWaitState> {
        let target_label = match &self.wait_state {
            VmWaitState::Select(choices) => choices
                .get(idx)
                .map(|c| c.target_label.clone())
                .ok_or_else(|| IronError::NotFound(format!("选项索引越界: {idx}")))?,
            _ => {
                return Err(IronError::InvalidVpak(
                    "当前不在 Select 状态，无法提交选项".into(),
                ));
            }
        };
        self.jump_local_label(&target_label)?;
        self.wait_state = VmWaitState::Running;
        self.run_until_wait()
    }

    /// 玩家点击热区按钮（按索引或标签）。
    pub fn choose_hot_label(&mut self, label: &str) -> IronResult<&VmWaitState> {
        self.jump_local_label(label)?;
        self.wait_state = VmWaitState::Running;
        self.run_until_wait()
    }

    /// 按画布坐标命中测试原版 HotMenu 热区并提交跳转（未命中返回 Ok(false)）。
    pub fn hot_menu_click(&mut self, x: i32, y: i32) -> IronResult<bool> {
        let target = match &self.wait_state {
            VmWaitState::HotMenu(hm) => hm
                .rects
                .iter()
                .find(|r| {
                    let rx = r.x as i32;
                    let ry = r.y as i32;
                    x >= rx && x <= rx + r.w as i32 && y >= ry && y <= ry + r.h as i32
                })
                .map(|r| r.target_label.clone()),
            _ => None,
        };
        if let Some(lbl) = target {
            self.choose_hot_label(&lbl)?;
            return Ok(true);
        }
        Ok(false)
    }

    /// 右键/返回键取消当前 HotMenu 热区（若脚本声明了取消标签）。
    pub fn hot_menu_cancel(&mut self) -> IronResult<bool> {
        let cancel = match &self.wait_state {
            VmWaitState::HotMenu(hm) => hm.right_cancel_label.clone(),
            _ => None,
        };
        if let Some(lbl) = cancel {
            self.choose_hot_label(&lbl)?;
            return Ok(true);
        }
        Ok(false)
    }

    /// 开启全新游戏流程（重置临时/剧情变量、调用栈、舞台与履历，直接从主控 `00_00` 进入）。
    pub fn start_new_game(&mut self) -> IronResult<&VmWaitState> {
        self.in_recollection = false;
        self.call_stack.clear();
        self.temp_vars.clear();
        self.scenario_vars.clear();
        self.backlog.clear();
        self.audio = AudioState::default();
        self.stage = StageState {
            text_window_visible: true,
            save_enabled: true,
            skip_enabled: true,
            in_title: false,
            ..Default::default()
        };
        self.pending_events.clear();
        self.pending_events.push(VmEvent::StopAllAudio);
        self.pending_events.push(VmEvent::StopVideo);
        self.compositor.mark_dirty();
        self.jump_to_script("00_00", None)?;
        self.run_until_wait()
    }

    /// 返回标题界面（清现场、停音视频并复位标题标志）。
    pub fn return_to_title(&mut self) {
        self.in_recollection = false;
        self.call_stack.clear();
        self.temp_vars.clear();
        self.scenario_vars.clear();
        self.audio = AudioState::default();
        self.stage = StageState {
            bg: Some("a/title_00".to_string()),
            text_window_visible: false,
            save_enabled: false,
            skip_enabled: false,
            in_title: true,
            ..Default::default()
        };
        self.wait_state = VmWaitState::Ended;
        self.pending_events.clear();
        self.pending_events.push(VmEvent::StopAllAudio);
        self.pending_events.push(VmEvent::StopVideo);
        self.pending_events.push(VmEvent::PlayBgm {
            track_id: "01".to_string(),
            fade_ms: 300,
        });
        self.compositor.mark_dirty();
    }

    /// 进入 H 回想室指定场景（置 `scenario[0xFA] = 1` 原版回想标志并启动脚本）。
    pub fn enter_recollection(&mut self, hsc_script: &str) -> IronResult<&VmWaitState> {
        let lower = hsc_script.to_ascii_lowercase();
        self.in_recollection = true;
        self.call_stack.clear();
        self.temp_vars.clear();
        self.scenario_vars.clear();
        // 原版回想标志：scenario[0xFA] = 1，使脚本进入回想入口分支并在结尾 RETURN
        self.scenario_vars.insert(0xFA, 1);
        self.backlog.clear();
        self.audio = AudioState::default();
        self.stage = StageState {
            text_window_visible: true,
            save_enabled: false,
            skip_enabled: true,
            in_title: false,
            ..Default::default()
        };
        self.pending_events.clear();
        self.pending_events.push(VmEvent::StopAllAudio);
        self.pending_events.push(VmEvent::StopVideo);
        self.compositor.mark_dirty();
        self.global_data.unlocked_hsc.insert(lower.clone());
        self.jump_to_script(&lower, None)?;
        self.run_until_wait()
    }

    /// 构建包含中/日双语摘要的磁盘存档封装 JSON（180 格 + QS/Auto 通用）。
    pub fn save_slot_json(&mut self, slot_id: i32, timestamp: String) -> IronResult<String> {
        let snapshot = self.save_snapshot();
        let script = self.current_script.clone();
        let pc = self.pc;
        let preview_cn = self.extract_preview_line(Language::Cn, &script, pc);
        let preview_jp = self.extract_preview_line(Language::Jp, &script, pc);
        let file = SaveSlotFile {
            meta: SaveSlotMeta {
                slot_id,
                timestamp,
                script,
                pc,
                preview_cn,
                preview_jp,
                in_subscript: !self.call_stack.is_empty(),
            },
            snapshot,
        };
        Ok(serde_json::to_string_pretty(&file)?)
    }

    /// 从存档 JSON 加载（兼容 `SaveSlotFile` 或裸 `SaveSnapshot`）。
    pub fn load_slot_json(&mut self, json: &str) -> IronResult<&VmWaitState> {
        self.in_recollection = false;
        let snap = if let Ok(file) = serde_json::from_str::<SaveSlotFile>(json) {
            file.snapshot
        } else {
            serde_json::from_str::<SaveSnapshot>(json)?
        };
        self.load_snapshot(snap)
    }

    fn extract_preview_line(&mut self, lang: Language, script: &str, pc: usize) -> String {
        if let Ok(Some(inst)) = self.scripts.get_instruction(lang, script, pc) {
            match inst.op {
                OpCode::Narration { text } => return text,
                OpCode::DialogueNoVoice { speaker, text }
                | OpCode::DialogueVoice { speaker, text, .. } => {
                    if speaker.is_empty() {
                        return text;
                    }
                    return format!("{speaker}: {text}");
                }
                OpCode::Select { choices } => {
                    let joined: Vec<String> = choices.into_iter().map(|c| c.text).collect();
                    return format!("[选项] {}", joined.join(" / "));
                }
                _ => {}
            }
        }
        format!("{script}#{pc}")
    }

    /// 导出跨语种互通存档快照。
    pub fn save_snapshot(&self) -> SaveSnapshot {
        SaveSnapshot {
            schema_version: 1,
            script: self.current_script.clone(),
            pc: self.pc,
            call_stack: self.call_stack.clone(),
            temp_vars: self.temp_vars.clone(),
            scenario_vars: self.scenario_vars.clone(),
            stage: self.stage.clone(),
            audio: self.audio.clone(),
            backlog: self.backlog.iter().cloned().collect(),
        }
    }

    /// 加载存档快照并按当前语言精确重建停驻态、舞台脏标记与音频/视频恢复事件。
    pub fn load_snapshot(&mut self, snap: SaveSnapshot) -> IronResult<&VmWaitState> {
        self.current_script = snap.script;
        self.pc = snap.pc;
        self.call_stack = snap.call_stack;
        self.temp_vars = snap.temp_vars;
        self.scenario_vars = snap.scenario_vars;
        self.stage = snap.stage;
        self.audio = snap.audio;
        self.backlog = snap.backlog.into_iter().collect();
        self.pending_events.clear();
        self.compositor.mark_dirty();

        // 恢复 BGM、循环 H 音效与循环视频状态
        if let Some(track) = &self.audio.bgm_track {
            self.pending_events.push(VmEvent::PlayBgm {
                track_id: track.clone(),
                fade_ms: 300,
            });
        } else {
            self.pending_events.push(VmEvent::StopBgm);
        }
        if let Some(h1) = &self.audio.hse1 {
            self.pending_events.push(VmEvent::PlayHSe {
                channel: 1,
                name: h1.clone(),
                param: 0,
            });
        } else {
            self.pending_events.push(VmEvent::StopHSe { channel: 1 });
        }
        if let Some(h2) = &self.audio.hse2 {
            self.pending_events.push(VmEvent::PlayHSe {
                channel: 2,
                name: h2.clone(),
                param: 0,
            });
        } else {
            self.pending_events.push(VmEvent::StopHSe { channel: 2 });
        }
        if let (Some(vid), Some(raw)) = (
            self.stage.active_video_id.clone(),
            self.stage.active_video_raw.clone(),
        ) {
            self.pending_events.push(VmEvent::PlayVideo {
                video_id: vid,
                raw_path: raw,
                loop_play: true,
            });
        } else {
            self.pending_events.push(VmEvent::StopVideo);
        }

        // 重建当前停驻态（如对白或选项），不重执行指令副作用
        if let Some(d) = self.build_dialogue_at(&self.current_script.clone(), self.pc)? {
            self.wait_state = VmWaitState::Dialogue(d);
            return Ok(&self.wait_state);
        }
        let lang = self.global_data.language;
        if let Some(inst) = self
            .scripts
            .get_instruction(lang, &self.current_script, self.pc)?
        {
            if let OpCode::Select { choices } = inst.op {
                self.wait_state = VmWaitState::Select(choices);
                return Ok(&self.wait_state);
            }
        }
        self.wait_state = VmWaitState::Running;
        self.run_until_wait()
    }

    /// 合成当前舞台 RGBA8 缓冲（仅当脏标记置位时重绘；返回是否发生更新）。
    pub fn compose_stage_if_dirty(&mut self) -> IronResult<bool> {
        let mut specs: Vec<CompositeLayerSpec> = self
            .stage
            .chara_layers
            .iter()
            .map(|(name, ox, oy)| CompositeLayerSpec {
                name: name.clone(),
                offset_x: *ox,
                offset_y: *oy,
            })
            .collect();
        if let Some(ext) = &self.stage.ext_layer {
            specs.push(CompositeLayerSpec {
                name: ext.clone(),
                offset_x: 0,
                offset_y: 0,
            });
        }
        if self.global_data.ecstasy_navi_enabled {
            if let Some(navi) = &self.stage.ecstasy_navi {
                specs.push(CompositeLayerSpec {
                    name: navi.clone(),
                    offset_x: 0,
                    offset_y: 0,
                });
            }
        }
        let transparent_bg = self.stage.active_video_id.is_some();
        let pubic_hide = self.is_pubic_hair_hidden();
        self.compositor.compose_if_dirty(
            &self.img_vpak,
            &self.tables,
            self.stage.bg.as_deref(),
            &specs,
            pubic_hide,
            transparent_bg,
        )
    }

    pub fn stage_rgba(&self) -> &[u8] {
        self.compositor.frame_rgba()
    }

    pub fn stage_frame_rev(&self) -> u64 {
        self.compositor.frame_rev()
    }

    pub fn cpu_cache_bytes(&self) -> usize {
        self.compositor.cache().current_bytes()
    }

    pub fn clear_cpu_cache(&mut self) {
        self.compositor.cache_mut().clear();
    }

    // === 音频按需 pread 读取与音乐室曲目列表 ===

    pub fn list_bgm_tracks(&self) -> &[BgmTrackInfo] {
        &self.bgm_tracks
    }

    /// 读取 BGM Ogg 字节与采样级循环点（兼容 `"01"` / `"BGM01"` / `"bgm/01"` / `"09_bonus"`）。
    pub fn read_bgm_ogg(&self, track_id: &str) -> IronResult<(Vec<u8>, u64, u32)> {
        let trimmed = track_id.trim();
        let lower = trimmed.to_ascii_lowercase();
        let stem = lower
            .strip_prefix("bgm/")
            .unwrap_or(&lower)
            .strip_prefix("bgm")
            .unwrap_or(lower.strip_prefix("bgm/").unwrap_or(&lower))
            .trim_start_matches('_');
        let candidates = [
            lower.clone(),
            format!("bgm/{lower}"),
            format!("bgm/{stem}"),
            if stem.len() == 1 {
                format!("bgm/0{stem}")
            } else {
                format!("bgm/{stem}")
            },
        ];
        for key in &candidates {
            if let Some(entry) = self.audio_vpak.get_entry(key) {
                let bytes = self.audio_vpak.read_entry_bytes(entry)?;
                let meta = self.bgm_tracks.iter().find(|t| t.key == entry.key);
                let sr = meta.map(|m| m.sample_rate).unwrap_or(44_100);
                let loop_sample = meta
                    .map(|m| m.loop_start_sample)
                    .unwrap_or(entry.extra);
                return Ok((bytes, loop_sample, sr));
            }
        }
        Err(IronError::NotFound(format!("未找到 BGM: {track_id}")))
    }

    /// 读取普通音效 SE Ogg 字节。
    pub fn read_se_ogg(&self, name: &str) -> IronResult<Vec<u8>> {
        let lower = name.trim().to_ascii_lowercase();
        let bare = lower.strip_prefix("se/").unwrap_or(&lower);
        for key in [
            lower.clone(),
            format!("se/{bare}"),
            format!("sse/{bare}"),
        ] {
            if let Some(entry) = self.audio_vpak.get_entry(&key) {
                return self.audio_vpak.read_entry_bytes(entry);
            }
        }
        Err(IronError::NotFound(format!("未找到 SE: {name}")))
    }

    /// 读取循环 H 音效 SSE Ogg 字节。
    pub fn read_hse_ogg(&self, name: &str) -> IronResult<Vec<u8>> {
        let lower = name.trim().to_ascii_lowercase();
        let bare = lower.strip_prefix("sse/").unwrap_or(&lower);
        for key in [
            lower.clone(),
            format!("sse/{bare}"),
            format!("se/{bare}"),
        ] {
            if let Some(entry) = self.audio_vpak.get_entry(&key) {
                return self.audio_vpak.read_entry_bytes(entry);
            }
        }
        Err(IronError::NotFound(format!("未找到 HSE: {name}")))
    }

    /// 读取角色语音 Ogg 字节。
    pub fn read_voice_ogg(&self, voice_id: &str) -> IronResult<Vec<u8>> {
        let lower = voice_id.trim().to_ascii_lowercase();
        let bare = lower.strip_prefix("vic/").unwrap_or(&lower);
        for key in [lower.clone(), format!("vic/{bare}")] {
            if let Some(entry) = self.audio_vpak.get_entry(&key) {
                return self.audio_vpak.read_entry_bytes(entry);
            }
        }
        Err(IronError::NotFound(format!("未找到语音: {voice_id}")))
    }

    // === 鉴赏分页与离屏预览/缩略图合成 ===

    pub fn list_hcg_page(&self, page: usize, page_size: usize) -> (usize, Vec<GalleryItemInfo>) {
        let total = self.tables.hcg_list.len();
        let size = page_size.max(1);
        let start = page.saturating_mul(size).min(total);
        let end = (start + size).min(total);
        let items = (start..end)
            .map(|idx| {
                let id = self.tables.hcg_list[idx].clone();
                let unlocked = self.is_hcg_unlocked(&id);
                GalleryItemInfo {
                    index: idx,
                    id,
                    unlocked,
                }
            })
            .collect();
        (total, items)
    }

    /// 按事件 CG 场景分组分页查询（支持 `all` 或指定角色如 `C01`..`C05`/`ETC` 筛选）。
    pub fn list_hcg_groups_page(
        &self,
        chara_filter: &str,
        page: usize,
        page_size: usize,
    ) -> HcgGroupPage {
        let filter_norm = chara_filter.trim().to_ascii_uppercase();
        let use_filter = !filter_norm.is_empty() && filter_norm != "ALL";

        // 统计各角色总组数与已解锁组数（保持首次出现顺序）
        let mut chara_order: Vec<String> = Vec::new();
        let mut chara_map: HashMap<String, (usize, usize)> = HashMap::new();
        let mut filtered_indices: Vec<usize> = Vec::new();
        let mut total_cgs = 0usize;
        let mut unlocked_cgs = 0usize;

        for (gidx, group) in self.tables.hcg_groups.iter().enumerate() {
            let group_unlocked = group.items.iter().any(|id| self.is_hcg_unlocked(id));
            if let Some(entry) = chara_map.get_mut(&group.chara) {
                entry.0 += 1;
                if group_unlocked {
                    entry.1 += 1;
                }
            } else {
                chara_order.push(group.chara.clone());
                chara_map.insert(group.chara.clone(), (1, usize::from(group_unlocked)));
            }

            if !use_filter || group.chara == filter_norm {
                filtered_indices.push(gidx);
                total_cgs += group.items.len();
                unlocked_cgs += group
                    .items
                    .iter()
                    .filter(|id| self.is_hcg_unlocked(id))
                    .count();
            }
        }

        let chara_counts: Vec<CharaGroupCount> = chara_order
            .into_iter()
            .map(|ch| {
                let (group_count, unlocked_groups) = chara_map.get(&ch).copied().unwrap_or((0, 0));
                CharaGroupCount {
                    chara: ch,
                    group_count,
                    unlocked_groups,
                }
            })
            .collect();

        let total_groups = filtered_indices.len();
        let size = page_size.max(1);
        let start = page.saturating_mul(size).min(total_groups);
        let end = (start + size).min(total_groups);

        let groups = filtered_indices[start..end]
            .iter()
            .map(|&gidx| {
                let g = &self.tables.hcg_groups[gidx];
                let mut first_unlocked: Option<String> = None;
                let mut unlocked_count = 0usize;
                let items: Vec<GalleryItemInfo> = g
                    .items
                    .iter()
                    .enumerate()
                    .map(|(idx, id)| {
                        let unlocked = self.is_hcg_unlocked(id);
                        if unlocked {
                            unlocked_count += 1;
                            if first_unlocked.is_none() {
                                first_unlocked = Some(id.clone());
                            }
                        }
                        GalleryItemInfo {
                            index: idx,
                            id: id.clone(),
                            unlocked,
                        }
                    })
                    .collect();
                let cover_id = first_unlocked
                    .or_else(|| g.items.first().cloned())
                    .unwrap_or_default();
                HcgGroupInfo {
                    index: g.index,
                    id: g.id.clone(),
                    chara: g.chara.clone(),
                    cover_id,
                    unlocked: unlocked_count > 0,
                    unlocked_count,
                    total_count: g.items.len(),
                    items,
                }
            })
            .collect();

        HcgGroupPage {
            total_groups,
            total_cgs,
            unlocked_cgs,
            all_groups_count: self.tables.hcg_groups.len(),
            chara_counts,
            groups,
        }
    }

    pub fn list_hsc_page(&self, page: usize, page_size: usize) -> (usize, Vec<GalleryItemInfo>) {
        let total = self.tables.hsc_list.len();
        let size = page_size.max(1);
        let start = page.saturating_mul(size).min(total);
        let end = (start + size).min(total);
        let items = (start..end)
            .map(|idx| {
                let id = self.tables.hsc_list[idx].clone();
                let unlocked = self.is_hsc_unlocked(&id);
                GalleryItemInfo {
                    index: idx,
                    id,
                    unlocked,
                }
            })
            .collect();
        (total, items)
    }

    /// 按需解码单张 UI 原版图像 `(width, height, rgba)`。
    pub fn decode_ui_image_rgba(&mut self, name: &str) -> IronResult<Option<(u32, u32, Vec<u8>)>> {
        self.compositor.decode_single_rgba(&self.img_vpak, name)
    }

    /// 离屏合成 1280×720 鉴赏/立绘预览图（自动遵守当前陰毛开关，不污染主舞台）。
    pub fn render_preview_rgba(
        &mut self,
        bg_name: Option<&str>,
        chara_name: Option<&str>,
    ) -> IronResult<Vec<u8>> {
        let pubic_hide = self.is_pubic_hair_hidden();
        self.compositor.compose_preview_rgba(
            &self.img_vpak,
            &self.tables,
            bg_name,
            chara_name,
            pubic_hide,
        )
    }

    /// 离屏合成 HCG 并直接下采样至小缩略图 RGBA8（供 CG 鉴赏网格极低显存渲染）。
    pub fn render_hcg_thumbnail_rgba(
        &mut self,
        hcg_name: &str,
        thumb_w: u32,
        thumb_h: u32,
    ) -> IronResult<Vec<u8>> {
        let full = self.render_preview_rgba(Some(hcg_name), None)?;
        Ok(downsample_rgba(
            &full,
            STAGE_WIDTH,
            STAGE_HEIGHT,
            thumb_w,
            thumb_h,
        ))
    }

    // === 内部执行循环 ===

    fn run_until_wait(&mut self) -> IronResult<&VmWaitState> {
        let mut steps = 0usize;
        while steps < MAX_STEP_OPS {
            steps += 1;
            let lang = self.global_data.language;
            let inst_opt = self
                .scripts
                .get_instruction(lang, &self.current_script, self.pc)?;
            let Some(inst) = inst_opt else {
                // 脚本尾部自动尝试弹栈，若栈空则结束
                if let Some(frame) = self.call_stack.pop() {
                    self.current_script = frame.script;
                    self.pc = frame.return_pc;
                    continue;
                }
                self.wait_state = VmWaitState::Ended;
                return Ok(&self.wait_state);
            };

            match inst.op {
                OpCode::Narration { text } => {
                    let was_read = self.is_line_read(&self.current_script, self.pc);
                    let mut payload = self.make_dialogue_payload(String::new(), text, None);
                    payload.is_read = was_read;
                    let sc = self.current_script.clone();
                    let cur_pc = self.pc;
                    self.mark_line_read(&sc, cur_pc);
                    self.push_backlog(None);
                    self.wait_state = VmWaitState::Dialogue(payload);
                    return Ok(&self.wait_state);
                }
                OpCode::DialogueNoVoice { speaker, text } => {
                    let was_read = self.is_line_read(&self.current_script, self.pc);
                    let mut payload = self.make_dialogue_payload(speaker, text, None);
                    payload.is_read = was_read;
                    let sc = self.current_script.clone();
                    let cur_pc = self.pc;
                    self.mark_line_read(&sc, cur_pc);
                    self.push_backlog(None);
                    self.wait_state = VmWaitState::Dialogue(payload);
                    return Ok(&self.wait_state);
                }
                OpCode::DialogueVoice {
                    speaker,
                    text,
                    voice_id,
                } => {
                    let vid = if voice_id.is_empty() {
                        None
                    } else {
                        self.pending_events.push(VmEvent::PlayVoice {
                            voice_id: voice_id.clone(),
                        });
                        Some(voice_id)
                    };
                    let was_read = self.is_line_read(&self.current_script, self.pc);
                    let mut payload = self.make_dialogue_payload(speaker, text, vid.clone());
                    payload.is_read = was_read;
                    let sc = self.current_script.clone();
                    let cur_pc = self.pc;
                    self.mark_line_read(&sc, cur_pc);
                    self.push_backlog(vid);
                    self.wait_state = VmWaitState::Dialogue(payload);
                    return Ok(&self.wait_state);
                }
                OpCode::TextWindow { flag } => {
                    self.stage.text_window_visible = flag != 0;
                    self.pc += 1;
                }
                OpCode::Label { .. }
                | OpCode::ScriptUid { .. }
                | OpCode::TestText
                | OpCode::StandSpecial
                | OpCode::MiniScenarioFlag { .. }
                | OpCode::StaffRollLock { .. }
                | OpCode::TitleAnim { .. }
                | OpCode::ReorderLayers { .. }
                | OpCode::ResetDisplayMode { .. }
                | OpCode::FilterAnim { .. }
                | OpCode::ClearFilter { .. }
                | OpCode::ShortcutBtnPos1 { .. }
                | OpCode::ShortcutBtnPos2 { .. }
                | OpCode::ShortcutBtnPos3 { .. }
                | OpCode::GalleryInit { .. }
                | OpCode::GallerySlot { .. } => {
                    self.pc += 1;
                }
                OpCode::Goto { scope, target } => {
                    if scope == 2 {
                        self.jump_to_script(&target, None)?;
                    } else {
                        self.jump_local_label(&target)?;
                    }
                }
                OpCode::Call { script, label } => {
                    self.call_stack.push(CallFrame {
                        script: self.current_script.clone(),
                        return_pc: self.pc + 1,
                    });
                    self.jump_to_script(&script, label.as_deref())?;
                }
                OpCode::Return => {
                    if let Some(frame) = self.call_stack.pop() {
                        self.current_script = frame.script;
                        self.pc = frame.return_pc;
                    } else {
                        self.wait_state = VmWaitState::Ended;
                        return Ok(&self.wait_state);
                    }
                }
                OpCode::IfGoto {
                    cmp,
                    scope,
                    var_id,
                    value,
                    label,
                } => {
                    let cur = self.get_var(scope, var_id);
                    let matched = match cmp {
                        CmpOp::Eq => cur == value,
                        CmpOp::Ge => cur >= value,
                        CmpOp::Le => cur <= value,
                        CmpOp::Raw(_) => false,
                    };
                    if matched {
                        self.jump_local_label(&label)?;
                    } else {
                        self.pc += 1;
                    }
                }
                OpCode::Select { choices } => {
                    self.wait_state = VmWaitState::Select(choices);
                    return Ok(&self.wait_state);
                }
                OpCode::HotMenuClear => {
                    self.building_rects.clear();
                    self.building_right_cancel = None;
                    self.pc += 1;
                }
                OpCode::HotRect(rect) => {
                    self.building_rects.push(rect);
                    self.pc += 1;
                }
                OpCode::AtlasButton {
                    label,
                    is_right_cancel,
                    ..
                } => {
                    if is_right_cancel && !label.is_empty() {
                        self.building_right_cancel = Some(label);
                    }
                    self.pc += 1;
                }
                OpCode::HotMenu2Img {
                    base_img,
                    hover_img,
                    ..
                } => {
                    self.wait_state = VmWaitState::HotMenu(HotMenuPayload {
                        base_img,
                        hover_or_atlas_img: hover_img,
                        rects: std::mem::take(&mut self.building_rects),
                        right_cancel_label: self.building_right_cancel.take(),
                    });
                    return Ok(&self.wait_state);
                }
                OpCode::HotMenu3Img {
                    base_img,
                    atlas_img,
                    ..
                } => {
                    self.wait_state = VmWaitState::HotMenu(HotMenuPayload {
                        base_img,
                        hover_or_atlas_img: atlas_img,
                        rects: std::mem::take(&mut self.building_rects),
                        right_cancel_label: self.building_right_cancel.take(),
                    });
                    return Ok(&self.wait_state);
                }
                OpCode::SetBg { target, .. } => {
                    let lower = target.to_ascii_lowercase();
                    self.global_data.unlocked_hcg.insert(lower);
                    self.stage.bg = if target.is_empty() { None } else { Some(target) };
                    self.compositor.mark_dirty();
                    self.pc += 1;
                }
                OpCode::SetCharaLayers { slot_cnt, layers, .. } => {
                    if slot_cnt == 0 || layers.is_empty() {
                        self.stage.chara_layers.clear();
                    } else {
                        let offsets: &[i32] = match layers.len() {
                            1 => &[0],
                            2 => &[-300, 300],
                            _ => &[-300, 0, 300],
                        };
                        self.stage.chara_layers = layers
                            .into_iter()
                            .enumerate()
                            .map(|(i, name)| (name, offsets.get(i).copied().unwrap_or(0), 0))
                            .collect();
                    }
                    self.compositor.mark_dirty();
                    self.pc += 1;
                }
                OpCode::SetCharaPos {
                    target, x2, y2, ..
                } => {
                    if !target.is_empty() {
                        self.stage.chara_layers.push((target, x2 as i32, y2 as i32));
                        self.compositor.mark_dirty();
                    }
                    self.pc += 1;
                }
                OpCode::SetExtLayer { target, .. } => {
                    self.stage.ext_layer = if target.is_empty() || target == "-" {
                        None
                    } else {
                        Some(target)
                    };
                    self.compositor.mark_dirty();
                    self.pc += 1;
                }
                OpCode::EcstasyNavi { level, target } => {
                    self.stage.ecstasy_navi = if level == 0 || target.is_empty() || target == "-" {
                        None
                    } else {
                        Some(target)
                    };
                    self.compositor.mark_dirty();
                    self.pc += 1;
                }
                OpCode::ClearAllEffects | OpCode::ClearStage => {
                    self.stage.chara_layers.clear();
                    self.stage.ext_layer = None;
                    self.stage.ecstasy_navi = None;
                    self.compositor.mark_dirty();
                    self.pc += 1;
                }
                OpCode::PlayVideo { loop_play, path } => {
                    let mapped_id = self.resolve_video_id(&path);
                    self.stage.active_video_id = Some(mapped_id.clone());
                    self.stage.active_video_raw = Some(path.clone());
                    self.compositor.mark_dirty();
                    self.pending_events.push(VmEvent::PlayVideo {
                        video_id: mapped_id,
                        raw_path: path,
                        loop_play,
                    });
                    self.pc += 1;
                }
                OpCode::StopVideo => {
                    self.stage.active_video_id = None;
                    self.stage.active_video_raw = None;
                    self.compositor.mark_dirty();
                    self.pending_events.push(VmEvent::StopVideo);
                    self.pc += 1;
                }
                OpCode::ScreenFlash { r, g, b, t1, t2, t3 }
                | OpCode::ScreenBlink { r, g, b, t1, t2, t3 } => {
                    self.pending_events
                        .push(VmEvent::ScreenFlash { r, g, b, t1, t2, t3 });
                    self.pc += 1;
                }
                OpCode::ScreenShake { param } => {
                    self.pending_events.push(VmEvent::ScreenShake { param });
                    self.pc += 1;
                }
                OpCode::PlayBgm { fade_ms, track_id } => {
                    self.audio.bgm_track = Some(track_id.clone());
                    self.pending_events
                        .push(VmEvent::PlayBgm { track_id, fade_ms });
                    self.pc += 1;
                }
                OpCode::StopBgm => {
                    self.audio.bgm_track = None;
                    self.pending_events.push(VmEvent::StopBgm);
                    self.pc += 1;
                }
                OpCode::FadeBgm { fade_ms } => {
                    self.audio.bgm_track = None;
                    self.pending_events.push(VmEvent::FadeBgm { fade_ms });
                    self.pc += 1;
                }
                OpCode::PlaySe { param, name } => {
                    self.pending_events.push(VmEvent::PlaySe { name, param });
                    self.pc += 1;
                }
                OpCode::StopSe => {
                    self.pending_events.push(VmEvent::StopSe);
                    self.pc += 1;
                }
                OpCode::PlayHSe1 { param, name } => {
                    self.audio.hse1 = Some(name.clone());
                    self.pending_events.push(VmEvent::PlayHSe {
                        channel: 1,
                        name,
                        param,
                    });
                    self.pc += 1;
                }
                OpCode::StopHSe1 => {
                    self.audio.hse1 = None;
                    self.pending_events.push(VmEvent::StopHSe { channel: 1 });
                    self.pc += 1;
                }
                OpCode::PlayHSe2 { param, name } => {
                    self.audio.hse2 = Some(name.clone());
                    self.pending_events.push(VmEvent::PlayHSe {
                        channel: 2,
                        name,
                        param,
                    });
                    self.pc += 1;
                }
                OpCode::StopHSe2 => {
                    self.audio.hse2 = None;
                    self.pending_events.push(VmEvent::StopHSe { channel: 2 });
                    self.pc += 1;
                }
                OpCode::PlayVoiceOnly { voice_id } => {
                    self.pending_events.push(VmEvent::PlayVoice { voice_id });
                    self.pc += 1;
                }
                OpCode::StopAllAudio => {
                    self.audio.bgm_track = None;
                    self.audio.hse1 = None;
                    self.audio.hse2 = None;
                    self.pending_events.push(VmEvent::StopAllAudio);
                    self.pc += 1;
                }
                OpCode::VarOp {
                    op,
                    scope,
                    var_id,
                    value,
                } => {
                    let cur = self.get_var(scope, var_id);
                    let next = match op {
                        VarWriteOp::Set => value,
                        VarWriteOp::Add => cur.saturating_add(value),
                        VarWriteOp::Raw(_) => cur,
                    };
                    self.set_var(scope, var_id, next);
                    self.pc += 1;
                }
                OpCode::FullOpen { unlock } => {
                    self.global_data.full_open = unlock;
                    self.pc += 1;
                }
                OpCode::Rand { max_val } => {
                    let r = self.next_rand(max_val);
                    self.set_var(SCOPE_SCENARIO, 0, r);
                    self.pc += 1;
                }
                OpCode::Wait { ms } => {
                    self.wait_state = VmWaitState::WaitMs(ms);
                    return Ok(&self.wait_state);
                }
                OpCode::EnableSave { enabled } => {
                    self.stage.save_enabled = enabled;
                    self.pc += 1;
                }
                OpCode::EnableSkip { enabled } => {
                    self.stage.skip_enabled = enabled;
                    self.pc += 1;
                }
                OpCode::TitleFlag { in_title } => {
                    self.stage.in_title = in_title;
                    self.pc += 1;
                }
                OpCode::ShortcutBtnVis1 { visible } => {
                    self.stage.shortcut_visible[0] = visible;
                    self.pc += 1;
                }
                OpCode::ShortcutBtnVis2 { visible } => {
                    self.stage.shortcut_visible[1] = visible;
                    self.pc += 1;
                }
                OpCode::ShortcutBtnVis3 { visible } => {
                    self.stage.shortcut_visible[2] = visible;
                    self.pc += 1;
                }
                OpCode::OpenConfig => {
                    self.wait_state = VmWaitState::SystemOverlay(SystemOverlayKind::Config);
                    return Ok(&self.wait_state);
                }
                OpCode::OpenLoad => {
                    self.wait_state = VmWaitState::SystemOverlay(SystemOverlayKind::Load);
                    return Ok(&self.wait_state);
                }
                OpCode::OpenReadme => {
                    self.wait_state = VmWaitState::SystemOverlay(SystemOverlayKind::Readme);
                    return Ok(&self.wait_state);
                }
                OpCode::ExitGame => {
                    self.wait_state = VmWaitState::SystemOverlay(SystemOverlayKind::ExitGame);
                    return Ok(&self.wait_state);
                }
            }
        }

        Err(IronError::ScriptParse {
            script: self.current_script.clone(),
            pc: self.pc,
            msg: "单次推进超过最大指令步数（疑似脚本死循环）".into(),
        })
    }

    fn jump_local_label(&mut self, label: &str) -> IronResult<()> {
        let lang = self.global_data.language;
        let sc = self.scripts.get_script(lang, &self.current_script)?;
        let target_pc = sc.labels.get(label).copied().ok_or_else(|| {
            IronError::NotFound(format!("脚本 {} 缺少标签 {label}", self.current_script))
        })?;
        self.pc = target_pc;
        Ok(())
    }

    fn build_dialogue_at(&mut self, script: &str, pc: usize) -> IronResult<Option<DialoguePayload>> {
        let lang = self.global_data.language;
        let Some(inst) = self.scripts.get_instruction(lang, script, pc)? else {
            return Ok(None);
        };
        let payload = match inst.op {
            OpCode::Narration { text } => {
                self.make_dialogue_payload_at(script, pc, String::new(), text, None)
            }
            OpCode::DialogueNoVoice { speaker, text } => {
                self.make_dialogue_payload_at(script, pc, speaker, text, None)
            }
            OpCode::DialogueVoice {
                speaker,
                text,
                voice_id,
            } => self.make_dialogue_payload_at(
                script,
                pc,
                speaker,
                text,
                if voice_id.is_empty() {
                    None
                } else {
                    Some(voice_id)
                },
            ),
            _ => return Ok(None),
        };
        Ok(Some(payload))
    }

    fn make_dialogue_payload(
        &self,
        speaker: String,
        text: String,
        voice_id: Option<String>,
    ) -> DialoguePayload {
        self.make_dialogue_payload_at(&self.current_script, self.pc, speaker, text, voice_id)
    }

    fn make_dialogue_payload_at(
        &self,
        script: &str,
        pc: usize,
        speaker: String,
        text: String,
        voice_id: Option<String>,
    ) -> DialoguePayload {
        let bbcode_text = format_dialogue_bbcode(
            &text,
            &self.tables.vulgar_words,
            &self.tables.vulgar_word_color,
            self.global_data.vulgar_highlight,
        );
        DialoguePayload {
            script: script.to_string(),
            pc,
            speaker,
            text,
            bbcode_text,
            voice_id,
            is_read: self.is_line_read(script, pc),
        }
    }

    fn push_backlog(&mut self, voice_id: Option<String>) {
        if self.backlog.len() >= MAX_BACKLOG {
            self.backlog.pop_front();
        }
        self.backlog.push_back(BacklogRef {
            script: self.current_script.clone(),
            pc: self.pc,
            voice_id,
        });
    }

    fn resolve_video_id(&self, raw_path: &str) -> String {
        let normalized = raw_path.replace('\\', "/");
        if let Some(id) = self.movie_lookup.get(&normalized) {
            return id.clone();
        }
        if let Some(fname) = normalized.rsplit('/').next() {
            if let Some(id) = self.movie_lookup.get(fname) {
                return id.clone();
            }
            let stem = fname.trim_end_matches(".mpg").trim_end_matches(".MPG");
            if let Some(id) = self.movie_lookup.get(stem) {
                return id.clone();
            }
        }
        normalized
    }

    fn next_rand(&mut self, max_val: u16) -> u16 {
        if max_val == 0 {
            return 0;
        }
        // xorshift64*
        let mut x = self.rng_state;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.rng_state = x;
        let v = x.wrapping_mul(0x2545_F491_4F6C_DD1D);
        (v % (max_val as u64)) as u16
    }
}

/// 按 `_vulgarword` 词表生成 Godot RichTextLabel BBCode 标红文本（转义原始方括号防注入）。
pub fn format_dialogue_bbcode(
    text: &str,
    vulgar_words: &[String],
    color_hex: &str,
    highlight: bool,
) -> String {
    let mut escaped = text.replace('[', "[lb]");
    if !highlight || vulgar_words.is_empty() {
        return escaped;
    }
    let open = format!("[color=#{color_hex}]");
    let close = "[/color]";
    for word in vulgar_words {
        if !word.is_empty() && escaped.contains(word.as_str()) {
            let wrapped = format!("{open}{word}{close}");
            escaped = escaped.replace(word.as_str(), &wrapped);
        }
    }
    escaped
}
