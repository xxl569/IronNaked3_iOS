class_name GalleryModal
extends Control
## 原版「年代記 - CHRONICLE -」完整复刻（对应图三）：
## - 主入口：原版 `a/entertainment_base` 底图 + Photograph / Stands Character / Background Music / Memory / Tips + Reset / Full Open；
## - 五大子界面：CG 2,510（支持切陰毛全屏）/ 立绘鉴赏 / 音乐室 9 曲含特典 / H 回想 147 / 原版 Tips 图文 (`a/tips`)；
## - 所有大图预览复用 Rust 侧唯一 `preview_texture`，严控 3GB RAM 显存水位。

signal closed
signal recollection_requested(hsc_script: String)
signal bgm_preview_requested(track_id: String, loop_enabled: bool)
signal bgm_stop_requested
signal config_mutated

# 子页索引：0=Photograph(CG), 1=Stands Character(立绘), 2=Background Music(音乐), 3=Memory(H回想), 4=Tips
var _engine: Object = null
var _state: Dictionary = {}
var _view_mode: String = "home" # "home" | "sub"
var _tab: int = 0
var _cg_chara: String = "ALL"
var _cg_page: int = 0
var _hsc_page: int = 0
var _cg_group_meta: Dictionary = {}
var _cg_group_unlocked_items: Array = []
var _cg_full_idx: int = -1
var _cg_full_bar_hidden: bool = false

# 立绘鉴赏索引
var _cv_catalog: Dictionary = {}
var _cv_bg_idx: int = 0
var _cv_chara_idx: int = 0
var _cv_costume_idx: int = 0
var _cv_expr_idx: int = 0

# 年代记主菜单与子视图节点
var _home_root: Control
var _home_bg_rect: TextureRect
var _home_desc_lbl: Label
var _home_back_btn: Button
var _home_btns: Dictionary = {}

var _sub_root: Control
var _title_lbl: Label
var _sub_home_btn: Button
var _sub_close_btn: Button
var _tab_btns: Array[Button] = []
var _body_host: Control

var _cg_fullscreen: Control
var _cg_full_rect: TextureRect
var _cg_tap_layer: Control
var _cg_full_bar: HBoxContainer
var _cg_full_show_bar_btn: Button
var _cg_full_info: Label

# Reset / Full Open 确认弹窗
var _confirm_overlay: Control
var _confirm_msg: Label
var _confirm_ok_btn: Button
var _confirm_cancel_btn: Button
var _pending_confirm_action: String = "" # "reset" | "full_open"

var _tips_texture: Texture2D = null

func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build_ui()

func bind_engine(engine: Object) -> void:
	_engine = engine
	if _engine != null:
		if _cg_full_rect != null:
			var tex: Variant = _engine.call("get_preview_texture")
			if tex is Texture2D:
				_cg_full_rect.texture = tex
		var bg_tex: Variant = _engine.call("load_ui_texture", "a/omake_base")
		if bg_tex == null:
			bg_tex = _engine.call("load_ui_texture", "a/entertainment_base")
		if bg_tex is Texture2D and _home_bg_rect != null:
			_home_bg_rect.texture = bg_tex
		var tips_tex: Variant = _engine.call("load_ui_texture", "a/tips")
		if tips_tex is Texture2D:
			_tips_texture = tips_tex

## initial_tab == -1 时进入原版「年代記 - CHRONICLE -」主菜单；0..4 时直接进入指定子页。
func open_modal(state: Dictionary, initial_tab: int = -1) -> void:
	_state = state
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	visible = true
	_cg_fullscreen.visible = false
	_confirm_overlay.visible = false
	if _cv_catalog.is_empty() and _engine != null:
		var raw := str(_engine.call("get_charaview_catalog_json"))
		var parsed: Variant = JSON.parse_string(raw)
		if parsed is Dictionary:
			_cv_catalog = parsed
	if initial_tab >= 0 and initial_tab <= 4:
		_view_mode = "sub"
		_tab = initial_tab
	else:
		_view_mode = "home"
	_rebuild()

func sync_state(state: Dictionary) -> void:
	_state = state
	if visible:
		if _cg_fullscreen.visible and _cg_full_idx >= 0 and _cg_full_idx < _cg_group_unlocked_items.size():
			_show_cg_fullscreen(_cg_full_idx)
		else:
			_rebuild()

func close_modal() -> void:
	_cg_fullscreen.visible = false
	_confirm_overlay.visible = false
	visible = false
	closed.emit()

func handle_back() -> bool:
	if not visible:
		return false
	if _confirm_overlay != null and _confirm_overlay.visible:
		_confirm_overlay.visible = false
		_pending_confirm_action = ""
		return true
	if _cg_fullscreen != null and _cg_fullscreen.visible:
		_cg_fullscreen.visible = false
		return true
	if _view_mode == "sub":
		_view_mode = "home"
		_rebuild()
		return true
	close_modal()
	return true

func _build_ui() -> void:
	var dim := ColorRect.new()
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0.03, 0.01, 0.05, 0.94)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(dim)

	# === 视图 1：年代記 - CHRONICLE - 主菜单（1:1 复刻图三） ===
	_home_root = Control.new()
	_home_root.name = "ChronicleHomeRoot"
	_home_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_home_root)

	_home_bg_rect = TextureRect.new()
	_home_bg_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_home_bg_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_home_bg_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	_home_bg_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_home_root.add_child(_home_bg_rect)

	var home_tint := ColorRect.new()
	home_tint.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	home_tint.color = Color(0.05, 0.01, 0.09, 0.62)
	home_tint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_home_root.add_child(home_tint)

	# 顶部紫金横幅（高不透明度防任何底纹干扰文字阅读）
	var banner := PanelContainer.new()
	banner.position = Vector2(0, 0)
	banner.size = Vector2(1280, 74)
	banner.add_theme_stylebox_override(
		"panel",
		UiTheme.make_panel_box(Color(0.18, 0.03, 0.28, 0.96), Color(0.86, 0.66, 0.34, 0.95), 0, 10)
	)
	_home_root.add_child(banner)

	var bh := HBoxContainer.new()
	bh.add_theme_constant_override("separation", 14)
	banner.add_child(bh)

	var brand_lbl := Label.new()
	brand_lbl.text = "年代記 - CHRONICLE -"
	brand_lbl.add_theme_font_size_override("font_size", 28)
	brand_lbl.add_theme_color_override("font_color", Color(0.75, 0.96, 0.36))
	brand_lbl.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
	brand_lbl.add_theme_constant_override("outline_size", 5)
	bh.add_child(brand_lbl)

	_home_desc_lbl = Label.new()
	_home_desc_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_home_desc_lbl.add_theme_font_size_override("font_size", 15)
	_home_desc_lbl.add_theme_color_override("font_color", Color(0.96, 0.94, 0.98))
	_home_desc_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	bh.add_child(_home_desc_lbl)

	_home_back_btn = Button.new()
	_home_back_btn.name = "ChronicleBackBtn"
	_home_back_btn.text = "Back"
	_home_back_btn.custom_minimum_size = Vector2(130, 50)
	_home_back_btn.pressed.connect(close_modal)
	bh.add_child(_home_back_btn)

	# 居中 5 条年代记大入口 + 底部 Reset / Full Open
	var menu_col := VBoxContainer.new()
	menu_col.position = Vector2(160, 96)
	menu_col.size = Vector2(960, 594)
	menu_col.add_theme_constant_override("separation", 14)
	_home_root.add_child(menu_col)

	var main_specs := [
		{"k": "cg", "tab": 0, "en": "Photograph"},
		{"k": "chara", "tab": 1, "en": "Stands Character"},
		{"k": "bgm", "tab": 2, "en": "Background Music"},
		{"k": "hsc", "tab": 3, "en": "Memory"},
		{"k": "tips", "tab": 4, "en": "Tips"},
	]
	for sp in main_specs:
		var btn := Button.new()
		btn.name = "ChronicleBtn_%s" % sp["k"]
		btn.custom_minimum_size = Vector2(960, 82)
		btn.size_flags_vertical = Control.SIZE_EXPAND_FILL
		btn.add_theme_font_size_override("font_size", 28)
		btn.add_theme_color_override("font_color", Color(0.98, 0.88, 0.56))
		btn.add_theme_stylebox_override(
			"normal",
			UiTheme.make_panel_box(Color(0.09, 0.05, 0.14, 0.94), Color(0.78, 0.60, 0.34, 0.90), 8, 10)
		)
		btn.add_theme_stylebox_override(
			"hover",
			UiTheme.make_panel_box(Color(0.32, 0.08, 0.62, 0.97), Color(1.0, 0.88, 0.50, 1.0), 8, 10)
		)
		var target_tab: int = sp["tab"]
		btn.pressed.connect(func():
			_view_mode = "sub"
			_tab = target_tab
			_rebuild()
		)
		menu_col.add_child(btn)
		_home_btns[sp["k"]] = btn

	var foot_row := HBoxContainer.new()
	foot_row.add_theme_constant_override("separation", 24)
	menu_col.add_child(foot_row)

	var reset_btn := Button.new()
	reset_btn.name = "ChronicleResetBtn"
	reset_btn.custom_minimum_size = Vector2(460, 78)
	reset_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	reset_btn.add_theme_font_size_override("font_size", 26)
	reset_btn.add_theme_color_override("font_color", Color(1.0, 0.72, 0.62))
	reset_btn.pressed.connect(func(): _ask_confirm("reset"))
	foot_row.add_child(reset_btn)
	_home_btns["reset"] = reset_btn

	var full_btn := Button.new()
	full_btn.name = "GalleryFullOpenBtn"
	full_btn.custom_minimum_size = Vector2(460, 78)
	full_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	full_btn.add_theme_font_size_override("font_size", 26)
	full_btn.add_theme_color_override("font_color", Color(1.0, 0.90, 0.50))
	full_btn.pressed.connect(func(): _ask_confirm("full_open"))
	foot_row.add_child(full_btn)
	_home_btns["full_open"] = full_btn

	# === 视图 2：五大子界面（Photograph / Stands / BGM / Memory / Tips） ===
	_sub_root = PanelContainer.new()
	_sub_root.name = "ChronicleSubPanel"
	_sub_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_sub_root.offset_left = 26
	_sub_root.offset_top = 18
	_sub_root.offset_right = -26
	_sub_root.offset_bottom = -18
	add_child(_sub_root)

	var vbox := VBoxContainer.new()
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vbox.add_theme_constant_override("separation", 8)
	_sub_root.add_child(vbox)

	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 10)
	vbox.add_child(top)

	_title_lbl = Label.new()
	_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_lbl.add_theme_font_size_override("font_size", 24)
	_title_lbl.add_theme_color_override("font_color", Color(0.98, 0.85, 0.56))
	top.add_child(_title_lbl)

	_sub_home_btn = Button.new()
	_sub_home_btn.name = "ChronicleHomeBtn"
	_sub_home_btn.text = "年代记目录"
	_sub_home_btn.custom_minimum_size = Vector2(140, 46)
	_sub_home_btn.pressed.connect(func():
		_view_mode = "home"
		_rebuild()
	)
	top.add_child(_sub_home_btn)

	_sub_close_btn = Button.new()
	_sub_close_btn.name = "GalleryCloseBtn"
	_sub_close_btn.text = "返回标题"
	_sub_close_btn.custom_minimum_size = Vector2(118, 46)
	_sub_close_btn.pressed.connect(close_modal)
	top.add_child(_sub_close_btn)

	# 5 个快捷子页签
	var tabs := HBoxContainer.new()
	tabs.add_theme_constant_override("separation", 8)
	vbox.add_child(tabs)
	for i in range(5):
		var b := Button.new()
		b.name = "ChronicleTab_%d" % i
		b.custom_minimum_size = Vector2(140, 46)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var local_i := i
		b.pressed.connect(func():
			_tab = local_i
			_rebuild()
		)
		tabs.add_child(b)
		_tab_btns.append(b)

	_body_host = Control.new()
	_body_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_body_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.add_child(_body_host)

	# === CG 全屏查看层（点击画面连续切换本组差分，看完最后一张自动返回列表） ===
	_cg_fullscreen = Control.new()
	_cg_fullscreen.name = "CgFullscreenOverlay"
	_cg_fullscreen.visible = false
	_cg_fullscreen.mouse_filter = Control.MOUSE_FILTER_STOP
	_cg_fullscreen.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_cg_fullscreen)

	var fs_bg := ColorRect.new()
	fs_bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	fs_bg.color = Color(0, 0, 0, 0.96)
	fs_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_cg_fullscreen.add_child(fs_bg)

	_cg_full_rect = TextureRect.new()
	_cg_full_rect.name = "CgFullscreenImage"
	_cg_full_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_cg_full_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_cg_full_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_cg_full_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_cg_fullscreen.add_child(_cg_full_rect)

	_cg_tap_layer = Control.new()
	_cg_tap_layer.name = "CgFullscreenTapLayer"
	_cg_tap_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_cg_tap_layer.mouse_filter = Control.MOUSE_FILTER_STOP
	_cg_tap_layer.gui_input.connect(_on_cg_fullscreen_tap_input)
	_cg_fullscreen.add_child(_cg_tap_layer)

	_cg_full_bar = HBoxContainer.new()
	_cg_full_bar.name = "CgFullscreenBar"
	_cg_full_bar.position = Vector2(20, 14)
	_cg_full_bar.size = Vector2(1240, 52)
	_cg_full_bar.add_theme_constant_override("separation", 8)
	_cg_fullscreen.add_child(_cg_full_bar)

	_cg_full_info = Label.new()
	_cg_full_info.name = "CgFullscreenInfo"
	_cg_full_info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_cg_full_info.add_theme_font_size_override("font_size", 19)
	_cg_full_info.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
	_cg_full_info.add_theme_constant_override("outline_size", 4)
	_cg_full_bar.add_child(_cg_full_info)

	for spec in [
		{"name": "CgFsPrevBtn", "txt": "上一张", "w": 106, "cb": Callable(self, "_step_cg_in_group").bind(-1)},
		{"name": "CgFsNextBtn", "txt": "下一张", "w": 106, "cb": Callable(self, "_step_cg_in_group").bind(1)},
		{"name": "CgFsPubicBtn", "txt": "切陰毛", "w": 102, "cb": Callable(self, "_on_cg_fullscreen_toggle_pubic")},
		{"name": "CgFsHideBarBtn", "txt": "隐藏栏", "w": 102, "cb": Callable(self, "_toggle_cg_fullscreen_bar").bind(true)},
		{"name": "CgFsCloseBtn", "txt": "退出大图", "w": 116, "cb": Callable(self, "_on_cg_fullscreen_close")},
	]:
		var btn := Button.new()
		btn.name = spec["name"]
		btn.text = spec["txt"]
		btn.custom_minimum_size = Vector2(spec["w"], 46)
		btn.pressed.connect(spec["cb"])
		_cg_full_bar.add_child(btn)

	_cg_full_show_bar_btn = Button.new()
	_cg_full_show_bar_btn.name = "CgFsShowBarBtn"
	_cg_full_show_bar_btn.text = "显示栏"
	_cg_full_show_bar_btn.position = Vector2(1152, 14)
	_cg_full_show_bar_btn.size = Vector2(108, 44)
	_cg_full_show_bar_btn.modulate = Color(1, 1, 1, 0.72)
	_cg_full_show_bar_btn.visible = false
	_cg_full_show_bar_btn.pressed.connect(_toggle_cg_fullscreen_bar.bind(false))
	_cg_fullscreen.add_child(_cg_full_show_bar_btn)

	# === Reset / Full Open 二次确认弹窗 ===
	_confirm_overlay = Control.new()
	_confirm_overlay.name = "ChronicleConfirmOverlay"
	_confirm_overlay.visible = false
	_confirm_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	_confirm_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_confirm_overlay)

	var cdim := ColorRect.new()
	cdim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	cdim.color = Color(0.0, 0.0, 0.0, 0.65)
	_confirm_overlay.add_child(cdim)

	var ccenter := CenterContainer.new()
	ccenter.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_confirm_overlay.add_child(ccenter)

	var cpanel := PanelContainer.new()
	cpanel.custom_minimum_size = Vector2(560, 220)
	cpanel.add_theme_stylebox_override(
		"panel",
		UiTheme.make_panel_box(Color(0.11, 0.06, 0.15, 0.98), Color(0.92, 0.72, 0.36, 1.0), 12, 22)
	)
	ccenter.add_child(cpanel)

	var cv := VBoxContainer.new()
	cv.add_theme_constant_override("separation", 20)
	cpanel.add_child(cv)

	_confirm_msg = Label.new()
	_confirm_msg.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_confirm_msg.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_confirm_msg.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_confirm_msg.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_confirm_msg.add_theme_font_size_override("font_size", 21)
	cv.add_child(_confirm_msg)

	var ch := HBoxContainer.new()
	ch.alignment = BoxContainer.ALIGNMENT_CENTER
	ch.add_theme_constant_override("separation", 24)
	cv.add_child(ch)

	_confirm_ok_btn = Button.new()
	_confirm_ok_btn.name = "ChronicleConfirmOkBtn"
	_confirm_ok_btn.custom_minimum_size = Vector2(160, 52)
	_confirm_ok_btn.pressed.connect(_execute_confirm)
	ch.add_child(_confirm_ok_btn)

	_confirm_cancel_btn = Button.new()
	_confirm_cancel_btn.name = "ChronicleConfirmCancelBtn"
	_confirm_cancel_btn.custom_minimum_size = Vector2(160, 52)
	_confirm_cancel_btn.pressed.connect(func():
		_confirm_overlay.visible = false
		_pending_confirm_action = ""
	)
	ch.add_child(_confirm_cancel_btn)

func _ask_confirm(action: String) -> void:
	var lang := str(_state.get("language", "cn"))
	_pending_confirm_action = action
	if action == "full_open":
		_confirm_msg.text = UiTheme.tr_text(
			lang,
			"确认执行 Full Open 一键解锁全部 2,510 张 CG 与 147 个 H 回想吗？",
			"[Full Open] すべてのCG・回想登録を解放しますか？"
		)
	else:
		_confirm_msg.text = UiTheme.tr_text(
			lang,
			"确认执行 Reset 清空全部已解锁的 CG 与 H 回想记录吗？",
			"[Reset] 解放したCG・回想の登録状況をクリアしますか？"
		)
	_confirm_ok_btn.text = UiTheme.tr_text(lang, "确认执行", "はい")
	_confirm_cancel_btn.text = UiTheme.tr_text(lang, "取消", "いいえ")
	_confirm_overlay.visible = true

func _execute_confirm() -> void:
	var act := _pending_confirm_action
	_pending_confirm_action = ""
	_confirm_overlay.visible = false
	if _engine == null:
		return
	if act == "full_open":
		_engine.call("set_full_open", true)
		config_mutated.emit()
	elif act == "reset":
		_engine.call("reset_gallery_unlocks")
		config_mutated.emit()

func _on_cg_fullscreen_toggle_pubic() -> void:
	if _engine != null:
		var cur := bool(_state.get("config", {}).get("pubic_hair_hidden", false))
		_engine.call("set_pubic_hair_hidden", not cur)
		config_mutated.emit()

func _on_cg_fullscreen_close() -> void:
	_cg_fullscreen.visible = false
	_cg_full_bar_hidden = false
	if _cg_full_bar != null:
		_cg_full_bar.visible = true
	if _cg_full_show_bar_btn != null:
		_cg_full_show_bar_btn.visible = false

func _toggle_cg_fullscreen_bar(hide_bar: bool) -> void:
	_cg_full_bar_hidden = hide_bar
	if _cg_full_bar != null:
		_cg_full_bar.visible = not hide_bar
	if _cg_full_show_bar_btn != null:
		_cg_full_show_bar_btn.visible = hide_bar

func _on_cg_fullscreen_tap_input(event: InputEvent) -> void:
	if not _cg_fullscreen.visible:
		return
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_LEFT:
			get_viewport().set_input_as_handled()
			_advance_cg_in_group()
		elif event.button_index == MOUSE_BUTTON_RIGHT:
			get_viewport().set_input_as_handled()
			_on_cg_fullscreen_close()

func _input(event: InputEvent) -> void:
	if not visible or _cg_fullscreen == null or not _cg_fullscreen.visible:
		return
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode in [KEY_RIGHT, KEY_SPACE, KEY_ENTER, KEY_KP_ENTER]:
			get_viewport().set_input_as_handled()
			_advance_cg_in_group()
		elif event.keycode == KEY_LEFT:
			get_viewport().set_input_as_handled()
			_step_cg_in_group(-1)

func _chara_display_name(lang: String, code: String) -> String:
	match code.to_upper():
		"ALL": return UiTheme.tr_text(lang, "全部", "全て")
		"C01": return UiTheme.tr_text(lang, "蒂娜", "ティナ")
		"C02": return UiTheme.tr_text(lang, "柯蕾特", "コレット")
		"C03": return UiTheme.tr_text(lang, "润", "ジュン")
		"C04": return UiTheme.tr_text(lang, "唯", "ユイ")
		"C05": return UiTheme.tr_text(lang, "伊予", "イヨ")
		"ETC": return UiTheme.tr_text(lang, "其他", "その他")
		_: return code

func _rebuild() -> void:
	var lang := str(_state.get("language", "cn"))
	var full_open := bool(_state.get("config", {}).get("full_open", false))
	var is_home := (_view_mode == "home")
	_home_root.visible = is_home
	_sub_root.visible = not is_home

	# 刷新年代记主菜单文案
	_home_desc_lbl.text = UiTheme.tr_text(
		lang,
		"[Full Open] 无视当前游戏进度一键开放全部 CG 与回想。\n[Reset] 清空已解放的 CG 与回想登录状态。",
		"[Full Open]ボタンでゲームの進行状況に関わらずCGや回想の登録をすべて解放することができます。\n[Reset]ボタンで解放した登録状況をクリアすることができます。"
	)
	_home_back_btn.text = UiTheme.tr_text(lang, "返回 (Back)", "Back")
	_home_btns["cg"].text = UiTheme.tr_text(lang, "Photograph  —  CG 鉴赏 (100 组 / 2,510 差分)", "Photograph  —  CG 鑑賞 (100組 / 2,510枚)")
	_home_btns["chara"].text = UiTheme.tr_text(lang, "Stands Character  —  立绘鉴赏", "Stands Character  —  立ち絵鑑賞")
	_home_btns["bgm"].text = UiTheme.tr_text(lang, "Background Music  —  音乐室 (9曲含特典)", "Background Music  —  音楽室 (9曲+特典)")
	_home_btns["hsc"].text = UiTheme.tr_text(lang, "Memory  —  H 回想室 (147)", "Memory  —  H 回想 (147)")
	_home_btns["tips"].text = UiTheme.tr_text(lang, "Tips  —  原版图文说明 / 用语指南", "Tips  —  解説・Tips")
	_home_btns["reset"].text = UiTheme.tr_text(lang, "Reset (重置解锁记录)", "Reset (登録クリア)")
	_home_btns["full_open"].text = UiTheme.tr_text(
		lang,
		"Full Open (已全解锁)" if full_open else "Full Open (一键全解锁)",
		"Full Open (開放済み)" if full_open else "Full Open (全開放)"
	)

	if is_home:
		return

	# 刷新子界面
	_title_lbl.text = UiTheme.tr_text(
		lang,
		"年代記 - CHRONICLE - %s" % ("(Full Open)" if full_open else ""),
		"年代記 - CHRONICLE - %s" % ("(全開放)" if full_open else "")
	)
	_sub_home_btn.text = UiTheme.tr_text(lang, "年代记目录", "年代記へ")
	_sub_close_btn.text = UiTheme.tr_text(lang, "返回标题", "タイトルへ")

	var names := [
		UiTheme.tr_text(lang, "Photograph (CG)", "Photograph"),
		UiTheme.tr_text(lang, "Stands (立绘)", "Stands"),
		UiTheme.tr_text(lang, "Music (音乐)", "Music"),
		UiTheme.tr_text(lang, "Memory (回想)", "Memory"),
		UiTheme.tr_text(lang, "Tips (说明)", "Tips"),
	]
	for i in range(5):
		_tab_btns[i].text = names[i]
		_tab_btns[i].modulate = Color(1.0, 0.86, 0.48) if i == _tab else Color.WHITE

	for c in _body_host.get_children():
		_body_host.remove_child(c)
		c.queue_free()

	match _tab:
		0: _build_cg_tab(lang)
		1: _build_chara_tab(lang)
		2: _build_music_tab(lang)
		3: _build_hsc_tab(lang)
		4: _build_tips_tab(lang)

func _build_cg_tab(lang: String) -> void:
	var vbox := VBoxContainer.new()
	vbox.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vbox.add_theme_constant_override("separation", 6)
	_body_host.add_child(vbox)

	var page_size := 12
	var raw := str(_engine.call("get_hcg_groups_page_json", _cg_chara, _cg_page, page_size)) if _engine != null else "{}"
	var data: Dictionary = JSON.parse_string(raw) if raw.begins_with("{") else {}
	var total_groups := int(data.get("total_groups", 0))
	var total_cgs := int(data.get("total_cgs", 0))
	var unlocked_cgs := int(data.get("unlocked_cgs", 0))
	var all_groups_count := int(data.get("all_groups_count", total_groups))
	var chara_counts: Array = data.get("chara_counts", [])
	var groups: Array = data.get("groups", [])
	var max_page := maxi(0, (total_groups - 1) / page_size)
	if _cg_page > max_page:
		_cg_page = max_page
		raw = str(_engine.call("get_hcg_groups_page_json", _cg_chara, _cg_page, page_size)) if _engine != null else "{}"
		data = JSON.parse_string(raw) if raw.begins_with("{") else {}
		groups = data.get("groups", [])

	# 角色快捷筛选条（选角色后仅 1~2 页，找 CG 一秒定位）
	var filter_row := HBoxContainer.new()
	filter_row.name = "CgCharaFilterBar"
	filter_row.add_theme_constant_override("separation", 6)
	vbox.add_child(filter_row)

	var filter_entries: Array = [{"chara": "ALL", "count": all_groups_count}]
	for cc in chara_counts:
		if cc is Dictionary:
			filter_entries.append({
				"chara": str(cc.get("chara", "")),
				"count": int(cc.get("group_count", 0)),
			})
	for fe in filter_entries:
		var code := str(fe["chara"])
		var cnt := int(fe["count"])
		var fb := Button.new()
		fb.name = "CgFilterBtn_%s" % code
		fb.text = "%s (%d)" % [_chara_display_name(lang, code), cnt]
		fb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		fb.custom_minimum_size = Vector2(96, 38)
		fb.add_theme_font_size_override("font_size", 15)
		fb.modulate = Color(1.0, 0.86, 0.45) if _cg_chara == code else Color(0.88, 0.88, 0.92)
		var target_code := code
		fb.pressed.connect(func():
			if _cg_chara != target_code:
				_cg_chara = target_code
				_cg_page = 0
				_rebuild()
		)
		filter_row.add_child(fb)

	var nav := HBoxContainer.new()
	nav.add_theme_constant_override("separation", 10)
	vbox.add_child(nav)

	var prev_btn := Button.new()
	prev_btn.name = "CgPrevPageBtn"
	prev_btn.text = UiTheme.tr_text(lang, "上一页", "前へ")
	prev_btn.custom_minimum_size = Vector2(120, 42)
	prev_btn.disabled = _cg_page <= 0
	prev_btn.pressed.connect(func():
		_cg_page = maxi(0, _cg_page - 1)
		_rebuild()
	)
	nav.add_child(prev_btn)

	var p_lbl := Label.new()
	p_lbl.name = "CgPageSummaryLbl"
	p_lbl.text = UiTheme.tr_text(
		lang,
		"第 %d / %d 页  ·  %d 组 CG（点击入内连看组内差分 · 已收集 %d/%d 张）" % [_cg_page + 1, max_page + 1, total_groups, unlocked_cgs, total_cgs],
		"Page %d / %d  ·  %d 組（タップで差分切替 · 解放 %d/%d 枚）" % [_cg_page + 1, max_page + 1, total_groups, unlocked_cgs, total_cgs]
	)
	p_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	p_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	nav.add_child(p_lbl)

	var next_btn := Button.new()
	next_btn.name = "CgNextPageBtn"
	next_btn.text = UiTheme.tr_text(lang, "下一页", "次へ")
	next_btn.custom_minimum_size = Vector2(120, 42)
	next_btn.disabled = _cg_page >= max_page
	next_btn.pressed.connect(func():
		_cg_page = mini(max_page, _cg_page + 1)
		_rebuild()
	)
	nav.add_child(next_btn)

	var pubic_hidden := bool(_state.get("config", {}).get("pubic_hair_hidden", false))
	var pubic_btn := Button.new()
	pubic_btn.name = "CgGridPubicBtn"
	pubic_btn.text = UiTheme.tr_text(lang, "陰毛: 无" if pubic_hidden else "陰毛: 有", "陰毛: 無" if pubic_hidden else "陰毛: 有")
	pubic_btn.custom_minimum_size = Vector2(128, 42)
	pubic_btn.pressed.connect(func():
		if _engine != null:
			_engine.call("set_pubic_hair_hidden", not pubic_hidden)
			config_mutated.emit()
	)
	nav.add_child(pubic_btn)

	var grid := GridContainer.new()
	grid.name = "CgGroupGrid"
	grid.columns = 4
	grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 10)
	grid.add_theme_constant_override("v_separation", 8)
	vbox.add_child(grid)

	for i in range(groups.size()):
		var grp: Dictionary = groups[i]
		var grp_id := str(grp.get("id", ""))
		var grp_idx := int(grp.get("index", 0))
		var cover_id := str(grp.get("cover_id", ""))
		var unlocked := bool(grp.get("unlocked", false))
		var unlocked_cnt := int(grp.get("unlocked_count", 0))
		var total_cnt := int(grp.get("total_count", 0))

		var btn := Button.new()
		btn.name = "CgGroupCard_%d" % i
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.size_flags_vertical = Control.SIZE_EXPAND_FILL
		btn.custom_minimum_size = Vector2(260, 134)
		btn.clip_text = true

		if unlocked and _engine != null:
			var thumb: Variant = _engine.call("render_hcg_thumb_texture", cover_id, 240, 135)
			if thumb is Texture2D:
				btn.icon = thumb
				btn.expand_icon = true
				btn.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
			btn.text = ""
			btn.tooltip_text = "%s (%d/%d)" % [grp_id, unlocked_cnt, total_cnt]

			# 左上角组序号标 + 右下角组内差分张数角标（不阻挡按钮点击）
			var idx_badge := Label.new()
			idx_badge.text = " #%03d " % [grp_idx + 1]
			idx_badge.position = Vector2(6, 5)
			idx_badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
			idx_badge.add_theme_font_size_override("font_size", 14)
			idx_badge.add_theme_color_override("font_color", Color(0.98, 0.90, 0.62))
			idx_badge.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
			idx_badge.add_theme_constant_override("outline_size", 4)
			btn.add_child(idx_badge)

			var cnt_badge := PanelContainer.new()
			cnt_badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
			cnt_badge.set_anchors_preset(Control.PRESET_BOTTOM_RIGHT)
			cnt_badge.grow_horizontal = Control.GROW_DIRECTION_BEGIN
			cnt_badge.grow_vertical = Control.GROW_DIRECTION_BEGIN
			cnt_badge.offset_right = -6
			cnt_badge.offset_bottom = -6
			cnt_badge.add_theme_stylebox_override(
				"panel",
				UiTheme.make_panel_box(Color(0.06, 0.02, 0.10, 0.86), Color(0.88, 0.68, 0.36, 0.92), 6, 4)
			)
			var cnt_lbl := Label.new()
			cnt_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
			if unlocked_cnt >= total_cnt:
				cnt_lbl.text = UiTheme.tr_text(lang, "%d 张" % total_cnt, "%d 枚" % total_cnt)
			else:
				cnt_lbl.text = "%d / %d" % [unlocked_cnt, total_cnt]
			cnt_lbl.add_theme_font_size_override("font_size", 14)
			cnt_lbl.add_theme_color_override("font_color", Color(1.0, 0.92, 0.64))
			cnt_badge.add_child(cnt_lbl)
			btn.add_child(cnt_badge)

			var local_grp: Dictionary = grp
			btn.pressed.connect(func(): _open_cg_group(local_grp))
		else:
			btn.text = "#%03d\n[%s]" % [grp_idx + 1, UiTheme.tr_text(lang, "未解锁", "未開放")]
			btn.disabled = true
		grid.add_child(btn)

func _open_cg_group(grp: Dictionary) -> void:
	if _engine == null or not bool(grp.get("unlocked", false)):
		return
	var raw_items: Array = grp.get("items", [])
	var unlocked_items: Array = []
	for it in raw_items:
		if it is Dictionary and bool(it.get("unlocked", false)):
			unlocked_items.append(it)
	if unlocked_items.is_empty():
		return
	_cg_group_meta = {
		"index": int(grp.get("index", 0)),
		"id": str(grp.get("id", "")),
		"chara": str(grp.get("chara", "")),
		"total_count": int(grp.get("total_count", unlocked_items.size())),
	}
	_cg_group_unlocked_items = unlocked_items
	_toggle_cg_fullscreen_bar(false)
	_show_cg_fullscreen(0)

func _show_cg_fullscreen(idx: int) -> void:
	if _engine == null or idx < 0 or idx >= _cg_group_unlocked_items.size():
		return
	var it: Dictionary = _cg_group_unlocked_items[idx]
	_cg_full_idx = idx
	var cg_id := str(it.get("id", ""))
	_engine.call("update_preview_texture", cg_id, "")
	var tex: Variant = _engine.call("get_preview_texture")
	if tex is Texture2D:
		_cg_full_rect.texture = tex
	var lang := str(_state.get("language", "cn"))
	var pubic_hidden := bool(_state.get("config", {}).get("pubic_hair_hidden", false))
	var grp_num := int(_cg_group_meta.get("index", 0)) + 1
	var grp_id := str(_cg_group_meta.get("id", ""))
	var n := _cg_group_unlocked_items.size()
	var is_last := (idx >= n - 1)
	var hint := UiTheme.tr_text(
		lang,
		"点击画面返回列表" if is_last else "点击画面看下一张",
		"タップで一覧へ" if is_last else "タップで次へ"
	)
	_cg_full_info.text = "#%03d %s  (%d / %d)  · %s  [陰毛:%s]" % [
		grp_num,
		grp_id,
		idx + 1,
		n,
		hint,
		UiTheme.tr_text(lang, "无" if pubic_hidden else "有", "無" if pubic_hidden else "有"),
	]
	_cg_fullscreen.visible = true

## 点击画面顺序看本组差分：到本组最后一张时再点一下自动退出回到 CG 列表。
func _advance_cg_in_group() -> void:
	var n := _cg_group_unlocked_items.size()
	if n == 0:
		_on_cg_fullscreen_close()
		return
	if _cg_full_idx + 1 < n:
		_show_cg_fullscreen(_cg_full_idx + 1)
	else:
		_on_cg_fullscreen_close()

## 顶部「上一张 / 下一张」按钮在当前组内循环切换差分，方便反复对照回看。
func _step_cg_in_group(delta: int) -> void:
	var n := _cg_group_unlocked_items.size()
	if n == 0:
		return
	var next_idx := posmod(_cg_full_idx + delta, n)
	_show_cg_fullscreen(next_idx)

func _build_hsc_tab(lang: String) -> void:
	var vbox := VBoxContainer.new()
	vbox.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vbox.add_theme_constant_override("separation", 8)
	_body_host.add_child(vbox)

	var page_size := 15
	var raw := str(_engine.call("get_hsc_page_json", _hsc_page, page_size)) if _engine != null else "{}"
	var data: Dictionary = JSON.parse_string(raw) if raw.begins_with("{") else {}
	var total := int(data.get("total", 0))
	var items: Array = data.get("items", [])
	var max_page := maxi(0, (total - 1) / page_size)

	var nav := HBoxContainer.new()
	nav.add_theme_constant_override("separation", 10)
	vbox.add_child(nav)

	var prev_btn := Button.new()
	prev_btn.text = UiTheme.tr_text(lang, "上一页", "前へ")
	prev_btn.custom_minimum_size = Vector2(120, 46)
	prev_btn.disabled = _hsc_page <= 0
	prev_btn.pressed.connect(func():
		_hsc_page = maxi(0, _hsc_page - 1)
		_rebuild()
	)
	nav.add_child(prev_btn)

	var p_lbl := Label.new()
	p_lbl.text = "Memory H 回想室 Page %d / %d  (%d Scenes)" % [_hsc_page + 1, max_page + 1, total]
	p_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	p_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	nav.add_child(p_lbl)

	var next_btn := Button.new()
	next_btn.text = UiTheme.tr_text(lang, "下一页", "次へ")
	next_btn.custom_minimum_size = Vector2(120, 46)
	next_btn.disabled = _hsc_page >= max_page
	next_btn.pressed.connect(func():
		_hsc_page = mini(max_page, _hsc_page + 1)
		_rebuild()
	)
	nav.add_child(next_btn)

	var grid := GridContainer.new()
	grid.columns = 3
	grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 10)
	grid.add_theme_constant_override("v_separation", 10)
	vbox.add_child(grid)

	for it in items:
		var hsc_id := str(it.get("id", ""))
		var unlocked := bool(it.get("unlocked", false))
		var idx := int(it.get("index", 0)) + 1
		var btn := Button.new()
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.size_flags_vertical = Control.SIZE_EXPAND_FILL
		btn.custom_minimum_size = Vector2(320, 76)
		if unlocked:
			btn.text = "HSC #%03d  %s\n[%s]" % [idx, hsc_id, UiTheme.tr_text(lang, "点击进入回想", "回想を再生")]
			btn.pressed.connect(func():
				visible = false
				recollection_requested.emit(hsc_id)
			)
		else:
			btn.text = "HSC #%03d  [%s]" % [idx, UiTheme.tr_text(lang, "未解锁", "未開放")]
			btn.disabled = true
		grid.add_child(btn)

func _build_chara_tab(lang: String) -> void:
	var hbox := HBoxContainer.new()
	hbox.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	hbox.add_theme_constant_override("separation", 14)
	_body_host.add_child(hbox)

	var bgs: Array = _cv_catalog.get("bgs", [])
	var charas: Array = _cv_catalog.get("charas", [])

	var preview_rect := TextureRect.new()
	preview_rect.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	preview_rect.size_flags_vertical = Control.SIZE_EXPAND_FILL
	preview_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	preview_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	hbox.add_child(preview_rect)

	var ctrl := VBoxContainer.new()
	ctrl.custom_minimum_size = Vector2(360, 0)
	ctrl.add_theme_constant_override("separation", 12)
	hbox.add_child(ctrl)

	var info_lbl := Label.new()
	info_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	ctrl.add_child(info_lbl)

	var refresh_preview := func():
		if _engine == null or bgs.is_empty() or charas.is_empty():
			return
		_cv_bg_idx = posmod(_cv_bg_idx, bgs.size())
		_cv_chara_idx = posmod(_cv_chara_idx, charas.size())
		var ch: Dictionary = charas[_cv_chara_idx]
		var costumes: Array = ch.get("costumes", [])
		if costumes.is_empty():
			return
		_cv_costume_idx = posmod(_cv_costume_idx, costumes.size())
		var costume_pair: Array = costumes[_cv_costume_idx]
		var exprs: Array = costume_pair[1] if costume_pair.size() >= 2 else []
		if exprs.is_empty():
			return
		_cv_expr_idx = posmod(_cv_expr_idx, exprs.size())
		var bg_id := str(bgs[_cv_bg_idx].get("id", ""))
		var macro_key := str(exprs[_cv_expr_idx])
		_engine.call("update_preview_texture", bg_id, macro_key)
		var tex: Variant = _engine.call("get_preview_texture")
		if tex is Texture2D:
			preview_rect.texture = tex
		info_lbl.text = "%s: %s (%d/%d)\n%s: %s (%d/%d)\n%s: %s (%d/%d)\n%s: %s (%d/%d)" % [
			UiTheme.tr_text(lang, "背景", "背景"), str(bgs[_cv_bg_idx].get("label", "")), _cv_bg_idx + 1, bgs.size(),
			UiTheme.tr_text(lang, "角色", "キャラ"), str(ch.get("name", "")), _cv_chara_idx + 1, charas.size(),
			UiTheme.tr_text(lang, "服装", "衣装"), str(costume_pair[0]), _cv_costume_idx + 1, costumes.size(),
			UiTheme.tr_text(lang, "表情", "表情"), macro_key, _cv_expr_idx + 1, exprs.size(),
		]

	for row_spec in [
		{"title": UiTheme.tr_text(lang, "切换背景", "背景切替"), "prev": func(): _cv_bg_idx -= 1; refresh_preview.call(), "next": func(): _cv_bg_idx += 1; refresh_preview.call()},
		{"title": UiTheme.tr_text(lang, "切换角色", "キャラ切替"), "prev": func(): _cv_chara_idx -= 1; _cv_costume_idx = 0; _cv_expr_idx = 0; refresh_preview.call(), "next": func(): _cv_chara_idx += 1; _cv_costume_idx = 0; _cv_expr_idx = 0; refresh_preview.call()},
		{"title": UiTheme.tr_text(lang, "切换服装", "衣装切替"), "prev": func(): _cv_costume_idx -= 1; _cv_expr_idx = 0; refresh_preview.call(), "next": func(): _cv_costume_idx += 1; _cv_expr_idx = 0; refresh_preview.call()},
		{"title": UiTheme.tr_text(lang, "切换表情", "表情切替"), "prev": func(): _cv_expr_idx -= 1; refresh_preview.call(), "next": func(): _cv_expr_idx += 1; refresh_preview.call()},
	]:
		var lbl := Label.new()
		lbl.text = row_spec["title"]
		ctrl.add_child(lbl)
		var r := HBoxContainer.new()
		r.add_theme_constant_override("separation", 10)
		var pb := Button.new()
		pb.text = "◀"
		pb.custom_minimum_size = Vector2(140, 50)
		pb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		pb.pressed.connect(row_spec["prev"])
		var nb := Button.new()
		nb.text = "▶"
		nb.custom_minimum_size = Vector2(140, 50)
		nb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		nb.pressed.connect(row_spec["next"])
		r.add_child(pb)
		r.add_child(nb)
		ctrl.add_child(r)

	refresh_preview.call()

func _build_music_tab(lang: String) -> void:
	var vbox := VBoxContainer.new()
	vbox.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vbox.add_theme_constant_override("separation", 10)
	_body_host.add_child(vbox)

	var top := HBoxContainer.new()
	vbox.add_child(top)
	var now_lbl := Label.new()
	now_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	now_lbl.text = UiTheme.tr_text(lang, "点击曲目播放（收录 8 首 BGM + 第 9 首特典广播剧）", "曲を選択して再生（BGM 8曲 + 特典ドラマ収録）")
	top.add_child(now_lbl)

	var stop_btn := Button.new()
	stop_btn.text = UiTheme.tr_text(lang, "停止播放", "停止")
	stop_btn.custom_minimum_size = Vector2(130, 48)
	stop_btn.pressed.connect(func():
		bgm_stop_requested.emit()
		now_lbl.text = UiTheme.tr_text(lang, "已停止播放", "停止中")
	)
	top.add_child(stop_btn)

	var raw := str(_engine.call("get_bgm_tracks_json")) if _engine != null else "[]"
	var tracks: Variant = JSON.parse_string(raw)
	if not (tracks is Array):
		return

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vbox.add_child(scroll)

	var grid := GridContainer.new()
	grid.columns = 2
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 12)
	grid.add_theme_constant_override("v_separation", 12)
	scroll.add_child(grid)

	for t in tracks:
		if not (t is Dictionary):
			continue
		var tid := str(t.get("id", ""))
		var title := str(t.get("title", tid))
		var is_bonus := bool(t.get("is_bonus", false))
		var sr := int(t.get("sample_rate", 44100))
		var btn := Button.new()
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.custom_minimum_size = Vector2(480, 66)
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		var tag := " [特典广播剧 15m05s]" if is_bonus else " [%dHz 无缝循环]" % sr
		btn.text = "♪ %s — %s%s" % [tid, title, tag]
		btn.pressed.connect(func():
			bgm_preview_requested.emit(tid, not is_bonus)
			now_lbl.text = "%s: %s (%s)" % [UiTheme.tr_text(lang, "正在播放", "再生中"), title, tid]
		)
		grid.add_child(btn)

func _build_tips_tab(lang: String) -> void:
	var vbox := VBoxContainer.new()
	vbox.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	vbox.add_theme_constant_override("separation", 8)
	_body_host.add_child(vbox)

	if _tips_texture == null and _engine != null:
		var t: Variant = _engine.call("load_ui_texture", "a/tips")
		if t is Texture2D:
			_tips_texture = t

	if _tips_texture != null:
		var tr := TextureRect.new()
		tr.name = "ChronicleTipsTexture"
		tr.texture = _tips_texture
		tr.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tr.size_flags_vertical = Control.SIZE_EXPAND_FILL
		tr.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		tr.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		vbox.add_child(tr)
	else:
		var fallback := Label.new()
		fallback.text = UiTheme.tr_text(lang, "未能加载原版 Tips 图像 (a/tips)", "Tips 画像 (a/tips) が読み込めませんでした")
		fallback.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		fallback.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		fallback.size_flags_vertical = Control.SIZE_EXPAND_FILL
		vbox.add_child(fallback)
