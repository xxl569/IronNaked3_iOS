//! 解析 6 张明文系统表（_system, _var, _filemacro, _charafilemacro, _charaview, _vulgarword）。

use crate::vpak::VpakReader;
use crate::{IronError, IronResult};
use encoding_rs::SHIFT_JIS;
use std::collections::HashMap;

/// 从 `[u16_le len][bytes]` 格式系统表中解码出全部行（CP932 -> UTF-8）。
pub fn parse_length_prefixed_lines(raw: &[u8]) -> IronResult<Vec<String>> {
    let mut pos = 0usize;
    let mut lines = Vec::new();
    while pos + 2 <= raw.len() {
        let len = u16::from_le_bytes([raw[pos], raw[pos + 1]]) as usize;
        pos += 2;
        if pos + len > raw.len() {
            return Err(IronError::InvalidVpak(format!(
                "系统表行长度越界: pos={pos}, len={len}, total={}",
                raw.len()
            )));
        }
        let slice = &raw[pos..pos + len];
        pos += len;
        let trimmed = slice.split(|&b| b == 0).next().unwrap_or(slice);
        let (cow, _, _) = SHIFT_JIS.decode(trimmed);
        lines.push(cow.trim_end_matches(['\r', '\n']).to_string());
    }
    Ok(lines)
}

/// 立绘鉴赏背景条目。
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct CharaViewBg {
    pub id: String,
    pub label: String,
}

/// 立绘鉴赏角色条目（按真实 `_charafilemacro` 身体/表情自动归类，100% 命中真实图像）。
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct CharaViewChara {
    pub id: String,
    pub name: String,
    /// `(服装标签, 该服装下的全部立绘宏名列表)`。
    pub costumes: Vec<(String, Vec<String>)>,
}

/// 立绘鉴赏完整目录。
#[derive(Debug, Clone, Default, serde::Serialize, serde::Deserialize)]
pub struct CharaViewCatalog {
    pub bgs: Vec<CharaViewBg>,
    pub charas: Vec<CharaViewChara>,
}

/// 事件 CG 分组条目（将同场景的多张差分归为一组，供 CG 鉴赏一格看多张差分）。
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct HcgGroup {
    pub index: usize,
    pub id: String,
    pub chara: String,
    pub items: Vec<String>,
}

/// 整套游戏只读系统表集合。
#[derive(Debug, Clone)]
pub struct SystemTables {
    /// `_system` 键值对配置。
    pub config: HashMap<String, String>,
    /// `_var` `[HCG]` 2,510 条 CG 鉴赏名。
    pub hcg_list: Vec<String>,
    /// 按原版场景前缀 `fm_<chara>_<scene>` 保序聚合后的 100 组事件 CG。
    pub hcg_groups: Vec<HcgGroup>,
    /// `_var` `[HSC]` 147 条回想场景名。
    pub hsc_list: Vec<String>,
    /// `_filemacro` 宏名（小写）-> 叠加图层名列表（1~3 层）。
    pub file_macros: HashMap<String, Vec<String>>,
    /// `_charafilemacro` 立绘宏名（小写）-> 叠加图层名列表（身体/表情）。
    pub chara_macros: HashMap<String, Vec<String>>,
    /// `_charaview` 立绘鉴赏原始行。
    pub chara_view_lines: Vec<String>,
    /// `_charaview` 结构化立绘鉴赏目录（背景 + 角色服装/表情）。
    pub chara_view: CharaViewCatalog,
    /// `_vulgarword` 标红词表（33 词）。
    pub vulgar_words: Vec<String>,
    /// EventCGFlagCheck 陰毛变体替换开关与索引配置。
    pub event_cg_flag_check: bool,
    pub event_cg_chara_idx: usize,
    pub event_cg_parts_idx: usize,
    /// 淫语标红十六进制颜色（默认 `ff0000`）。
    pub vulgar_word_color: String,
}

impl SystemTables {
    /// 从 `scripts.vpak` 加载 6 张系统表（中日逐字节一致，统一从 `jp/` 前缀读取）。
    pub fn load_from_vpak(scripts: &VpakReader) -> IronResult<Self> {
        let sys_lines = parse_length_prefixed_lines(&scripts.read_bytes("jp/_system")?)?;
        let var_lines = parse_length_prefixed_lines(&scripts.read_bytes("jp/_var")?)?;
        let fmacro_lines = parse_length_prefixed_lines(&scripts.read_bytes("jp/_filemacro")?)?;
        let cmacro_lines = parse_length_prefixed_lines(&scripts.read_bytes("jp/_charafilemacro")?)?;
        let cview_lines = parse_length_prefixed_lines(&scripts.read_bytes("jp/_charaview")?)?;
        let vulgar_lines = parse_length_prefixed_lines(&scripts.read_bytes("jp/_vulgarword")?)?;

        // 1. 解析 _system
        let mut config = HashMap::new();
        for line in &sys_lines {
            let t = line.trim();
            if t.is_empty() || t.starts_with(';') || t.starts_with('[') {
                continue;
            }
            if let Some((k, v)) = t.split_once('=') {
                config.insert(k.trim().to_string(), v.trim().to_string());
            }
        }

        let event_cg_flag_check = config
            .get("EventCGFlagCheck")
            .map(|v| v == "1")
            .unwrap_or(true);
        let event_cg_chara_idx = config
            .get("EventCGCharaNumber")
            .and_then(|v| v.split(',').next())
            .and_then(|s| s.parse::<usize>().ok())
            .unwrap_or(4);
        let event_cg_parts_idx = config
            .get("EventCGPartsNumber")
            .and_then(|v| v.split(',').next())
            .and_then(|s| s.parse::<usize>().ok())
            .unwrap_or(6);
        let vulgar_word_color = config
            .get("VULGAR_WORD_COLOR")
            .cloned()
            .unwrap_or_else(|| "ff0000".to_string());

        // 2. 解析 _var ([HCG] 与 [HSC])
        let mut hcg_list = Vec::new();
        let mut hsc_list = Vec::new();
        let mut cur_sec = "";
        for line in &var_lines {
            let t = line.trim();
            if t.is_empty() || t.starts_with(';') {
                continue;
            }
            if t.eq_ignore_ascii_case("[HCG]") {
                cur_sec = "HCG";
                continue;
            }
            if t.eq_ignore_ascii_case("[HSC]") {
                cur_sec = "HSC";
                continue;
            }
            if t.starts_with('[') {
                cur_sec = "";
                continue;
            }
            match cur_sec {
                "HCG" => hcg_list.push(t.to_string()),
                "HSC" => hsc_list.push(t.to_string()),
                _ => {}
            }
        }

        // 2.5 按原版事件场景前缀 `fm_<chara>_<scene>` 保序聚合为事件 CG 组（100 组）
        let hcg_groups = build_hcg_groups(&hcg_list);

        // 3. 解析 _filemacro 与 _charafilemacro (格式: key=layer1/layer2/...)
        let file_macros = parse_macro_table(&fmacro_lines);
        let chara_macros = parse_macro_table(&cmacro_lines);

        // 4. 解析 _vulgarword
        let mut vulgar_words = Vec::new();
        for line in &vulgar_lines {
            let t = line.trim();
            if t.is_empty() || t.starts_with(';') || t.starts_with('[') {
                continue;
            }
            vulgar_words.push(t.to_string());
        }

        // 5. 初始立绘目录留空，挂载 img.vpak 后由 `populate_real_chara_view` 填充 100% 真实图像
        let chara_view = CharaViewCatalog::default();

        Ok(Self {
            config,
            hcg_list,
            hcg_groups,
            hsc_list,
            file_macros,
            chara_macros,
            chara_view_lines: cview_lines,
            chara_view,
            vulgar_words,
            event_cg_flag_check,
            event_cg_chara_idx,
            event_cg_parts_idx,
            vulgar_word_color,
        })
    }

    /// 展开图像/立绘宏为具体底层 GRD 名称列表，并根据 `sys_pubic_hide` (`sys[14]==1`) 应用 `_100_` -> `_101_` 陰毛替换规则。
    pub fn expand_image_layers(&self, name: &str, sys_pubic_hide: bool) -> Vec<String> {
        let trimmed = name.trim();
        if trimmed.is_empty() || trimmed == "-" || trimmed == "0000" {
            return Vec::new();
        }
        let lower = trimmed.to_lowercase();
        let raw_layers: Vec<String> = if let Some(layers) = self.file_macros.get(&lower) {
            layers.clone()
        } else if let Some(layers) = self.chara_macros.get(&lower) {
            layers.clone()
        } else if trimmed.contains('/') {
            trimmed
                .split('/')
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
                .collect()
        } else {
            vec![trimmed.to_string()]
        };

        if !(self.event_cg_flag_check && sys_pubic_hide) {
            return raw_layers;
        }

        raw_layers
            .into_iter()
            .map(|layer| self.apply_pubic_variant(&layer))
            .collect()
    }

    /// 按 `_system` 规则将可切陰毛事件图名 `idx4=='1'` 且 `idx6=='0'` 替换为 `'1'`（`_100_` -> `_101_`）。
    pub fn apply_pubic_variant(&self, layer_name: &str) -> String {
        let mut bytes = layer_name.as_bytes().to_vec();
        if bytes.len() > self.event_cg_parts_idx
            && bytes.len() > self.event_cg_chara_idx
            && bytes[self.event_cg_chara_idx] == b'1'
            && bytes[self.event_cg_parts_idx] == b'0'
        {
            bytes[self.event_cg_parts_idx] = b'1';
            if let Ok(s) = String::from_utf8(bytes) {
                return s;
            }
        }
        layer_name.to_string()
    }
    /// 从真实 `img.vpak` 与 `_charafilemacro` 构建 100% 可渲染的立绘鉴赏目录（规避前作残留 `_charaview` 模板黑图）。
    pub fn populate_real_chara_view(&mut self, img_vpak: &VpakReader) {
        use std::collections::BTreeMap;

        // 1. 收集 img.vpak 中全部真实背景（b/bg*）
        let mut bgs: Vec<CharaViewBg> = img_vpak
            .entries()
            .iter()
            .filter(|e| !e.is_empty() && e.key.starts_with("b/bg"))
            .map(|e| {
                let bare = e.key.strip_prefix("b/").unwrap_or(&e.key).to_string();
                CharaViewBg {
                    label: bare.to_ascii_uppercase(),
                    id: e.key.clone(),
                }
            })
            .collect();
        bgs.sort_by(|a, b| a.id.cmp(&b.id));

        // 2. 按 `_charafilemacro` 的真实 `fm_<chara>_*` -> `body` 分组构建角色与服装/表情表
        // map: chara_id -> (body_layer -> Vec<macro_key>)
        let mut grouped: BTreeMap<String, BTreeMap<String, Vec<String>>> = BTreeMap::new();
        for (macro_key, layers) in &self.chara_macros {
            let Some(body) = layers.first() else {
                continue;
            };
            if img_vpak.resolve_image_entry(body).is_none() {
                continue;
            }
            let mut parts = macro_key.split('_');
            let p0 = parts.next().unwrap_or("");
            let p1 = parts.next().unwrap_or("");
            if p0 != "fm" || p1.is_empty() {
                continue;
            }
            grouped
                .entry(p1.to_string())
                .or_default()
                .entry(body.to_ascii_lowercase())
                .or_default()
                .push(macro_key.clone());
        }

        let mut charas = Vec::new();
        for (cid, body_map) in grouped {
            let mut costumes = Vec::new();
            for (idx, (_body, mut macros)) in body_map.into_iter().enumerate() {
                macros.sort();
                costumes.push((format!("服装 {:02} ({}表情)", idx + 1, macros.len()), macros));
            }
            if !costumes.is_empty() {
                charas.push(CharaViewChara {
                    name: cid.to_ascii_uppercase(),
                    id: cid,
                    costumes,
                });
            }
        }

        self.chara_view = CharaViewCatalog { bgs, charas };
    }
}

fn build_hcg_groups(hcg_list: &[String]) -> Vec<HcgGroup> {
    let mut groups: Vec<HcgGroup> = Vec::new();
    let mut index_by_id: HashMap<String, usize> = HashMap::new();

    for raw_id in hcg_list {
        let parts: Vec<&str> = raw_id.split('_').collect();
        let (group_id, chara) = if parts.len() >= 3 {
            (
                format!("{}_{}_{}", parts[0], parts[1], parts[2]),
                parts[1].to_ascii_uppercase(),
            )
        } else {
            (raw_id.clone(), "ETC".to_string())
        };

        if let Some(&gidx) = index_by_id.get(&group_id) {
            groups[gidx].items.push(raw_id.clone());
        } else {
            let gidx = groups.len();
            index_by_id.insert(group_id.clone(), gidx);
            groups.push(HcgGroup {
                index: gidx,
                id: group_id,
                chara,
                items: vec![raw_id.clone()],
            });
        }
    }
    groups
}

fn parse_macro_table(lines: &[String]) -> HashMap<String, Vec<String>> {
    let mut map = HashMap::new();
    for line in lines {
        let t = line.trim();
        if t.is_empty() || t.starts_with(';') || t.starts_with('[') {
            continue;
        }
        if let Some((k, v)) = t.split_once('=') {
            let key = k.trim().to_lowercase();
            let parts: Vec<String> = v
                .split('/')
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
                .collect();
            if !key.is_empty() && !parts.is_empty() {
                map.insert(key, parts);
            }
        }
    }
    map
}
