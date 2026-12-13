class_name SettingsModal
extends Control
## 1:1 完整复刻 PC 原版 3 页环境设置（4.7 寸触控友好，热区 >= 46px）：
## 第 1 页（音量・音声設定）：BGM / 语音 / SE / 视频音量 + 8 组角色独立语音音量；
## 第 2 页（文章・演出設定）：自动速度 1..10、文字速度 1..10、选项后继续/停止、仅已读/未读快进、
##                           字体切换、已读变色、语音途中停止、射精计数、淡入效果、窗口/全屏、对话框透明度；
## 第 3 页（その他設定）：四大 H 偏好预设 (sys[110..113])、排便/动画/陰毛/断面四大开关、
##                        存读档确认弹窗、双语热切与淫语标红。

signal closed
signal config_mutated

const TEXT_SPEED_PRESETS := [18, 26, 36, 48, 60, 78, 100, 130, 180, 1000]
const AUTO_SPEED_PRESETS := [3600, 3100, 2700, 2300, 1950, 1650, 1350, 1050, 750, 450]

var _engine: Object = null
var _state: Dictionary = {}
var _tab: int = 0
var _suppress_rebuild: bool = false

var _title_lbl: Label
var _desc_lbl: Label
var _close_btn: Button
var _tab_btns: Array[Button] = []
var _body_box: VBoxContainer
var _bg_tex_rect: TextureRect
var _bg_textures: Array[Texture2D] = [null, null, null]

func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build_ui()

func bind_engine(engine: Object) -> void:
	_engine = engine

func open_modal(state: Dictionary) -> void:
	_state = state
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	visible = true
	_rebuild_tab()

func sync_state(state: Dictionary) -> void:
	_state = state
	if visible and not _suppress_rebuild:
		_rebuild_tab()

func close_modal() -> void:
	visible = false
	closed.emit()

func _build_ui() -> void:
	var dim := ColorRect.new()
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0.02, 0.01, 0.04, 0.95)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(dim)

	_bg_tex_rect = TextureRect.new()
	_bg_tex_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_bg_tex_rect.visible = false
	_bg_tex_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_bg_tex_rect)

	var panel := PanelContainer.new()
	panel.name = "SettingsPanel"
	panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	panel.offset_left = 30
	panel.offset_top = 20
	panel.offset_right = -30
	panel.offset_bottom = -20
	add_child(panel)

	var vbox := VBoxContainer.new()
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vbox.add_theme_constant_override("separation", 10)
	panel.add_child(vbox)

	# 顶部页签与说明栏（对齐 PC 原版 3 页顶栏）
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 10)
	vbox.add_child(top)

	for i in range(3):
		var b := Button.new()
		b.name = "SettingsTab_%d" % i
		b.custom_minimum_size = Vector2(210, 48)
		b.pressed.connect(_select_tab.bind(i))
		top.add_child(b)
		_tab_btns.append(b)

	_desc_lbl = Label.new()
	_desc_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_desc_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_desc_lbl.add_theme_font_size_override("font_size", 16)
	_desc_lbl.add_theme_color_override("font_color", Color(0.92, 0.86, 0.72))
	top.add_child(_desc_lbl)

	_close_btn = Button.new()
	_close_btn.name = "SettingsCloseBtn"
	_close_btn.text = "返回"
	_close_btn.custom_minimum_size = Vector2(110, 48)
	_close_btn.pressed.connect(close_modal)
	top.add_child(_close_btn)

	_title_lbl = Label.new()
	_title_lbl.visible = false
	vbox.add_child(_title_lbl)

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vbox.add_child(scroll)

	_body_box = VBoxContainer.new()
	_body_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body_box.add_theme_constant_override("separation", 10)
	scroll.add_child(_body_box)

func _select_tab(idx: int) -> void:
	_tab = clampi(idx, 0, 2)
	_rebuild_tab()

func _rebuild_tab() -> void:
	var lang := str(_state.get("language", "cn"))
	var cfg: Dictionary = _state.get("config", {})
	_close_btn.text = UiTheme.tr_text(lang, "返回", "戻る")
	if _tab >= 0 and _tab < _bg_textures.size() and _bg_textures[_tab] != null:
		_bg_tex_rect.texture = _bg_textures[_tab]

	var tab_titles := [
		UiTheme.tr_text(lang, "音量・语音设置", "音量・音声設定"),
		UiTheme.tr_text(lang, "文章・演出设置", "文章・演出設定"),
		UiTheme.tr_text(lang, "其他设置", "その他設定"),
	]
	var tab_descs := [
		UiTheme.tr_text(lang, "设置音乐 / 语音 / 音效及各角色独立音量", "音楽/効果音/音声/各キャラクターのボリュームを設定します。"),
		UiTheme.tr_text(lang, "设置文章显示速度、快进与演出效果", "文章の表示設定、その他、演出関連の設定をします。"),
		UiTheme.tr_text(lang, "设置 H 选项预设、演出过滤与确认弹窗", "各種選択肢の表示設定、ダイアログの設定をします。"),
	]
	for i in range(3):
		_tab_btns[i].text = tab_titles[i]
		_tab_btns[i].modulate = Color(1.0, 0.86, 0.48) if i == _tab else Color.WHITE
	_desc_lbl.text = tab_descs[_tab]

	for c in _body_box.get_children():
		c.queue_free()

	if _tab == 0:
		_build_audio_tab(lang, cfg)
	elif _tab == 1:
		_build_text_effect_tab(lang, cfg)
	else:
		_build_other_tab(lang, cfg)

# === 第 1 页：音量・音声設定（复刻图四） ===

func _build_audio_tab(lang: String, cfg: Dictionary) -> void:
	var bgm_v := float(cfg.get("bgm_volume", 0.75))
	var se_v := float(cfg.get("se_volume", 0.85))
	var voc_v := float(cfg.get("voice_volume", 1.0))
	var vid_v := float(cfg.get("video_volume", 0.9))

	var master_panel := _make_section_box(UiTheme.tr_text(lang, "主音轨音量", "マスター音量"))
	var master_grid := GridContainer.new()
	master_grid.columns = 2
	master_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	master_grid.add_theme_constant_override("h_separation", 24)
	master_grid.add_theme_constant_override("v_separation", 8)
	master_panel.add_child(master_grid)

	_add_slider_into(master_grid, UiTheme.tr_text(lang, "音乐音量 (BGM)", "音楽音量"), bgm_v, 0.0, 1.0, 0.05, func(val: float):
		var c: Dictionary = _state.get("config", {})
		_apply_slider_no_rebuild(func(): _engine.call("set_audio_volumes", val, float(c.get("se_volume", 0.85)), float(c.get("voice_volume", 1.0)), float(c.get("video_volume", 0.9))))
	)
	_add_slider_into(master_grid, UiTheme.tr_text(lang, "语音总音量 (Voice)", "音声音量"), voc_v, 0.0, 1.0, 0.05, func(val: float):
		var c: Dictionary = _state.get("config", {})
		_apply_slider_no_rebuild(func(): _engine.call("set_audio_volumes", float(c.get("bgm_volume", 0.75)), float(c.get("se_volume", 0.85)), val, float(c.get("video_volume", 0.9))))
	)
	_add_slider_into(master_grid, UiTheme.tr_text(lang, "音效音量 (SE / H-SE)", "効果音音量"), se_v, 0.0, 1.0, 0.05, func(val: float):
		var c: Dictionary = _state.get("config", {})
		_apply_slider_no_rebuild(func(): _engine.call("set_audio_volumes", float(c.get("bgm_volume", 0.75)), val, float(c.get("voice_volume", 1.0)), float(c.get("video_volume", 0.9))))
	)
	_add_slider_into(master_grid, UiTheme.tr_text(lang, "动态视频音量 (Video)", "動画音量"), vid_v, 0.0, 1.0, 0.05, func(val: float):
		var c: Dictionary = _state.get("config", {})
		_apply_slider_no_rebuild(func(): _engine.call("set_audio_volumes", float(c.get("bgm_volume", 0.75)), float(c.get("se_volume", 0.85)), float(c.get("voice_volume", 1.0)), val))
	)

	# 8 组角色独立语音音量（严格对应 _system [CHARACTER]）
	var chara_panel := _make_section_box(UiTheme.tr_text(lang, "角色独立语音音量", "キャラクター別 音声音量"))
	var chara_grid := GridContainer.new()
	chara_grid.columns = 2
	chara_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chara_grid.add_theme_constant_override("h_separation", 24)
	chara_grid.add_theme_constant_override("v_separation", 8)
	chara_panel.add_child(chara_grid)

	var chara_vols: Array = cfg.get("chara_voice_volumes", [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0])
	var chara_specs := [
		{"idx": 0, "cn": "[蒂莉安娜] 语音", "jp": "[ティリアナ]音声"},
		{"idx": 6, "cn": "[娜瓦莉] 语音", "jp": "[ナヴァーリ]音声"},
		{"idx": 1, "cn": "[柯伦蒂娜] 语音", "jp": "[コレンティーナ]音声"},
		{"idx": 7, "cn": "[其他角色] 语音", "jp": "[その他]音声"},
		{"idx": 2, "cn": "[纯] 语音", "jp": "[ジュン]音声"},
		{"idx": 3, "cn": "[由依] 语音", "jp": "[ユイ]音声"},
		{"idx": 4, "cn": "[伊予] 语音", "jp": "[イヨ]音声"},
		{"idx": 5, "cn": "[诺艾尔] 语音", "jp": "[ノエル]音声"},
	]
	for spec in chara_specs:
		var cidx: int = spec["idx"]
		var cur_v := float(chara_vols[cidx]) if cidx < chara_vols.size() else 1.0
		_add_slider_into(chara_grid, UiTheme.tr_text(lang, spec["cn"], spec["jp"]), cur_v, 0.0, 1.0, 0.05, func(val: float):
			_apply_slider_no_rebuild(func(): _engine.call("set_chara_voice_volume", cidx, val))
		)

	var note := Label.new()
	note.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	note.text = UiTheme.tr_text(lang, "※本作不存在[男性语音]。", "※本作には[男性音声]は存在しません。")
	note.add_theme_font_size_override("font_size", 16)
	note.add_theme_color_override("font_color", Color(0.84, 0.78, 0.72))
	chara_panel.add_child(note)

# === 第 2 页：文章・演出設定（复刻图五） ===

func _build_text_effect_tab(lang: String, cfg: Dictionary) -> void:
	var txt_spd := int(cfg.get("text_speed", 50))
	var auto_ms := int(cfg.get("auto_speed_ms", 1800))
	var skip_un := bool(cfg.get("skip_unread", false))
	var keep_after := bool(cfg.get("keep_auto_skip_after_choice", false))
	var font_style := int(cfg.get("font_style", 0))
	var read_color := bool(cfg.get("read_text_color", true))
	var voice_cut := bool(cfg.get("voice_cut_on_advance", true))
	var ecstasy := bool(cfg.get("ecstasy_navi_enabled", true))
	var fade_eff := bool(cfg.get("fade_effect_enabled", true))
	var fullscr := bool(cfg.get("fullscreen_window", false))
	var win_op := float(cfg.get("window_opacity", 0.85))

	var emit_fx := func(
		n_keep: bool, n_font: int, n_rcol: bool, n_vcut: bool,
		n_ecs: bool, n_fade: bool, n_fs: bool, n_op: float
	):
		_engine.call("set_text_effect_options", n_keep, n_font, n_rcol, n_vcut, n_ecs, n_fade, n_fs, n_op)
		config_mutated.emit()

	var cols := HBoxContainer.new()
	cols.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	cols.add_theme_constant_override("separation", 16)
	_body_box.add_child(cols)

	# 左列：文章関係の設定
	var left_box := _make_section_box_in(cols, UiTheme.tr_text(lang, "文章相关设置", "文章関係の設定"))
	left_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var cur_auto_step := _nearest_auto_step(auto_ms)
	_add_step10_row(left_box, UiTheme.tr_text(lang, "自动播放速度", "自動文章表示速度"), lang, cur_auto_step, func(step_idx: int):
		_engine.call("set_read_options", txt_spd, AUTO_SPEED_PRESETS[step_idx], skip_un)
		config_mutated.emit()
	)

	var cur_txt_step := _nearest_text_step(txt_spd)
	_add_step10_row(left_box, UiTheme.tr_text(lang, "文字显示速度", "文章表示速度"), lang, cur_txt_step, func(step_idx: int):
		_engine.call("set_read_options", TEXT_SPEED_PRESETS[step_idx], auto_ms, skip_un)
		config_mutated.emit()
	)

	_add_choice_row(
		left_box,
		UiTheme.tr_text(lang, "选项后自动/快进动作", "選択肢後の自動・早送り"),
		[UiTheme.tr_text(lang, "停止", "停止"), UiTheme.tr_text(lang, "继续", "継続")],
		1 if keep_after else 0,
		func(idx: int): emit_fx.call(idx == 1, font_style, read_color, voice_cut, ecstasy, fade_eff, fullscr, win_op)
	)

	_add_choice_row(
		left_box,
		UiTheme.tr_text(lang, "快进功能类型", "早送り機能のタイプ選択"),
		[UiTheme.tr_text(lang, "仅已读", "既読のみ"), UiTheme.tr_text(lang, "含未读", "未読も")],
		1 if skip_un else 0,
		func(idx: int):
			_engine.call("set_read_options", txt_spd, auto_ms, idx == 1)
			config_mutated.emit()
	)

	var font_names := [
		UiTheme.tr_text(lang, "默认黑体", "ゴシック体"),
		UiTheme.tr_text(lang, "明朝衬线", "明朝体"),
		UiTheme.tr_text(lang, "圆体柔体", "丸ゴシック"),
	]
	_add_choice_row(
		left_box,
		UiTheme.tr_text(lang, "字体变更", "フォントの変更"),
		font_names,
		clampi(font_style, 0, 2),
		func(idx: int): emit_fx.call(keep_after, idx, read_color, voice_cut, ecstasy, fade_eff, fullscr, win_op)
	)

	_add_choice_row(
		left_box,
		UiTheme.tr_text(lang, "已读文字变色", "既読文字の色変更"),
		[UiTheme.tr_text(lang, "开启", "有り"), UiTheme.tr_text(lang, "关闭", "無し")],
		0 if read_color else 1,
		func(idx: int): emit_fx.call(keep_after, font_style, idx == 0, voice_cut, ecstasy, fade_eff, fullscr, win_op)
	)

	_add_choice_row(
		left_box,
		UiTheme.tr_text(lang, "翻页停止语音", "音声途中停止"),
		[UiTheme.tr_text(lang, "有效", "有効"), UiTheme.tr_text(lang, "无效", "無効")],
		0 if voice_cut else 1,
		func(idx: int): emit_fx.call(keep_after, font_style, read_color, idx == 0, ecstasy, fade_eff, fullscr, win_op)
	)

	# 右列：演出関係の設定
	var right_box := _make_section_box_in(cols, UiTheme.tr_text(lang, "演出相关设置", "演出関係の設定"))
	right_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	_add_choice_row(
		right_box,
		UiTheme.tr_text(lang, "射精倒计时导航", "射精カウント"),
		[UiTheme.tr_text(lang, "开启", "有り"), UiTheme.tr_text(lang, "关闭", "無し")],
		0 if ecstasy else 1,
		func(idx: int): emit_fx.call(keep_after, font_style, read_color, voice_cut, idx == 0, fade_eff, fullscr, win_op)
	)

	_add_choice_row(
		right_box,
		UiTheme.tr_text(lang, "淡入淡出效果", "フェード効果"),
		[UiTheme.tr_text(lang, "开启", "有り"), UiTheme.tr_text(lang, "关闭", "無し")],
		0 if fade_eff else 1,
		func(idx: int): emit_fx.call(keep_after, font_style, read_color, voice_cut, ecstasy, idx == 0, fullscr, win_op)
	)

	var is_ios := (OS.get_name() == "iOS")
	if is_ios:
		_add_choice_row(
			right_box,
			UiTheme.tr_text(lang, "画面尺寸 (iOS 固定全屏)", "画面の大きさ (iOS 全画面固定)"),
			[UiTheme.tr_text(lang, "全屏", "全画面")],
			0,
			func(_idx: int): pass
		)
	else:
		_add_choice_row(
			right_box,
			UiTheme.tr_text(lang, "画面尺寸", "画面の大きさ"),
			[UiTheme.tr_text(lang, "窗口", "窓枠"), UiTheme.tr_text(lang, "全屏", "全画面")],
			1 if fullscr else 0,
			func(idx: int): emit_fx.call(keep_after, font_style, read_color, voice_cut, ecstasy, fade_eff, idx == 1, win_op)
		)

	_add_slider_into(
		right_box,
		UiTheme.tr_text(lang, "对话框不透明度", "ウィンドウの不透明度"),
		win_op, 0.2, 1.0, 0.05,
		func(val: float):
			var c: Dictionary = _state.get("config", {})
			_apply_slider_no_rebuild(func():
				_engine.call(
					"set_text_effect_options",
					bool(c.get("keep_auto_skip_after_choice", false)),
					int(c.get("font_style", 0)),
					bool(c.get("read_text_color", true)),
					bool(c.get("voice_cut_on_advance", true)),
					bool(c.get("ecstasy_navi_enabled", true)),
					bool(c.get("fade_effect_enabled", true)),
					bool(c.get("fullscreen_window", false)),
					val
				)
			)
	)

# === 第 3 页：その他設定（复刻图六 + 移植双语/淫语增强） ===

func _build_other_tab(lang: String, cfg: Dictionary) -> void:
	var sec1 := _make_section_box(UiTheme.tr_text(lang, "选项・显示设置", "選択肢・表示の設定"))
	var grid1 := GridContainer.new()
	grid1.columns = 2
	grid1.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid1.add_theme_constant_override("h_separation", 22)
	grid1.add_theme_constant_override("v_separation", 8)
	sec1.add_child(grid1)

	var prefs: Array = cfg.get("h_prefs", [0, 0, 0, 0])
	var pref_specs := [
		{
			"idx": 0,
			"cn": "性器插入时射精选择",
			"jp": "性器挿入時の射精選択",
			"opts_cn": ["选择", "腔内", "腔外"],
			"opts_jp": ["選択", "腔内", "腔外"],
		},
		{
			"idx": 1,
			"cn": "口交时射精选择",
			"jp": "フェラチオ時の射精選択",
			"opts_cn": ["选择", "口内", "颜射"],
			"opts_jp": ["選択", "口内", "顔射"],
		},
		{
			"idx": 2,
			"cn": "轮奸演出选择",
			"jp": "輪姦プレイの選択",
			"opts_cn": ["选择", "进行", "跳过"],
			"opts_jp": ["選択", "する", "しない"],
		},
		{
			"idx": 3,
			"cn": "拳交演出选择",
			"jp": "フィストファックプレイの選択",
			"opts_cn": ["选择", "进行", "跳过"],
			"opts_jp": ["選択", "する", "しない"],
		},
	]
	for sp in pref_specs:
		var idx: int = sp["idx"]
		var cur := int(prefs[idx]) if idx < prefs.size() else 0
		var opts: Array = sp["opts_jp"] if lang == "jp" else sp["opts_cn"]
		_add_choice_row(
			grid1,
			UiTheme.tr_text(lang, sp["cn"], sp["jp"]),
			opts,
			cur,
			func(v: int):
				_engine.call("set_h_preference", idx, v)
				config_mutated.emit()
		)

	var scat := bool(cfg.get("scat_filter", false))
	_add_choice_row(
		grid1,
		UiTheme.tr_text(lang, "排便场景演出 (sys[222])", "スカトロシーンの排便"),
		[UiTheme.tr_text(lang, "开启", "有り"), UiTheme.tr_text(lang, "关闭", "無し")],
		1 if scat else 0,
		func(v: int):
			_engine.call("set_scat_filter", v == 1)
			config_mutated.emit()
	)

	var pubic_hidden := bool(cfg.get("pubic_hair_hidden", false))
	_add_choice_row(
		grid1,
		UiTheme.tr_text(lang, "陰毛显示 (sys[200])", "陰毛表示"),
		[UiTheme.tr_text(lang, "有毛", "有り"), UiTheme.tr_text(lang, "无毛", "無し")],
		1 if pubic_hidden else 0,
		func(v: int):
			_engine.call("set_pubic_hair_hidden", v == 1)
			config_mutated.emit()
	)

	var noanime := bool(cfg.get("anime_disabled", false))
	_add_choice_row(
		grid1,
		UiTheme.tr_text(lang, "动态动画演出 (sys[221])", "アニメーション"),
		[UiTheme.tr_text(lang, "开启", "有り"), UiTheme.tr_text(lang, "关闭", "無し")],
		1 if noanime else 0,
		func(v: int):
			_engine.call("set_anime_disabled", v == 1)
			config_mutated.emit()
	)

	var danmen_hidden := bool(cfg.get("cross_section_hidden", false))
	_add_choice_row(
		grid1,
		UiTheme.tr_text(lang, "断面图显示 (sys[220])", "断面表示"),
		[UiTheme.tr_text(lang, "开启", "有り"), UiTheme.tr_text(lang, "关闭", "無し")],
		1 if danmen_hidden else 0,
		func(v: int):
			_engine.call("set_cross_section_hidden", v == 1)
			config_mutated.emit()
	)

	# 对话框确认 & 移植增强
	var sec2 := _make_section_box(UiTheme.tr_text(lang, "确认弹窗与移植增强设置", "ダイアログの設定・移植機能"))
	var grid2 := GridContainer.new()
	grid2.columns = 2
	grid2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid2.add_theme_constant_override("h_separation", 22)
	grid2.add_theme_constant_override("v_separation", 8)
	sec2.add_child(grid2)

	var c_save := bool(cfg.get("confirm_save", true))
	var c_load := bool(cfg.get("confirm_load", true))
	_add_choice_row(
		grid2,
		UiTheme.tr_text(lang, "存档确认弹窗", "セーブ確認"),
		[UiTheme.tr_text(lang, "开启", "有り"), UiTheme.tr_text(lang, "关闭", "無し")],
		0 if c_save else 1,
		func(v: int):
			_engine.call("set_confirm_options", v == 0, c_load)
			config_mutated.emit()
	)
	_add_choice_row(
		grid2,
		UiTheme.tr_text(lang, "读档确认弹窗", "ロード確認"),
		[UiTheme.tr_text(lang, "开启", "有り"), UiTheme.tr_text(lang, "关闭", "無し")],
		0 if c_load else 1,
		func(v: int):
			_engine.call("set_confirm_options", c_save, v == 0)
			config_mutated.emit()
	)

	_add_choice_row(
		grid2,
		UiTheme.tr_text(lang, "显示语言 (双语无副作用热切)", "表示言語 (リアルタイム切替)"),
		["中文", "日本語"],
		1 if lang == "jp" else 0,
		func(v: int):
			_engine.call("set_language", "jp" if v == 1 else "cn")
			config_mutated.emit()
	)

	var vulgar := bool(cfg.get("vulgar_highlight", true))
	_add_choice_row(
		grid2,
		UiTheme.tr_text(lang, "淫语标红 (_vulgarword)", "淫語レッド強調"),
		[UiTheme.tr_text(lang, "开启", "有り"), UiTheme.tr_text(lang, "关闭", "無し")],
		0 if vulgar else 1,
		func(v: int):
			_engine.call("set_vulgar_highlight", v == 0)
			config_mutated.emit()
	)

# === 通用 UI 构建助手 ===

func _make_section_box(title: String) -> VBoxContainer:
	return _make_section_box_in(_body_box, title)

func _make_section_box_in(parent: Control, title: String) -> VBoxContainer:
	var pc := PanelContainer.new()
	pc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pc.add_theme_stylebox_override(
		"panel",
		UiTheme.make_panel_box(Color(0.09, 0.06, 0.11, 0.88), Color(0.56, 0.42, 0.25, 0.72), 8, 12)
	)
	parent.add_child(pc)
	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 8)
	pc.add_child(vb)

	var hdr := Label.new()
	hdr.text = title
	hdr.add_theme_font_size_override("font_size", 19)
	hdr.add_theme_color_override("font_color", Color(0.98, 0.85, 0.56))
	vb.add_child(hdr)
	return vb

func _add_choice_row(parent: Control, label_text: String, opts: Array, active_idx: int, cb: Callable) -> void:
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 8)

	var lbl := Label.new()
	lbl.text = label_text
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.add_theme_font_size_override("font_size", 18)
	row.add_child(lbl)

	for i in range(opts.size()):
		var b := Button.new()
		b.text = str(opts[i])
		b.custom_minimum_size = Vector2(78 if opts.size() >= 3 else 96, 44)
		b.add_theme_font_size_override("font_size", 17)
		if i == active_idx:
			b.modulate = Color(1.0, 0.86, 0.48)
		var local_i := i
		b.pressed.connect(func(): cb.call(local_i))
		row.add_child(b)
	parent.add_child(row)

func _add_step10_row(parent: Control, label_text: String, lang: String, active_step: int, cb: Callable) -> void:
	var wrap := VBoxContainer.new()
	wrap.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	wrap.add_theme_constant_override("separation", 4)

	var lbl := Label.new()
	lbl.text = "%s (%d / 10)" % [label_text, active_step + 1]
	lbl.add_theme_font_size_override("font_size", 17)
	wrap.add_child(lbl)

	var bar := HBoxContainer.new()
	bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.add_theme_constant_override("separation", 4)
	wrap.add_child(bar)

	var slow_lbl := Label.new()
	slow_lbl.text = UiTheme.tr_text(lang, "慢", "遅")
	slow_lbl.add_theme_font_size_override("font_size", 16)
	bar.add_child(slow_lbl)

	for i in range(10):
		var b := Button.new()
		b.text = str(i + 1)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.custom_minimum_size = Vector2(38, 42)
		b.add_theme_font_size_override("font_size", 16)
		if i == active_step:
			b.modulate = Color(1.0, 0.86, 0.48)
		var local_i := i
		b.pressed.connect(func(): cb.call(local_i))
		bar.add_child(b)

	var fast_lbl := Label.new()
	fast_lbl.text = UiTheme.tr_text(lang, "快", "速")
	fast_lbl.add_theme_font_size_override("font_size", 16)
	bar.add_child(fast_lbl)
	parent.add_child(wrap)

func _add_slider_into(parent: Control, label_text: String, cur: float, min_v: float, max_v: float, step_v: float, cb: Callable) -> void:
	var row := HBoxContainer.new()
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 10)

	var lbl := Label.new()
	lbl.text = label_text
	lbl.custom_minimum_size = Vector2(200, 40)
	lbl.add_theme_font_size_override("font_size", 17)
	row.add_child(lbl)

	var slider := HSlider.new()
	slider.min_value = min_v
	slider.max_value = max_v
	slider.step = step_v
	slider.value = cur
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.custom_minimum_size = Vector2(180, 40)
	row.add_child(slider)

	var val_lbl := Label.new()
	val_lbl.custom_minimum_size = Vector2(64, 40)
	val_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val_lbl.text = "%d%%" % int(round(cur * 100.0))
	row.add_child(val_lbl)

	slider.value_changed.connect(func(nv: float):
		val_lbl.text = "%d%%" % int(round(nv * 100.0))
		cb.call(nv)
	)
	slider.drag_ended.connect(func(_changed: bool):
		config_mutated.emit()
	)
	parent.add_child(row)

func _apply_slider_no_rebuild(work: Callable) -> void:
	_suppress_rebuild = true
	work.call()
	_suppress_rebuild = false

static func _nearest_text_step(val: int) -> int:
	var best_i := 4
	var best_d := 999999
	for i in range(TEXT_SPEED_PRESETS.size()):
		var d := absi(TEXT_SPEED_PRESETS[i] - val)
		if d < best_d:
			best_d = d
			best_i = i
	return best_i

static func _nearest_auto_step(ms: int) -> int:
	var best_i := 5
	var best_d := 999999
	for i in range(AUTO_SPEED_PRESETS.size()):
		var d := absi(AUTO_SPEED_PRESETS[i] - ms)
		if d < best_d:
			best_d = d
			best_i = i
	return best_i
