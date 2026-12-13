//! 242 脚本与全量 67 条 4B Opcode 强类型解码器 + 中/日双语无副作用热切索引。

use crate::vpak::VpakReader;
use crate::{IronError, IronResult};
use encoding_rs::{GBK, SHIFT_JIS};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

/// 支持的游戏语言（默认中文汉化，支持运行期无副作用热切日文）。
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Language {
    #[default]
    Cn,
    Jp,
}

/// 比较运算符（`01004000` IF_GOTO）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CmpOp {
    Eq,  // 0
    Ge,  // 4
    Le,  // 5
    Raw(u8),
}

/// 变量写操作（`05001000` VAR_OP）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VarWriteOp {
    Set, // 0
    Add, // 1
    Raw(u8),
}

/// 单个剧情分支选项。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChoiceItem {
    pub text: String,
    pub target_label: String,
}

/// 矩形热区定义（`01002300`）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HotRectItem {
    pub x: u16,
    pub y: u16,
    pub w: u16,
    pub h: u16,
    pub target_label: String,
}

/// 全量 67 条 4 字节 Opcode 强类型枚举（覆盖全部 242 脚本 / 316,817 条指令）。
#[derive(Debug, Clone)]
pub enum OpCode {
    // === 0000 文本类 ===
    Narration { text: String },                                                // 00000000
    TextWindow { flag: u32 },                                                  // 00000500
    TestText,                                                                  // 00001500
    DialogueNoVoice { speaker: String, text: String },                         // 00002000
    DialogueVoice { speaker: String, text: String, voice_id: String },         // 00003000

    // === 0100 流程 / 选项 / 热区菜单 ===
    Label { name: String },                                                    // 01000000
    Goto { scope: u8, target: String },                                        // 01001000 (1=label, 2=script)
    Call { script: String, label: Option<String> },                            // 01002000
    HotRect(HotRectItem),                                                      // 01002300
    Return,                                                                    // 01003000
    IfGoto { cmp: CmpOp, scope: u8, var_id: u16, value: u16, label: String },  // 01004000
    Select { choices: Vec<ChoiceItem> },                                       // 01004100
    AtlasButton { raw: Vec<u8>, label: String, is_right_cancel: bool },        // 01004300
    HotMenuClear,                                                              // 01008200
    MiniScenarioFlag { val: u16 },                                             // 01009000
    HotMenu2Img { count: u16, base_img: String, hover_img: String },           // 01009200
    HotMenu3Img { count: u16, base_img: String, atlas_img: String },           // 0100b200

    // === 0200 图像 / 图层 / 特效 / 视频 ===
    SetBg { trans: u16, target: String },                                      // 02000000
    ScreenFlash { r: u8, g: u8, b: u8, t1: u16, t2: u16, t3: u16 },            // 02000910
    ScreenBlink { r: u8, g: u8, b: u8, t1: u16, t2: u16, t3: u16 },            // 02001910
    SetExtLayer { trans: u16, flag: u8, slot: u8, target: String },            // 02004600
    ReorderLayers { order: Vec<u8> },                                          // 02004830
    ResetDisplayMode { flag: u8 },                                             // 02005f10
    PlayVideo { loop_play: bool, path: String },                               // 02006310
    SetCharaPos {
        trans: u16,
        slot: u8,
        x1: i16,
        y1: i16,
        x2: i16,
        y2: i16,
        dur: u16,
        target: String,
    },                                                                         // 02006600
    ClearFilter { layer_id: u16 },                                             // 02006f10
    StopVideo,                                                                 // 02007310
    ClearAllEffects,                                                           // 02007f10
    TitleAnim { raw: Vec<u8> },                                                // 02008000
    SetCharaLayers { trans: u16, slot_cnt: u8, layers: Vec<String> },          // 02008c00
    ScreenShake { param: u16 },                                                // 0200a910
    FilterAnim { layer: u8, target: String, raw: Vec<u8> },                    // 0200e600
    EcstasyNavi { level: u8, target: String },                                 // 0200ef10

    // === 0300 音频 ===
    PlayBgm { fade_ms: u16, track_id: String },                                // 03000000
    PlayHSe2 { param: u16, name: String },                                     // 03000310
    StopBgm,                                                                   // 03001000
    FadeBgm { fade_ms: u16 },                                                  // 03002000
    StopHSe2,                                                                  // 03002910
    PlayVoiceOnly { voice_id: String },                                        // 03004600
    StopAllAudio,                                                              // 03004830
    PlaySe { param: u16, name: String },                                       // 03008c00
    StopSe,                                                                    // 0300ac00
    PlayHSe1 { param: u16, name: String },                                     // 0300c210
    StopHSe1,                                                                  // 0300e210

    // === 0400 系统 UI / 鉴赏 ===
    ExitGame,                                                                  // 04000000
    OpenLoad,                                                                  // 04005100
    OpenConfig,                                                                // 04006100
    GallerySlot { slot_type: u16, x0: u16, y0: u16, x1: u16, y1: u16, payload: String }, // 04006400
    EnableSave { enabled: bool },                                              // 04008200
    EnableSkip { enabled: bool },                                              // 04009200
    OpenReadme,                                                                // 0400a100
    StaffRollLock { flag: u8, scope: u8, id: u16 },                            // 0400a200
    TitleFlag { in_title: bool },                                              // 0400b200
    GalleryInit { mode: u16, slot_cnt: u16, payload: String },                 // 0400c300

    // === 0500 变量 / 控制 / 快捷按钮 / Full Open ===
    ClearStage,                                                                // 05000000
    VarOp { op: VarWriteOp, scope: u8, var_id: u16, value: u16 },              // 05001000
    FullOpen { unlock: bool },                                                 // 05003000
    ScriptUid { uid: u16 },                                                    // 05004100
    StandSpecial,                                                              // 05007300
    Wait { ms: u32 },                                                          // 05008200
    ShortcutBtnPos1 { params: [u16; 8] },                                      // 05008c00
    ShortcutBtnVis1 { visible: bool },                                         // 05009c00
    ShortcutBtnPos2 { params: [u16; 8] },                                      // 0500ac00
    ShortcutBtnVis2 { visible: bool },                                         // 0500bc00
    ShortcutBtnPos3 { params: [u16; 8] },                                      // 0500cc00
    ShortcutBtnVis3 { visible: bool },                                         // 0500dc00
    Rand { max_val: u16 },                                                     // 0500e100
}

/// 单条解码后的脚本指令。
#[derive(Debug, Clone)]
pub struct Instruction {
    pub raw_op: u32,
    pub op: OpCode,
}

/// 单个已解析脚本及其标签跳转索引。
#[derive(Debug, Clone)]
pub struct ParsedScript {
    pub name: String,
    pub uid: u16,
    pub instructions: Vec<Instruction>,
    pub labels: HashMap<String, usize>,
}

/// 6 张非脚本系统表名称集合。
pub const SYSTEM_TABLE_NAMES: &[&str] = &[
    "_system",
    "_var",
    "_filemacro",
    "_charafilemacro",
    "_charaview",
    "_vulgarword",
];

pub fn is_system_table(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    SYSTEM_TABLE_NAMES.iter().any(|&t| t == lower)
}

#[inline]
fn decode_str(bytes: &[u8], lang: Language) -> String {
    let trimmed = bytes.split(|&b| b == 0).next().unwrap_or(bytes);
    let enc = match lang {
        Language::Jp => SHIFT_JIS,
        Language::Cn => GBK,
    };
    let (cow, _, _) = enc.decode(trimmed);
    cow.into_owned()
}

#[inline]
fn decode_cp932(bytes: &[u8]) -> String {
    let trimmed = bytes.split(|&b| b == 0).next().unwrap_or(bytes);
    let (cow, _, _) = SHIFT_JIS.decode(trimmed);
    cow.into_owned()
}

#[inline]
fn read_u16_le(b: &[u8], off: usize) -> u16 {
    if off + 2 <= b.len() {
        u16::from_le_bytes([b[off], b[off + 1]])
    } else {
        0
    }
}

#[inline]
fn read_i16_le(b: &[u8], off: usize) -> i16 {
    read_u16_le(b, off) as i16
}

#[inline]
fn read_u16_be(b: &[u8], off: usize) -> u16 {
    if off + 2 <= b.len() {
        u16::from_be_bytes([b[off], b[off + 1]])
    } else {
        0
    }
}

#[inline]
fn read_u32_le(b: &[u8], off: usize) -> u32 {
    if off + 4 <= b.len() {
        u32::from_le_bytes([b[off], b[off + 1], b[off + 2], b[off + 3]])
    } else {
        0
    }
}

fn read_8_u16_le(b: &[u8], off: usize) -> [u16; 8] {
    let mut out = [0u16; 8];
    for (i, slot) in out.iter_mut().enumerate() {
        *slot = read_u16_le(b, off + i * 2);
    }
    out
}

/// 解析 `01004100` 选项列表（容错处理日/中文本中的空格与前缀标志字节）。
fn parse_select_choices(payload: &[u8], lang: Language) -> Vec<ChoiceItem> {
    if payload.len() < 7 {
        return Vec::new();
    }
    let count = payload[6] as usize;
    let body = decode_str(&payload[7..], lang);
    let mut choices = Vec::with_capacity(count);
    // 典型格式: " d文本1,label1 d文本2,label2" 或按空白分割后含 `,label`
    let mut cur_text = String::new();
    for token in body.split_ascii_whitespace() {
        if let Some((left, label)) = token.rsplit_once(',') {
            let mut full_text = if cur_text.is_empty() {
                left.to_string()
            } else {
                format!("{cur_text} {left}")
            };
            // 原版选项前缀常含单字符 'd' 样式标记（若紧跟非 ASCII 或大写/数字，剥离前导 'd'）
            if let Some(stripped) = full_text.strip_prefix('d') {
                if !stripped.is_empty() {
                    full_text = stripped.to_string();
                }
            }
            choices.push(ChoiceItem {
                text: full_text.trim().to_string(),
                target_label: label.trim().to_string(),
            });
            cur_text.clear();
        } else if cur_text.is_empty() {
            cur_text.push_str(token);
        } else {
            cur_text.push(' ');
            cur_text.push_str(token);
        }
    }
    choices
}

/// 解析单个原始 `.srp` 二进制脚本（自动应用 `rol4` 半字节交换解码）。
pub fn parse_script(name: &str, raw: &[u8], lang: Language) -> IronResult<ParsedScript> {
    if raw.len() < 4 {
        return Err(IronError::ScriptParse {
            script: name.to_string(),
            pc: 0,
            msg: "脚本字节长度小于 4".into(),
        });
    }
    let cmd_count = u32::from_le_bytes([raw[0], raw[1], raw[2], raw[3]]) as usize;
    let mut pos = 4usize;
    let mut instructions = Vec::with_capacity(cmd_count);
    let mut labels = HashMap::new();
    let mut uid = 0u16;

    for pc in 0..cmd_count {
        if pos + 2 > raw.len() {
            return Err(IronError::ScriptParse {
                script: name.to_string(),
                pc,
                msg: "提前到达文件尾（缺少指令长度）".into(),
            });
        }
        let len = u16::from_le_bytes([raw[pos], raw[pos + 1]]) as usize;
        pos += 2;
        if pos + len > raw.len() || len < 4 {
            return Err(IronError::ScriptParse {
                script: name.to_string(),
                pc,
                msg: format!("指令长度异常 len={len}"),
            });
        }
        let mut payload = vec![0u8; len];
        for (dst, &src) in payload.iter_mut().zip(&raw[pos..pos + len]) {
            *dst = src.rotate_left(4);
        }
        pos += len;

        // Opcode 为大端展示的 4 字节魔数（与调研表 hex 完全一致）
        let raw_op = u32::from_be_bytes([payload[0], payload[1], payload[2], payload[3]]);
        let op = decode_opcode(name, pc, raw_op, &payload, lang)?;

        match &op {
            OpCode::Label { name: lbl } => {
                labels.entry(lbl.clone()).or_insert(pc);
            }
            OpCode::ScriptUid { uid: u } => {
                uid = *u;
            }
            _ => {}
        }

        instructions.push(Instruction { raw_op, op });
    }

    Ok(ParsedScript {
        name: name.to_string(),
        uid,
        instructions,
        labels,
    })
}

fn decode_opcode(
    script: &str,
    pc: usize,
    raw_op: u32,
    p: &[u8],
    lang: Language,
) -> IronResult<OpCode> {
    let op = match raw_op {
        // 0000 文本
        0x00000000 => OpCode::Narration {
            text: decode_str(&p[4..], lang),
        },
        0x00000500 => OpCode::TextWindow {
            flag: read_u32_le(p, 4),
        },
        0x00001500 => OpCode::TestText,
        0x00002000 => {
            let s = decode_str(&p[4..], lang);
            let (speaker, text) = s
                .split_once(',')
                .map(|(a, b)| (a.to_string(), b.to_string()))
                .unwrap_or_else(|| (String::new(), s));
            OpCode::DialogueNoVoice { speaker, text }
        }
        0x00003000 => {
            let s = decode_str(&p[4..], lang);
            let (speaker, rest) = s
                .split_once(',')
                .map(|(a, b)| (a.to_string(), b))
                .unwrap_or_else(|| (String::new(), s.as_str()));
            let (text, voice_id) = rest
                .rsplit_once(',')
                .map(|(t, v)| (t.to_string(), v.trim().to_string()))
                .unwrap_or_else(|| (rest.to_string(), String::new()));
            OpCode::DialogueVoice {
                speaker,
                text,
                voice_id,
            }
        }

        // 0100 流程 / 选项 / 热区
        0x01000000 => OpCode::Label {
            name: decode_cp932(&p[4..]).trim().to_string(),
        },
        0x01001000 => OpCode::Goto {
            scope: p.get(5).copied().unwrap_or(1),
            target: if p.len() > 6 {
                decode_cp932(&p[6..]).trim().to_string()
            } else {
                String::new()
            },
        },
        0x01002000 => {
            let body = if p.len() > 6 {
                decode_cp932(&p[6..])
            } else {
                String::new()
            };
            let (sc, lbl) = match body.split_once(',') {
                Some((a, b)) => (a.trim().to_string(), Some(b.trim().to_string())),
                None => (body.trim().to_string(), None),
            };
            OpCode::Call {
                script: sc,
                label: lbl,
            }
        }
        0x01002300 => OpCode::HotRect(HotRectItem {
            x: read_u16_le(p, 4),
            y: read_u16_le(p, 6),
            w: read_u16_le(p, 8),
            h: read_u16_le(p, 10),
            target_label: if p.len() > 12 {
                decode_cp932(&p[12..]).trim().to_string()
            } else {
                String::new()
            },
        }),
        0x01003000 => OpCode::Return,
        0x01004000 => {
            let cmp_raw = p.get(4).copied().unwrap_or(0);
            let cmp = match cmp_raw {
                0 => CmpOp::Eq,
                4 => CmpOp::Ge,
                5 => CmpOp::Le,
                x => CmpOp::Raw(x),
            };
            let scope = p.get(5).copied().unwrap_or(0);
            let var_id = read_u16_be(p, 6);
            let value = read_u16_le(p, 9);
            let label = if p.len() > 12 {
                decode_cp932(&p[12..]).trim().to_string()
            } else {
                String::new()
            };
            OpCode::IfGoto {
                cmp,
                scope,
                var_id,
                value,
                label,
            }
        }
        0x01004100 => OpCode::Select {
            choices: parse_select_choices(p, lang),
        },
        0x01004300 => {
            let is_right_cancel = p.len() >= 6 && p[4] == 0x10 && p[5] == 0x30;
            // 末段逗号后通常为跳转标签
            let text_tail = decode_cp932(&p[6..]);
            let label = text_tail
                .rsplit(',')
                .next()
                .unwrap_or("")
                .trim()
                .to_string();
            OpCode::AtlasButton {
                raw: p[4..].to_vec(),
                label,
                is_right_cancel,
            }
        }
        0x01008200 => OpCode::HotMenuClear,
        0x01009000 => OpCode::MiniScenarioFlag {
            val: read_u16_le(p, 4),
        },
        0x01009200 => {
            let count = read_u16_le(p, 6);
            let body = if p.len() > 8 {
                decode_cp932(&p[8..])
            } else {
                String::new()
            };
            let (b, h) = body
                .split_once(',')
                .map(|(x, y)| (x.trim().to_string(), y.trim().to_string()))
                .unwrap_or_else(|| (body.trim().to_string(), String::new()));
            OpCode::HotMenu2Img {
                count,
                base_img: b,
                hover_img: h,
            }
        }
        0x0100b200 => {
            let count = read_u16_le(p, 6);
            let body = if p.len() > 8 {
                decode_cp932(&p[8..])
            } else {
                String::new()
            };
            let parts: Vec<&str> = body.split(',').collect();
            OpCode::HotMenu3Img {
                count,
                base_img: parts.first().copied().unwrap_or("").trim().to_string(),
                atlas_img: parts.get(2).copied().unwrap_or("").trim().to_string(),
            }
        }

        // 0200 图像 / 特效 / 视频
        0x02000000 => OpCode::SetBg {
            trans: read_u16_le(p, 4),
            target: if p.len() > 6 {
                decode_cp932(&p[6..]).trim().to_string()
            } else {
                String::new()
            },
        },
        0x02000910 => OpCode::ScreenFlash {
            r: p.get(4).copied().unwrap_or(0),
            g: p.get(5).copied().unwrap_or(0),
            b: p.get(6).copied().unwrap_or(0),
            t1: read_u16_le(p, 8),
            t2: read_u16_le(p, 10),
            t3: read_u16_le(p, 12),
        },
        0x02001910 => OpCode::ScreenBlink {
            r: p.get(4).copied().unwrap_or(0),
            g: p.get(5).copied().unwrap_or(0),
            b: p.get(6).copied().unwrap_or(0),
            t1: read_u16_le(p, 8),
            t2: read_u16_le(p, 10),
            t3: read_u16_le(p, 12),
        },
        0x02004600 => OpCode::SetExtLayer {
            trans: read_u16_le(p, 4),
            flag: p.get(6).copied().unwrap_or(0),
            slot: p.get(7).copied().unwrap_or(0),
            target: if p.len() > 8 {
                decode_cp932(&p[8..]).trim().trim_start_matches(',').to_string()
            } else {
                String::new()
            },
        },
        0x02004830 => OpCode::ReorderLayers {
            order: p[4..].to_vec(),
        },
        0x02005f10 => OpCode::ResetDisplayMode {
            flag: p.get(4).copied().unwrap_or(0),
        },
        0x02006310 => OpCode::PlayVideo {
            loop_play: p.get(8).copied().unwrap_or(1) != 0,
            path: if p.len() > 9 {
                decode_cp932(&p[9..])
                    .trim()
                    .trim_end_matches(',')
                    .to_string()
            } else {
                String::new()
            },
        },
        0x02006600 => OpCode::SetCharaPos {
            trans: read_u16_le(p, 4),
            slot: p.get(6).copied().unwrap_or(0),
            x1: read_i16_le(p, 7),
            y1: read_i16_le(p, 9),
            x2: read_i16_le(p, 11),
            y2: read_i16_le(p, 13),
            dur: read_u16_le(p, 15),
            target: if p.len() > 17 {
                decode_cp932(&p[17..]).trim().trim_start_matches(',').to_string()
            } else {
                String::new()
            },
        },
        0x02006f10 => OpCode::ClearFilter {
            layer_id: read_u16_le(p, 4),
        },
        0x02007310 => OpCode::StopVideo,
        0x02007f10 => OpCode::ClearAllEffects,
        0x02008000 => OpCode::TitleAnim {
            raw: p[4..].to_vec(),
        },
        0x02008c00 => {
            let trans = read_u16_le(p, 4);
            let slot_cnt = p.get(6).copied().unwrap_or(0);
            let layers = if p.len() > 7 && slot_cnt > 0 {
                decode_cp932(&p[7..])
                    .trim_start_matches(',')
                    .split(',')
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty())
                    .collect()
            } else {
                Vec::new()
            };
            OpCode::SetCharaLayers {
                trans,
                slot_cnt,
                layers,
            }
        }
        0x0200a910 => OpCode::ScreenShake {
            param: read_u16_le(p, 4),
        },
        0x0200e600 => {
            let layer = p.get(6).copied().unwrap_or(0);
            // 末尾 ASCII 名称（如 black / filter001）
            let tail_idx = p.iter().rposition(|&b| b == b',').map(|i| i + 1).unwrap_or(p.len());
            let target = decode_cp932(&p[tail_idx..]).trim().to_string();
            OpCode::FilterAnim {
                layer,
                target,
                raw: p[4..].to_vec(),
            }
        }
        0x0200ef10 => OpCode::EcstasyNavi {
            level: p.get(4).copied().unwrap_or(0),
            target: if p.len() > 5 {
                decode_cp932(&p[5..]).trim().trim_start_matches(',').to_string()
            } else {
                String::new()
            },
        },

        // 0300 音频
        0x03000000 => OpCode::PlayBgm {
            fade_ms: read_u16_le(p, 6),
            track_id: if p.len() > 8 {
                decode_cp932(&p[8..]).trim().to_string()
            } else {
                String::new()
            },
        },
        0x03000310 => OpCode::PlayHSe2 {
            param: read_u16_le(p, 6),
            name: if p.len() > 8 {
                decode_cp932(&p[8..]).trim().to_string()
            } else {
                String::new()
            },
        },
        0x03001000 => OpCode::StopBgm,
        0x03002000 => OpCode::FadeBgm {
            fade_ms: read_u16_le(p, 4),
        },
        0x03002910 => OpCode::StopHSe2,
        0x03004600 => OpCode::PlayVoiceOnly {
            voice_id: decode_cp932(&p[4..]).trim().to_string(),
        },
        0x03004830 => OpCode::StopAllAudio,
        0x03008c00 => OpCode::PlaySe {
            param: read_u16_le(p, 6),
            name: if p.len() > 8 {
                decode_cp932(&p[8..]).trim().to_string()
            } else {
                String::new()
            },
        },
        0x0300ac00 => OpCode::StopSe,
        0x0300c210 => OpCode::PlayHSe1 {
            param: read_u16_le(p, 6),
            name: if p.len() > 8 {
                decode_cp932(&p[8..]).trim().to_string()
            } else {
                String::new()
            },
        },
        0x0300e210 => OpCode::StopHSe1,

        // 0400 系统 UI / 鉴赏
        0x04000000 => OpCode::ExitGame,
        0x04005100 => OpCode::OpenLoad,
        0x04006100 => OpCode::OpenConfig,
        0x04006400 => OpCode::GallerySlot {
            slot_type: read_u16_le(p, 4),
            x0: read_u16_le(p, 6),
            y0: read_u16_le(p, 8),
            x1: read_u16_le(p, 10),
            y1: read_u16_le(p, 12),
            payload: if p.len() > 14 {
                decode_cp932(&p[14..]).trim().to_string()
            } else {
                String::new()
            },
        },
        0x04008200 => OpCode::EnableSave {
            enabled: p.get(4).copied().unwrap_or(0) != 0,
        },
        0x04009200 => OpCode::EnableSkip {
            enabled: p.get(4).copied().unwrap_or(0) != 0,
        },
        0x0400a100 => OpCode::OpenReadme,
        0x0400a200 => OpCode::StaffRollLock {
            flag: p.get(4).copied().unwrap_or(0),
            scope: p.get(5).copied().unwrap_or(0),
            id: read_u16_le(p, 6),
        },
        0x0400b200 => OpCode::TitleFlag {
            in_title: p.get(4).copied().unwrap_or(0) != 0,
        },
        0x0400c300 => OpCode::GalleryInit {
            mode: read_u16_le(p, 4),
            slot_cnt: read_u16_le(p, 6),
            payload: if p.len() > 8 {
                decode_cp932(&p[8..]).trim().to_string()
            } else {
                String::new()
            },
        },

        // 0500 变量 / 等待 / Full Open / 快捷按钮
        0x05000000 => OpCode::ClearStage,
        0x05001000 => {
            let op_raw = p.get(4).copied().unwrap_or(0);
            let op = match op_raw {
                0 => VarWriteOp::Set,
                1 => VarWriteOp::Add,
                x => VarWriteOp::Raw(x),
            };
            OpCode::VarOp {
                op,
                scope: p.get(5).copied().unwrap_or(0),
                var_id: read_u16_be(p, 6),
                value: read_u16_le(p, 9),
            }
        }
        0x05003000 => OpCode::FullOpen {
            unlock: p.get(4).copied().unwrap_or(0) != 0,
        },
        0x05004100 => OpCode::ScriptUid {
            uid: read_u16_le(p, 4),
        },
        0x05007300 => OpCode::StandSpecial,
        0x05008200 => OpCode::Wait {
            ms: read_u32_le(p, 4),
        },
        0x05008c00 => OpCode::ShortcutBtnPos1 {
            params: read_8_u16_le(p, 4),
        },
        0x05009c00 => OpCode::ShortcutBtnVis1 {
            visible: p.get(4).copied().unwrap_or(0) != 0,
        },
        0x0500ac00 => OpCode::ShortcutBtnPos2 {
            params: read_8_u16_le(p, 4),
        },
        0x0500bc00 => OpCode::ShortcutBtnVis2 {
            visible: p.get(4).copied().unwrap_or(0) != 0,
        },
        0x0500cc00 => OpCode::ShortcutBtnPos3 {
            params: read_8_u16_le(p, 4),
        },
        0x0500dc00 => OpCode::ShortcutBtnVis3 {
            visible: p.get(4).copied().unwrap_or(0) != 0,
        },
        0x0500e100 => OpCode::Rand {
            max_val: read_u16_le(p, 4),
        },

        other => {
            return Err(IronError::ScriptParse {
                script: script.to_string(),
                pc,
                msg: format!("遇到未覆盖的操作码: 0x{other:08x}"),
            });
        }
    };
    Ok(op)
}

/// 中/日双语脚本缓存库（按需懒加载 + 支持无副作用按 `(script, pc)` 查双语文本）。
pub struct DualScriptBank {
    vpak: VpakReader,
    cn_cache: HashMap<String, ParsedScript>,
    jp_cache: HashMap<String, ParsedScript>,
}

impl DualScriptBank {
    pub fn new(vpak: VpakReader) -> Self {
        Self {
            vpak,
            cn_cache: HashMap::new(),
            jp_cache: HashMap::new(),
        }
    }

    pub fn vpak(&self) -> &VpakReader {
        &self.vpak
    }

    /// 列出全部正式脚本名（不含 6 张系统表）。
    pub fn list_script_names(&self) -> Vec<String> {
        self.vpak
            .entries()
            .iter()
            .filter_map(|e| e.key.strip_prefix("cn/"))
            .filter(|name| !is_system_table(name))
            .map(|s| s.to_string())
            .collect()
    }

    /// 获取指定语言的已解析脚本（自动缓存）。
    pub fn get_script(&mut self, lang: Language, name: &str) -> IronResult<&ParsedScript> {
        let lower = name.to_ascii_lowercase();
        let cache = match lang {
            Language::Cn => &mut self.cn_cache,
            Language::Jp => &mut self.jp_cache,
        };
        if !cache.contains_key(&lower) {
            let prefix = match lang {
                Language::Cn => "cn",
                Language::Jp => "jp",
            };
            let raw = self.vpak.read_bytes(&format!("{prefix}/{lower}"))?;
            let parsed = parse_script(&lower, &raw, lang)?;
            cache.insert(lower.clone(), parsed);
        }
        Ok(cache.get(&lower).expect("just inserted"))
    }

    /// 按 `(lang, script, pc)` 无副作用提取指定语言的当前对白/旁白/选项。
    pub fn get_instruction(
        &mut self,
        lang: Language,
        script: &str,
        pc: usize,
    ) -> IronResult<Option<Instruction>> {
        let sc = self.get_script(lang, script)?;
        Ok(sc.instructions.get(pc).cloned())
    }
}
