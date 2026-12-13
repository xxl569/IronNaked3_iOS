//! iron_core 全量脚本零报错解析 + 双语无副作用热切 + 子脚本栈/存读档 + 四大开关 + 内存合成正交测试。

use iron_core::compositor::STAGE_RGBA_BYTES;
use iron_core::script::{Language, OpCode};
use iron_core::vm::{IronVm, VmEvent, VmWaitState, SCOPE_SCENARIO, SCOPE_SYSTEM, SYS_DANMEN_HIDDEN, SYS_NOANIME, SYS_PUBIC_RENDER, SYS_PUBIC_SWITCH, SYS_SCAT_FILTER};
use std::path::{Path, PathBuf};

fn resolve_assets_dir() -> PathBuf {
    let full = Path::new(r"U:\anti\yz\temp\iron_naked3_assets");
    if full.join("manifest.json").exists() {
        return full.to_path_buf();
    }
    PathBuf::from(r"U:\anti\yz\temp\iron_naked3_assets_sample")
}

#[test]
fn test_all_242_scripts_dual_language_parse_and_100pct_alignment() {
    let dir = resolve_assets_dir();
    let mut vm = IronVm::open_assets_dir(&dir).expect("加载外置资产包失败");

    // 校验 6 张系统表规模
    assert_eq!(vm.tables().hcg_list.len(), 2510, "HCG 条目数应为 2510");
    assert_eq!(vm.tables().hsc_list.len(), 147, "HSC 回想条目数应为 147");
    assert!(vm.tables().file_macros.len() >= 2600);
    assert!(vm.tables().chara_macros.len() >= 18000);
    assert_eq!(vm.tables().vulgar_words.len(), 33);

    // 穷尽解析全部 242 个脚本的日文与中文双轨，校验指令数与 4B Opcode 100% 逐条一致
    let names = vm.scripts_mut().list_script_names();
    assert_eq!(names.len(), 242, "应存在 242 个正式脚本");

    let mut total_cmds = 0usize;
    let mut select_count = 0usize;
    for name in &names {
        let cn_cmds: Vec<(u32, usize)> = {
            let sc = vm
                .scripts_mut()
                .get_script(Language::Cn, name)
                .unwrap_or_else(|e| panic!("CN 解析失败 {name}: {e}"));
            sc.instructions
                .iter()
                .map(|i| {
                    let ch_len = match &i.op {
                        OpCode::Select { choices } => {
                            select_count += 1;
                            choices.len()
                        }
                        _ => 0,
                    };
                    (i.raw_op, ch_len)
                })
                .collect()
        };
        let jp_cmds: Vec<(u32, usize)> = {
            let sc = vm
                .scripts_mut()
                .get_script(Language::Jp, name)
                .unwrap_or_else(|e| panic!("JP 解析失败 {name}: {e}"));
            sc.instructions
                .iter()
                .map(|i| {
                    let ch_len = match &i.op {
                        OpCode::Select { choices } => choices.len(),
                        _ => 0,
                    };
                    (i.raw_op, ch_len)
                })
                .collect()
        };
        assert_eq!(cn_cmds.len(), jp_cmds.len(), "脚本 {name} 中日指令数不一致");
        for (pc, ((cop, cch), (jop, jch))) in cn_cmds.iter().zip(jp_cmds.iter()).enumerate() {
            assert_eq!(cop, jop, "脚本 {name}#{pc} Opcode 不一致");
            assert_eq!(cch, jch, "脚本 {name}#{pc} 选项数不一致");
        }
        total_cmds += cn_cmds.len();
    }
    assert_eq!(total_cmds, 316_817, "全量指令总数应严格等于 316,817");
    assert_eq!(select_count, 127, "全量 Select 选项指令应为 127 条");
}

#[test]
fn test_bilingual_hot_switch_no_side_effects_and_cross_lang_save_load() {
    let dir = resolve_assets_dir();
    let mut vm = IronVm::open_assets_dir(&dir).expect("加载资产失败");

    // 跳转到含对白与语音的剧情脚本 ec01_01
    vm.jump_to_script("ec01_01", None).expect("跳转 ec01_01 失败");
    let state = vm.advance().expect("首句推进失败").clone();
    let cn_dlg = match state {
        VmWaitState::Dialogue(d) => d,
        other => panic!("预期停驻在对白句，实际: {other:?}"),
    };
    let events_before = vm.drain_events();
    assert!(!events_before.is_empty(), "进入首句应产生背景/语音等事件");

    // 记录热切前所有变量快照，随后切至日文
    let snap_cn = vm.save_snapshot();
    vm.set_language(Language::Jp).expect("热切日文失败");

    // 红线核验 1：热切严禁产生任何新事件（不重播语音/不重触发 BGM）
    assert!(
        vm.drain_events().is_empty(),
        "双语热切严禁产生副作用事件（如重播语音）"
    );
    let jp_dlg = match vm.wait_state() {
        VmWaitState::Dialogue(d) => d.clone(),
        other => panic!("热切后应仍停驻在对白态，实际: {other:?}"),
    };
    assert_eq!(jp_dlg.script, cn_dlg.script);
    assert_eq!(jp_dlg.pc, cn_dlg.pc);
    assert_ne!(jp_dlg.text, cn_dlg.text, "中日译文应不同");

    // 红线核验 2：在日文模式下读取中文模式下保存的存档，应跨语种 100% 互通且直接展示日文
    let json = serde_json::to_string(&snap_cn).expect("存档序列化失败");
    let restored: iron_core::vm::SaveSnapshot = serde_json::from_str(&json).expect("存档反序列化失败");
    vm.advance().expect("继续推进一句");
    vm.load_snapshot(restored).expect("读档失败");
    match vm.wait_state() {
        VmWaitState::Dialogue(d) => {
            assert_eq!(d.pc, cn_dlg.pc);
            assert_eq!(d.text, jp_dlg.text, "日文环境下读取中文存档应呈现日文文本");
        }
        other => panic!("读档后状态异常: {other:?}"),
    }
}

#[test]
fn test_four_switches_pubic_variant_and_video_noanime_branch() {
    let dir = resolve_assets_dir();
    let mut vm = IronVm::open_assets_dir(&dir).expect("加载资产失败");

    // 1. 陰毛开关：验证 _100_ -> _101_ 自动替换规则
    vm.set_pubic_hair_hidden(false);
    assert_eq!(vm.get_var(SCOPE_SYSTEM, SYS_PUBIC_SWITCH), 0);
    assert_eq!(vm.get_var(SCOPE_SYSTEM, SYS_PUBIC_RENDER), 0);
    assert_eq!(
        vm.tables().expand_image_layers("C01_100_01", vm.is_pubic_hair_hidden()),
        vec!["C01_100_01".to_string()]
    );

    vm.set_pubic_hair_hidden(true);
    assert_eq!(vm.get_var(SCOPE_SYSTEM, SYS_PUBIC_SWITCH), 1);
    assert_eq!(vm.get_var(SCOPE_SYSTEM, SYS_PUBIC_RENDER), 1);
    assert_eq!(
        vm.tables().expand_image_layers("C01_100_01", vm.is_pubic_hair_hidden()),
        vec!["C01_101_01".to_string()]
    );

    // 2. 断面 / 排便 / Full Open 开关校验
    vm.set_cross_section_hidden(true);
    assert_eq!(vm.get_var(SCOPE_SYSTEM, SYS_DANMEN_HIDDEN), 1);
    vm.set_scat_filter(true);
    assert_eq!(vm.get_var(SCOPE_SYSTEM, SYS_SCAT_FILTER), 1);

    assert!(!vm.is_hcg_unlocked("never_seen_cg"));
    vm.set_full_open(true);
    assert!(vm.is_hcg_unlocked("never_seen_cg"));
    assert!(vm.is_hsc_unlocked("never_seen_hsc"));

    // 3. 动态动画开关（sys[221]=0 播视频 vs sys[221]=1 走 noanime 静态差分）
    // ey02_01#11..#14 有 4 句前导对白，#15 判定 sys[221]，#16 触发 PlayVideo
    vm.set_anime_disabled(false);
    assert_eq!(vm.get_var(SCOPE_SYSTEM, SYS_NOANIME), 0);
    vm.jump_to_script("ey02_01", None).expect("跳转 ey02_01 失败");
    let mut has_video = false;
    for _ in 0..8 {
        vm.advance().expect("推进 ey02_01 失败");
        let evs = vm.drain_events();
        if evs.iter().any(|e| matches!(e, VmEvent::PlayVideo { .. })) {
            has_video = true;
            break;
        }
    }
    assert!(has_video, "sys[221]==0 时 ey02_01 应在 8 步内触发 PlayVideo 事件");

    // 开启 noanime=1，重跑 ey02_01 应跳过 PlayVideo 走静态 CG 分支（命中 fm_C04_15_06）
    vm.set_anime_disabled(true);
    vm.jump_to_script("ey02_01", None).expect("重跳 ey02_01 失败");
    let mut has_video_noanime = false;
    let mut hit_noanime_cg = false;
    for _ in 0..8 {
        vm.advance().expect("noanime 模式推进 ey02_01 失败");
        let evs = vm.drain_events();
        if evs.iter().any(|e| matches!(e, VmEvent::PlayVideo { .. })) {
            has_video_noanime = true;
        }
        if vm.stage().bg.as_deref() == Some("fm_C04_15_06") {
            hit_noanime_cg = true;
        }
    }
    assert!(!has_video_noanime, "sys[221]==1 时应走静态分支不播放视频");
    assert!(
        hit_noanime_cg,
        "noanime 分支应精准经过静态事件 CG 宏 fm_C04_15_06"
    );
}

#[test]
fn test_subscript_call_return_mid_save_load_and_select_bilingual() {
    let dir = resolve_assets_dir();
    let mut vm = IronVm::open_assets_dir(&dir).expect("加载资产失败");

    // 1. 实测主控脚本 00_00 压栈 CALL p001（含对白句）并在子脚本内执行跨语种存读档
    vm.jump_to_script("00_00", None).expect("跳转 00_00 失败");
    let mut in_p001 = false;
    for _ in 0..10 {
        let st = vm.advance().expect("推进 00_00 -> p001 失败").clone();
        if vm.current_script() == "p001" && matches!(st, VmWaitState::Dialogue(_)) {
            in_p001 = true;
            break;
        }
    }
    assert!(in_p001, "00_00 应自动压栈进入子脚本 p001 对白句");
    assert_eq!(vm.call_stack().len(), 1, "调用栈深度应为 1");
    assert_eq!(vm.call_stack()[0].script, "00_00");
    assert_eq!(vm.call_stack()[0].return_pc, 50);

    // 子脚本内对白句存读档往返验证（JSON 序列化 + 舞台/调用栈恢复）
    let snap = vm.save_snapshot();
    let saved_pc = snap.pc;
    let json = serde_json::to_string(&snap).expect("子脚本存档序列化失败");
    let restored: iron_core::vm::SaveSnapshot = serde_json::from_str(&json).expect("反序列化失败");

    vm.jump_to_script("start", None).expect("切至 start 清现场");
    vm.load_snapshot(restored).expect("子脚本读档失败");
    assert_eq!(vm.current_script(), "p001");
    assert_eq!(vm.pc(), saved_pc);
    assert_eq!(vm.call_stack().len(), 1);
    assert_eq!(vm.call_stack()[0].script, "00_00");
    assert!(vm.compose_stage_if_dirty().expect("读档后舞台补绘失败"));

    // 2. 实测回想模式 ey02_01#2 CALL effect,effect blackout_short 自动 RETURN 回到父脚本 #3 Select 选项并双语热切
    vm.set_var(SCOPE_SCENARIO, 0xFA, 1);
    vm.jump_to_script("ey02_01", None).expect("跳转 ey02_01 失败");
    let st = vm.advance().expect("推进 ey02_01 失败").clone();
    let choices = match st {
        VmWaitState::Select(c) => c,
        other => panic!("effect 子脚本返回后应停驻在 ey02_01#3 Select，实际: {other:?}"),
    };
    assert_eq!(vm.current_script(), "ey02_01");
    assert_eq!(choices.len(), 2, "ey02_01#3 应为 2 个乳环选项");
    let cn_c0 = choices[0].text.clone();
    let _ = vm.drain_events(); // 先消费本轮推进产生的旧事件
    vm.set_language(Language::Jp).expect("选项界面热切日文失败");
    assert!(vm.drain_events().is_empty(), "选项双语热切严禁产生副作用事件");
    if let VmWaitState::Select(jp_choices) = vm.wait_state() {
        assert_ne!(jp_choices[0].text, cn_c0, "选项文案应切换为日文");
    } else {
        panic!("热切后选项态丢失");
    }
    vm.choose_option(0).expect("提交选项失败");
    assert_eq!(vm.get_var(SCOPE_SCENARIO, 0x18), 1, "选戴上乳环后 scenario[0x18] 应置 1");
}

#[test]
fn test_full_assets_pack_integrity_webp_compose_and_video_ascii_map() {
    let dir = resolve_assets_dir();
    let mut vm = IronVm::open_assets_dir(&dir).expect("加载全量资产包失败");

    // 校验全量资产规模（仅在完整包存在时断言精确计数）
    if dir.ends_with("iron_naked3_assets") {
        assert_eq!(vm.img_vpak().len(), 16_093, "img.vpak 应含 16,093 条图像");
        assert_eq!(vm.audio_vpak().len(), 7_282, "audio.vpak 应含 7,282 条音频");
        // 验证特典广播剧 bgm/09_bonus 存在且为合法 OggS
        let bonus = vm.audio_vpak().read_bytes("bgm/09_bonus").expect("缺少特典广播剧");
        assert_eq!(&bonus[..4], b"OggS");

        // 验证真实事件图 fm_C04_15_06 与其去阴毛变体均可实解并合成出非纯黑像素
        vm.set_anime_disabled(true);
        vm.jump_to_script("ey02_01", None).expect("跳转失败");
        for _ in 0..6 {
            vm.advance().expect("推进失败");
            if vm.stage().bg.as_deref() == Some("fm_C04_15_06") {
                break;
            }
        }
        assert!(vm.compose_stage_if_dirty().expect("合成真实 HCG 失败"));
        let non_black = vm
            .stage_rgba()
            .as_chunks::<4>()
            .0
            .iter()
            .any(|px| px[0] > 0 || px[1] > 0 || px[2] > 0);
        assert!(non_black, "真实 WebP HCG 合成画面不应全黑");

        // 验证视频映射为规范化 ASCII ID（v001..v050）
        vm.set_anime_disabled(false);
        vm.jump_to_script("ey02_01", None).expect("跳转失败");
        let mut mapped_id = String::new();
        for _ in 0..8 {
            vm.advance().expect("推进失败");
            for ev in vm.drain_events() {
                if let VmEvent::PlayVideo { video_id, .. } = ev {
                    mapped_id = video_id;
                }
            }
            if !mapped_id.is_empty() {
                break;
            }
        }
        assert!(
            mapped_id.starts_with('v') && mapped_id.len() == 4 && mapped_id.is_ascii(),
            "视频 ID 必须为 ASCII 规范名 vXXX，实际: {mapped_id}"
        );
        assert!(dir.join("movies").join(format!("{mapped_id}.mp4")).exists());
        assert!(dir.join("movies_stub").join(format!("{mapped_id}.webp")).exists());
        assert!(dir.join("movies_stub").join(format!("{mapped_id}.ogg")).exists());
    }
}

#[test]
fn test_subscript_call_stack_save_load_and_dirty_compositor() {
    let dir = resolve_assets_dir();
    let mut vm = IronVm::open_assets_dir(&dir).expect("加载资产失败");

    // 进入 00_00（含子脚本 CALL 与变量操作）
    vm.jump_to_script("00_00", None).expect("跳转 00_00 失败");
    vm.set_var(SCOPE_SCENARIO, 100, 1);
    let _ = vm.advance().expect("推进 00_00 失败");

    // 校验舞台合成器的脏标记机制与 64MB LRU 红线
    let updated_first = vm.compose_stage_if_dirty().expect("首次合成失败");
    assert!(updated_first, "首次合成应返回 dirty=true");
    assert_eq!(vm.stage_rgba().len(), STAGE_RGBA_BYTES);
    let rev1 = vm.stage_frame_rev();

    let updated_second = vm.compose_stage_if_dirty().expect("二次合成检查失败");
    assert!(!updated_second, "无状态变更时严禁重复合成");
    assert_eq!(vm.stage_frame_rev(), rev1);
    assert!(
        vm.cpu_cache_bytes() <= 64 * 1024 * 1024,
        "CPU 解码缓存必须严格 <= 64MB"
    );

    // 切换陰毛开关应自动标脏并触发重绘
    vm.set_pubic_hair_hidden(true);
    assert!(vm.compose_stage_if_dirty().expect("切开关后合成失败"));
    assert_eq!(vm.stage_frame_rev(), rev1 + 1);
}

#[test]
fn test_m2_support_audio_gallery_charaview_and_recollection() {
    let dir = resolve_assets_dir();
    let mut vm = IronVm::open_assets_dir(&dir).expect("加载资产失败");

    // 1. 音乐室 9 曲（8 BGM + 第 9 首特典广播剧）与多种 BGM ID 兼容读取
    let tracks = vm.list_bgm_tracks();
    assert_eq!(tracks.len(), 9, "音乐室应包含 9 首曲目（含特典）");
    assert!(tracks.iter().any(|t| t.id == "09_bonus" && t.is_bonus));
    for id in ["01", "BGM01", "bgm/01", "09_bonus"] {
        let (bytes, _loop_s, sr) = vm.read_bgm_ogg(id).expect("BGM 读取失败");
        assert_eq!(&bytes[..4], b"OggS");
        assert!(sr == 44_100 || sr == 48_000);
    }
    assert_eq!(&vm.read_se_ogg("se001").expect("SE 读取失败")[..4], b"OggS");
    assert_eq!(&vm.read_hse_ogg("sse_002").expect("HSE 读取失败")[..4], b"OggS");
    assert_eq!(&vm.read_voice_ogg("c010020001").expect("语音读取失败")[..4], b"OggS");

    // 2. 立绘鉴赏真实目录（真实背景 b/bg* + 真实 _charafilemacro 角色立绘）与离屏预览合成
    assert!(vm.tables().chara_view.bgs.len() >= 70, "应包含 70+ 真实背景");
    assert!(!vm.tables().chara_view.charas.is_empty(), "应包含真实角色立绘组");
    let bg0 = vm.tables().chara_view.bgs[0].id.clone();
    let chara_macro = vm.tables().chara_view.charas[0].costumes[0].1[0].clone();
    let preview = vm
        .render_preview_rgba(Some(&bg0), Some(&chara_macro))
        .expect("立绘鉴赏离屏合成失败");
    assert_eq!(preview.len(), STAGE_RGBA_BYTES);
    assert!(preview.as_chunks::<4>().0.iter().any(|px| px[0] > 0 || px[1] > 0 || px[2] > 0));

    // 3. CG 分页与缩略图缩放 + 原版 UI 图解码
    vm.reset_gallery_unlocks();
    // 仅解锁第一组中的第 3 张差分，验证分组封面自动回落到首个已解锁差分
    vm.global_data_mut()
        .unlocked_hcg
        .insert("fm_c01_01_03".to_string());
    let partial_groups = vm.list_hcg_groups_page("ALL", 0, 12);
    assert_eq!(partial_groups.total_groups, 100, "应聚合为 100 组事件 CG");
    assert_eq!(partial_groups.total_cgs, 2510, "分组汇总差分总数应为 2510");
    assert_eq!(partial_groups.unlocked_cgs, 1);
    assert!(partial_groups.groups[0].unlocked);
    assert_eq!(partial_groups.groups[0].unlocked_count, 1);
    assert_eq!(partial_groups.groups[0].total_count, 12);
    assert_eq!(partial_groups.groups[0].cover_id, "fm_C01_01_03");
    assert!(!partial_groups.groups[1].unlocked);

    vm.set_full_open(true);
    let c01_groups = vm.list_hcg_groups_page("C01", 0, 20);
    assert_eq!(c01_groups.total_groups, 16, "C01 角色应包含 16 组事件 CG");
    assert_eq!(c01_groups.groups[0].id, "fm_C01_01");
    assert_eq!(c01_groups.groups[0].items.len(), 12);
    assert_eq!(c01_groups.groups[0].cover_id, "fm_C01_01_01");

    let (total_hcg, page0) = vm.list_hcg_page(0, 12);
    assert_eq!(total_hcg, 2510);
    assert_eq!(page0.len(), 12);
    assert!(page0[0].unlocked);
    let thumb = vm
        .render_hcg_thumbnail_rgba(&page0[0].id, 240, 135)
        .expect("CG 缩略图合成失败");
    assert_eq!(thumb.len(), 240 * 135 * 4);
    let ui_title = vm
        .decode_ui_image_rgba("a/title_00")
        .expect("原版标题图解码失败")
        .expect("缺少 a/title_00");
    assert_eq!((ui_title.0, ui_title.1), (1280, 720));

    // 4. 新游戏开局、淫语标红切换无副作用与 SaveSlotFile 跨语种序列化往返
    vm.start_new_game().expect("新游戏开局失败");
    assert!(!vm.in_recollection());
    let _ = vm.drain_events();
    vm.set_vulgar_highlight(false).expect("关闭标红失败");
    assert!(vm.drain_events().is_empty());
    let slot_json = vm
        .save_slot_json(1, "2026-12-13 06:15".to_string())
        .expect("SaveSlotFile 序列化失败");
    vm.set_language(Language::Jp).expect("切换日文失败");
    vm.load_slot_json(&slot_json).expect("SaveSlotFile 跨语种加载失败");

    // 5. H 回想室进入
    vm.enter_recollection("ey02_01").expect("进入回想室失败");
    assert!(vm.in_recollection());
    assert_eq!(vm.current_script(), "ey02_01");
}
