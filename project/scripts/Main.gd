extends Control
## 《鉄と裸III -東方動乱 女神失墜-》Godot 4.3 无状态哑终端主控表现层（No Double State）。
## 所有剧本进度、变量、调用栈、双语文本、四大开关与 1280×720 合成帧均以 Rust `GdIronEngine` 为唯一真源。

const DEFAULT_PC_ASSETS_DIR := "U:/anti/yz/raw_games/1"

var engine: Object = null
var audio_mgr: AudioManager
var video_layer: VideoLayer
var stage_rect: TextureRect
var flash_rect: ColorRect
var hot_menu_layer: Control
var touch_layer: Control

# 标题层
var title_overlay: Control
var title_bg_rect: TextureRect
var title_btns: Dictionary = {}

# 对话框与可折叠快捷栏
var dialogue_hud: Control
var dialogue_box: PanelContainer
var dialogue_base_tex_rect: TextureRect
var dialogue_frame_tex_rect: TextureRect
var speaker_label: Label
var body_rtl: RichTextLabel
var click_wait_label: Label
var shortcut_bar: HBoxContainer
var shortcut_toggle_btn: Button
var hud_btns: Dictionary = {}
var status_pill: Label

# 选项层
var choice_layer: Control
var choice_vbox: VBoxContainer

# 模态层（统一互斥收口）
var modal_layer: Control
var save_load_modal: SaveLoadModal
var settings_modal: SettingsModal
var backlog_modal: BacklogModal
var gallery_modal: GalleryModal

# 纯表现层交互状态（不含任何业务状态）
var _latest_state: Dictionary = {}
var _ui_hidden: bool = false
var _shortcut_expanded: bool = true
var _auto_mode: bool = false
var _skip_mode: bool = false
var _typewriter_chars: float = 0.0
var _typewriter_total: int = 0
var _auto_acc: float = 0.0
var _skip_acc: float = 0.0
var _wait_ms_remaining: float = 0.0
var _shake_time: float = 0.0
var _shake_intensity: float = 0.0
var _applied_font_style: int = 0
var _in_choice_state: bool = false
var _pre_choice_auto: bool = false
var _pre_choice_skip: bool = false
var _last_window_opacity: float = -1.0
var _last_autosave_key: String = ""
var _status_toast: String = ""
var _missing_assets_overlay: Control = null

# 移动端多指/滑动/长按手势状态
var _touch_points: Dictionary = {}
var _drag_start_pos: Vector2 = Vector2.ZERO
var _touch_press_time: float = 0.0
var _long_press_skip_active: bool = false
var _gesture_consumed: bool = false

# 自动化验收可观测事件计数（只读探针）
var emitted_event_count: int = 0
var last_emitted_events: Array[Dictionary] = []

func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	theme = UiTheme.build_theme(0)

	_build_scene_layers()
	if not _mount_rust_engine():
		return

	_load_persisted_global_config()
	_apply_cli_launch_args()

func _build_scene_layers() -> void:
	# 1. 背景底色
	var bg_black := ColorRect.new()
	bg_black.name = "BackBlack"
	bg_black.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg_black.color = Color.BLACK
	bg_black.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg_black)

	# 2. 跨平台视频层（位于舞台之下，视频激活时舞台背景透明，实现视频+叠字/断面叠加）
	video_layer = VideoLayer.new()
	video_layer.name = "VideoLayer"
	add_child(video_layer)

	# 3. 固定单张 1280×720 舞台纹理（由 Rust ImageTexture::update 原地刷新，严禁动态 add_child 立绘）
	stage_rect = TextureRect.new()
	stage_rect.name = "StageTextureRect"
	stage_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	stage_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	stage_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	stage_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(stage_rect)

	# 4. 屏幕闪烁层
	flash_rect = ColorRect.new()
	flash_rect.name = "EffectFlashRect"
	flash_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	flash_rect.color = Color(1, 1, 1, 0)
	flash_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(flash_rect)

	# 5. 舞台触控手势层（位于对话框/选项/模态层之下，对话框与底栏非按钮区全部 IGNORE 透传至此）
	touch_layer = Control.new()
	touch_layer.name = "TouchInputLayer"
	touch_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	touch_layer.mouse_filter = Control.MOUSE_FILTER_STOP
	touch_layer.gui_input.connect(_on_stage_gui_input)
	add_child(touch_layer)

	# 6. 原版 HotMenu 热区层
	hot_menu_layer = Control.new()
	hot_menu_layer.name = "HotMenuLayer"
	hot_menu_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	hot_menu_layer.visible = false
	hot_menu_layer.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(hot_menu_layer)

	# 7. 原版风对话框 + 折叠式底部快捷栏
	_build_dialogue_hud()

	# 8. 剧情分支选项层（位于 HUD 之上，互斥防误触）
	choice_layer = Control.new()
	choice_layer.name = "ChoiceLayer"
	choice_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	choice_layer.visible = false
	choice_layer.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(choice_layer)

	var ch_dim := ColorRect.new()
	ch_dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ch_dim.color = Color(0.02, 0.01, 0.04, 0.42)
	ch_dim.mouse_filter = Control.MOUSE_FILTER_STOP
	choice_layer.add_child(ch_dim)

	var ch_center := CenterContainer.new()
	ch_center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	ch_center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	choice_layer.add_child(ch_center)

	choice_vbox = VBoxContainer.new()
	choice_vbox.name = "ChoiceVBox"
	choice_vbox.add_theme_constant_override("separation", 16)
	ch_center.add_child(choice_vbox)

	# 9. 原版风标题覆盖层
	_build_title_overlay()

	# 10. 模态弹窗统一收口层
	modal_layer = Control.new()
	modal_layer.name = "ModalLayer"
	modal_layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	modal_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(modal_layer)

	save_load_modal = SaveLoadModal.new()
	save_load_modal.name = "SaveLoadModal"
	save_load_modal.closed.connect(_on_modal_closed)
	save_load_modal.slot_loaded.connect(_on_slot_loaded)
	modal_layer.add_child(save_load_modal)

	settings_modal = SettingsModal.new()
	settings_modal.name = "SettingsModal"
	settings_modal.closed.connect(_on_modal_closed)
	settings_modal.config_mutated.connect(_persist_global_config)
	modal_layer.add_child(settings_modal)

	backlog_modal = BacklogModal.new()
	backlog_modal.name = "BacklogModal"
	backlog_modal.closed.connect(_on_modal_closed)
	backlog_modal.replay_voice_requested.connect(func(vid: String): audio_mgr.play_voice(vid))
	modal_layer.add_child(backlog_modal)

	gallery_modal = GalleryModal.new()
	gallery_modal.name = "GalleryModal"
	gallery_modal.closed.connect(_on_modal_closed)
	gallery_modal.recollection_requested.connect(_on_recollection_requested)
	gallery_modal.bgm_preview_requested.connect(func(tid: String, lp: bool): audio_mgr.play_bgm(tid, 150, lp))
	gallery_modal.bgm_stop_requested.connect(func(): audio_mgr.stop_bgm())
	gallery_modal.config_mutated.connect(_persist_global_config)
	modal_layer.add_child(gallery_modal)

	# 11. 音频管理器
	audio_mgr = AudioManager.new()
	audio_mgr.name = "AudioManager"
	add_child(audio_mgr)

func _build_dialogue_hud() -> void:
	dialogue_hud = Control.new()
	dialogue_hud.name = "DialogueHud"
	dialogue_hud.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dialogue_hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(dialogue_hud)

	# 顶部状态胶囊（显示 Auto/Skip/回想返回 提示）
	var top_bar := HBoxContainer.new()
	top_bar.position = Vector2(18, 14)
	top_bar.size = Vector2(1244, 48)
	top_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dialogue_hud.add_child(top_bar)

	status_pill = Label.new()
	status_pill.name = "StatusPill"
	status_pill.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status_pill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	status_pill.add_theme_font_size_override("font_size", 16)
	status_pill.add_theme_color_override("font_color", Color(1.0, 0.90, 0.58))
	status_pill.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
	status_pill.add_theme_constant_override("outline_size", 4)
	top_bar.add_child(status_pill)

	var exit_rec_btn := Button.new()
	exit_rec_btn.name = "ExitRecollectionBtn"
	exit_rec_btn.text = "返回回想室"
	exit_rec_btn.custom_minimum_size = Vector2(140, 46)
	exit_rec_btn.visible = false
	exit_rec_btn.pressed.connect(_exit_recollection_to_gallery)
	top_bar.add_child(exit_rec_btn)
	hud_btns["exit_rec"] = exit_rec_btn

	# 原版风对话框容器（严格 MOUSE_FILTER_IGNORE，确保点击字幕及下方任意非按钮区 100% 穿透翻页）
	dialogue_box = PanelContainer.new()
	dialogue_box.name = "DialogueBox"
	dialogue_box.position = Vector2(20, 480)
	dialogue_box.size = Vector2(1240, 178)
	dialogue_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dialogue_box.add_theme_stylebox_override(
		"panel",
		UiTheme.make_panel_box(Color(0.06, 0.04, 0.08, 0.85), Color(0.76, 0.56, 0.30, 0.92), 10, 0)
	)
	dialogue_hud.add_child(dialogue_box)

	var dlg_inner := Control.new()
	dlg_inner.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dlg_inner.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dialogue_box.add_child(dlg_inner)

	# 原版 sys_window_base (1062/1244 ≈ 0.854) 严格覆盖左侧黑色正文区，绝不拉伸压右侧按钮列
	dialogue_base_tex_rect = TextureRect.new()
	dialogue_base_tex_rect.anchor_left = 0.0
	dialogue_base_tex_rect.anchor_top = 0.0
	dialogue_base_tex_rect.anchor_right = 0.854
	dialogue_base_tex_rect.anchor_bottom = 1.0
	dialogue_base_tex_rect.offset_left = 2
	dialogue_base_tex_rect.offset_top = 2
	dialogue_base_tex_rect.offset_right = 0
	dialogue_base_tex_rect.offset_bottom = -2
	dialogue_base_tex_rect.modulate = Color(1, 1, 1, 0.42)
	dialogue_base_tex_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	dialogue_base_tex_rect.stretch_mode = TextureRect.STRETCH_SCALE
	dialogue_base_tex_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dlg_inner.add_child(dialogue_base_tex_rect)

	dialogue_frame_tex_rect = TextureRect.new()
	dialogue_frame_tex_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dialogue_frame_tex_rect.modulate = Color(1, 1, 1, 0.60)
	dialogue_frame_tex_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	dialogue_frame_tex_rect.stretch_mode = TextureRect.STRETCH_SCALE
	dialogue_frame_tex_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dlg_inner.add_child(dialogue_frame_tex_rect)

	# 精确对齐原版黑色正文框安全边界（右侧留 204px 彻底避开右侧原版按钮装饰列，0 溢出压字）
	var dlg_pad := MarginContainer.new()
	dlg_pad.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dlg_pad.add_theme_constant_override("margin_left", 26)
	dlg_pad.add_theme_constant_override("margin_right", 204)
	dlg_pad.add_theme_constant_override("margin_top", 8)
	dlg_pad.add_theme_constant_override("margin_bottom", 12)
	dlg_pad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dlg_inner.add_child(dlg_pad)

	var dlg_v := VBoxContainer.new()
	dlg_v.add_theme_constant_override("separation", 6)
	dlg_v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dlg_pad.add_child(dlg_v)

	speaker_label = Label.new()
	speaker_label.name = "SpeakerLabel"
	speaker_label.custom_minimum_size = Vector2(0, 34)
	speaker_label.add_theme_font_size_override("font_size", 23)
	speaker_label.add_theme_color_override("font_color", Color(1.0, 0.86, 0.48))
	speaker_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
	speaker_label.add_theme_constant_override("outline_size", 4)
	speaker_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dlg_v.add_child(speaker_label)

	body_rtl = RichTextLabel.new()
	body_rtl.name = "DialogueRichText"
	body_rtl.bbcode_enabled = true
	body_rtl.scroll_active = false
	body_rtl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body_rtl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body_rtl.size_flags_vertical = Control.SIZE_EXPAND_FILL
	body_rtl.add_theme_font_size_override("normal_font_size", 24)
	body_rtl.add_theme_color_override("default_color", Color(0.98, 0.97, 0.94))
	body_rtl.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
	body_rtl.add_theme_constant_override("outline_size", 3)
	body_rtl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dlg_v.add_child(body_rtl)

	# 点击等待三角严格位于黑色正文框右下角（x=1010），不侵入右侧原版按钮列
	click_wait_label = Label.new()
	click_wait_label.name = "ClickWaitIcon"
	click_wait_label.text = "▼"
	click_wait_label.position = Vector2(1010, 140)
	click_wait_label.add_theme_font_size_override("font_size", 22)
	click_wait_label.add_theme_color_override("font_color", Color(1.0, 0.84, 0.42))
	click_wait_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dlg_inner.add_child(click_wait_label)

	# 可折叠底部快捷栏（容器自身 MOUSE_FILTER_IGNORE，折叠或按钮间隙点击均透传至舞台翻页）
	var bar_wrap := HBoxContainer.new()
	bar_wrap.name = "BottomShortcutRow"
	bar_wrap.position = Vector2(20, 662)
	bar_wrap.size = Vector2(1240, 50)
	bar_wrap.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bar_wrap.add_theme_constant_override("separation", 5)
	dialogue_hud.add_child(bar_wrap)

	shortcut_toggle_btn = Button.new()
	shortcut_toggle_btn.name = "HudToggleFoldBtn"
	shortcut_toggle_btn.text = "▾"
	shortcut_toggle_btn.custom_minimum_size = Vector2(52, 48)
	shortcut_toggle_btn.pressed.connect(func():
		_shortcut_expanded = not _shortcut_expanded
		shortcut_bar.visible = _shortcut_expanded
		shortcut_toggle_btn.text = "▾" if _shortcut_expanded else "▴"
	)
	bar_wrap.add_child(shortcut_toggle_btn)

	shortcut_bar = HBoxContainer.new()
	shortcut_bar.name = "ShortcutBar"
	shortcut_bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	shortcut_bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	shortcut_bar.add_theme_constant_override("separation", 5)
	bar_wrap.add_child(shortcut_bar)

	var defs := [
		{"k": "qs", "cn": "快存", "jp": "QS", "cb": Callable(self, "_on_quick_save")},
		{"k": "ql", "cn": "快读", "jp": "QL", "cb": Callable(self, "_on_quick_load")},
		{"k": "save", "cn": "存档", "jp": "SAVE", "cb": func(): _open_save_load("save")},
		{"k": "load", "cn": "读档", "jp": "LOAD", "cb": func(): _open_save_load("load")},
		{"k": "auto", "cn": "自动", "jp": "AUTO", "cb": Callable(self, "_toggle_auto")},
		{"k": "skip", "cn": "快进", "jp": "SKIP", "cb": Callable(self, "_toggle_skip")},
		{"k": "log", "cn": "履历", "jp": "LOG", "cb": Callable(self, "_open_backlog")},
		{"k": "voice", "cn": "语音", "jp": "音声", "cb": Callable(self, "_replay_current_voice")},
		{"k": "lang", "cn": "中/日", "jp": "日/中", "cb": Callable(self, "_toggle_language")},
		{"k": "pubic", "cn": "陰毛", "jp": "陰毛", "cb": Callable(self, "_toggle_pubic")},
		{"k": "danmen", "cn": "断面", "jp": "断面", "cb": Callable(self, "_toggle_danmen")},
		{"k": "hide", "cn": "隐藏", "jp": "隠す", "cb": Callable(self, "_toggle_ui_hidden")},
		{"k": "cfg", "cn": "设置", "jp": "設定", "cb": Callable(self, "_open_settings")},
		{"k": "title", "cn": "标题", "jp": "題", "cb": Callable(self, "_on_return_title")},
	]
	for d in defs:
		var btn := Button.new()
		btn.name = "HudBtn_%s" % d["k"]
		btn.text = d["cn"]
		btn.custom_minimum_size = Vector2(74, 48)
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.add_theme_font_size_override("font_size", 16)
		btn.pressed.connect(d["cb"])
		shortcut_bar.add_child(btn)
		hud_btns[d["k"]] = btn

func _build_title_overlay() -> void:
	title_overlay = Control.new()
	title_overlay.name = "TitleOverlay"
	title_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	title_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(title_overlay)

	title_bg_rect = TextureRect.new()
	title_bg_rect.name = "TitleBgRect"
	title_bg_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	title_bg_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	title_bg_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	title_bg_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title_overlay.add_child(title_bg_rect)

	var grad := ColorRect.new()
	grad.position = Vector2(0, 0)
	grad.size = Vector2(440, 720)
	grad.color = Color(0.05, 0.02, 0.07, 0.72)
	grad.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title_overlay.add_child(grad)

	var menu_v := VBoxContainer.new()
	menu_v.position = Vector2(48, 120)
	menu_v.size = Vector2(344, 520)
	menu_v.add_theme_constant_override("separation", 16)
	title_overlay.add_child(menu_v)

	var title_lbl := Label.new()
	title_lbl.text = "鉄と裸 III\n-東方動乱 女神失墜-"
	title_lbl.add_theme_font_size_override("font_size", 32)
	title_lbl.add_theme_color_override("font_color", Color(0.99, 0.86, 0.54))
	title_lbl.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
	title_lbl.add_theme_constant_override("outline_size", 5)
	menu_v.add_child(title_lbl)

	var sep := Control.new()
	sep.custom_minimum_size = Vector2(0, 12)
	menu_v.add_child(sep)

	for spec in [
		{"k": "start", "cn": "开始新游戏", "jp": "はじめから", "cb": Callable(self, "_on_title_start")},
		{"k": "load", "cn": "读取进度 (180格)", "jp": "つづきから", "cb": func(): _open_save_load("load")},
		{"k": "gallery", "cn": "年代記 - CHRONICLE -", "jp": "年代記 - CHRONICLE -", "cb": func(): _open_gallery(-1)},
		{"k": "settings", "cn": "环境设置 (4开关·H偏好)", "jp": "環境設定", "cb": Callable(self, "_open_settings")},
		{"k": "lang", "cn": "切换语言：当前 中文", "jp": "言語切替：現在 日本語", "cb": Callable(self, "_toggle_language")},
	]:
		var btn := Button.new()
		btn.name = "TitleBtn_%s" % spec["k"]
		btn.text = spec["cn"]
		btn.custom_minimum_size = Vector2(320, 58)
		btn.add_theme_font_size_override("font_size", 22)
		btn.pressed.connect(spec["cb"])
		menu_v.add_child(btn)
		title_btns[spec["k"]] = btn

func _mount_rust_engine() -> bool:
	if not ClassDB.class_exists("GdIronEngine"):
		push_error("未加载 GDExtension 类 GdIronEngine，请确认 project/bin/windows/iron_bridge.dll 已部署")
		return false

	engine = ClassDB.instantiate("GdIronEngine")
	engine.name = "GdIronEngine"
	add_child(engine)

	var assets_dir := _resolve_assets_dir()
	video_layer.configure_assets_dir(assets_dir)
	var ok: bool = bool(engine.call("init_engine", assets_dir))
	if not ok:
		push_error("GdIronEngine.init_engine 失败，外置资产目录: %s" % assets_dir)
		_show_missing_assets_overlay(assets_dir)
		return false
	if _missing_assets_overlay != null:
		_missing_assets_overlay.visible = false

	# 绑定唯一复用的 1280×720 主舞台纹理
	var stage_tex: Variant = engine.call("get_stage_texture")
	if stage_tex is Texture2D:
		stage_rect.texture = stage_tex

	# 绑定原版标题底图与原版对话框纹理
	var title_tex: Variant = engine.call("load_ui_texture", "a/title_00")
	if title_tex is Texture2D:
		title_bg_rect.texture = title_tex
	var win_base: Variant = engine.call("load_ui_texture", "a/sys_window_base")
	if win_base is Texture2D:
		dialogue_base_tex_rect.texture = win_base
	var win_frame: Variant = engine.call("load_ui_texture", "a/sys_window_frame")
	if win_frame is Texture2D:
		dialogue_frame_tex_rect.texture = win_frame

	# 绑定子组件引擎引用
	audio_mgr.bind_engine(engine)
	save_load_modal.bind_engine(engine)
	settings_modal.bind_engine(engine)
	backlog_modal.bind_engine(engine)
	gallery_modal.bind_engine(engine)

	# 连接单向数据流增量信号
	engine.connect("state_changed", Callable(self, "_on_engine_state_changed"))
	engine.connect("vm_event_emitted", Callable(self, "_on_engine_vm_event"))
	return true

func _resolve_assets_dir() -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if args[i] == "--assets" and i + 1 < args.size():
			return args[i + 1]
	# iOS / 移动沙盒 BYOA 多路径自动探测（OS.get_user_data_dir() 即 iOS <App沙盒>/Documents）
	var user_root := OS.get_user_data_dir()
	var user_assets := user_root.path_join("assets")
	# 预创建 Documents/assets 目录，方便用户在 iOS「文件」App 直接看到并拖入资产
	DirAccess.make_dir_recursive_absolute(user_assets)
	var candidates := [
		user_assets,
		user_root,
		user_root.path_join("1"),
		user_root.path_join("iron_naked3_assets"),
		DEFAULT_PC_ASSETS_DIR,
	]
	for cand in candidates:
		if FileAccess.file_exists(cand.path_join("manifest.json")):
			return cand
	return user_assets

func _load_persisted_global_config() -> void:
	var raw := SaveStorage.load_global_json()
	if not raw.is_empty():
		engine.call("load_global_data_json", raw)
	var st_raw := str(engine.call("get_state_json"))
	_on_engine_state_changed(st_raw)

func _persist_global_config() -> void:
	if engine == null:
		return
	var j := str(engine.call("export_global_data_json"))
	SaveStorage.save_global_json(j)

func _apply_cli_launch_args() -> void:
	var args := OS.get_cmdline_user_args()
	var jump_script := ""
	var jump_block := ""
	var jump_rec := ""
	var forced_lang := ""
	for i in range(args.size()):
		match args[i]:
			"--script":
				if i + 1 < args.size():
					jump_script = args[i + 1]
			"--block":
				if i + 1 < args.size():
					jump_block = args[i + 1]
			"--recollection":
				if i + 1 < args.size():
					jump_rec = args[i + 1]
			"--lang":
				if i + 1 < args.size():
					forced_lang = args[i + 1]

	if not forced_lang.is_empty():
		engine.call("set_language", forced_lang)
	if not jump_rec.is_empty():
		title_overlay.visible = false
		engine.call("enter_recollection", jump_rec)
	elif not jump_script.is_empty():
		title_overlay.visible = false
		engine.call("jump_to_script", jump_script, jump_block)
	else:
		engine.call("return_to_title")

# === 单向数据流信号响应 ===

func _on_engine_state_changed(state_json: String) -> void:
	var parsed: Variant = JSON.parse_string(state_json)
	if not (parsed is Dictionary):
		return
	_latest_state = parsed
	var lang := str(_latest_state.get("language", "cn"))
	var cfg: Dictionary = _latest_state.get("config", {})
	var in_title := bool(_latest_state.get("in_title", false))
	var in_rec := bool(_latest_state.get("in_recollection", false))
	var wait_kind := str(_latest_state.get("wait_kind", ""))
	var payload: Variant = _latest_state.get("wait_payload", null)

	# 同步主音轨 + 8 角色独立语音音量与视频音量
	audio_mgr.apply_volumes(
		float(cfg.get("bgm_volume", 0.75)),
		float(cfg.get("se_volume", 0.85)),
		float(cfg.get("voice_volume", 1.0)),
		cfg.get("chara_voice_volumes", [])
	)
	video_layer.set_volume(float(cfg.get("video_volume", 0.9)))

	# 同步字体热切换
	var desired_font := int(cfg.get("font_style", 0))
	if desired_font != _applied_font_style:
		_applied_font_style = desired_font
		theme = UiTheme.build_theme(desired_font)

	# 同步对话框不透明度
	var win_op := clampf(float(cfg.get("window_opacity", 0.85)), 0.2, 1.0)
	if absf(win_op - _last_window_opacity) > 0.005:
		_last_window_opacity = win_op
		dialogue_box.add_theme_stylebox_override(
			"panel",
			UiTheme.make_panel_box(Color(0.06, 0.04, 0.08, win_op), Color(0.76, 0.56, 0.30, 0.92), 10, 0)
		)
		dialogue_base_tex_rect.modulate = Color(1, 1, 1, 0.48 * win_op)

	# PC 端同步窗口/全屏设置（排除 iOS 与 headless 测试环境）
	if OS.get_name() != "iOS" and not DisplayServer.get_name().to_lower().begins_with("headless"):
		var want_fs := bool(cfg.get("fullscreen_window", false))
		var cur_mode := DisplayServer.window_get_mode()
		var is_fs := (cur_mode == DisplayServer.WINDOW_MODE_FULLSCREEN or cur_mode == DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN)
		if want_fs != is_fs:
			DisplayServer.window_set_mode(
				DisplayServer.WINDOW_MODE_FULLSCREEN if want_fs else DisplayServer.WINDOW_MODE_WINDOWED
			)

	# 标题 / 游玩区显隐切换
	title_overlay.visible = in_title
	if in_title:
		_auto_mode = false
		_skip_mode = false
		_ui_hidden = false
		dialogue_hud.visible = false
		choice_layer.visible = false
		hot_menu_layer.visible = false
		_refresh_title_texts(lang)
	else:
		# 回想模式自然结束 -> 自动返回回想室
		if in_rec and wait_kind == "ended":
			_exit_recollection_to_gallery()
			return
		_sync_gameplay_ui(lang, cfg, in_rec, wait_kind, payload)

	# 同步已打开的设置/鉴赏弹窗
	settings_modal.sync_state(_latest_state)
	gallery_modal.sync_state(_latest_state)

func _refresh_title_texts(lang: String) -> void:
	title_btns["start"].text = UiTheme.tr_text(lang, "开始新游戏", "はじめから")
	title_btns["load"].text = UiTheme.tr_text(lang, "读取进度 (180格)", "つづきから (180枠)")
	title_btns["gallery"].text = UiTheme.tr_text(lang, "年代記 - CHRONICLE -", "年代記 - CHRONICLE -")
	title_btns["settings"].text = UiTheme.tr_text(lang, "环境设置 (3页完整)", "環境設定")
	title_btns["lang"].text = UiTheme.tr_text(lang, "切换语言：当前 中文", "言語切替：現在 日本語")

func _sync_gameplay_ui(lang: String, cfg: Dictionary, in_rec: bool, wait_kind: String, payload: Variant) -> void:
	var has_modal := is_any_modal_open()
	var is_select := (wait_kind == "select")
	var is_hot := (wait_kind == "hot_menu")
	var win_vis := bool(_latest_state.get("text_window_visible", true))

	# 互斥铁律：进入选项时按设置暂存 Auto/Skip；热区或模态打开时自动停 Auto/Skip
	if is_select:
		if not _in_choice_state:
			_in_choice_state = true
			_pre_choice_auto = _auto_mode
			_pre_choice_skip = _skip_mode
		_auto_mode = false
		_skip_mode = false
	else:
		if _in_choice_state:
			_in_choice_state = false
			if bool(cfg.get("keep_auto_skip_after_choice", false)):
				_auto_mode = _pre_choice_auto
				_skip_mode = _pre_choice_skip
			_pre_choice_auto = false
			_pre_choice_skip = false
	if is_hot or has_modal:
		_auto_mode = false
		_skip_mode = false

	dialogue_hud.visible = (not _ui_hidden) and win_vis and (not is_hot)
	# 选项期间隐藏底栏中易冲突的操作（保留语言热切、设置与履历只读核查，或整体禁点防误触）
	var save_ok := bool(_latest_state.get("save_enabled", true)) and (not in_rec)
	hud_btns["qs"].disabled = (not save_ok) or is_select or has_modal
	hud_btns["save"].disabled = (not save_ok) or is_select or has_modal
	hud_btns["auto"].disabled = is_select or has_modal
	hud_btns["skip"].disabled = (not bool(_latest_state.get("skip_enabled", true))) or is_select or has_modal
	hud_btns["exit_rec"].visible = in_rec and (not has_modal)

	# 同步按钮文案与激活高亮
	hud_btns["qs"].text = UiTheme.tr_text(lang, "快存", "QS")
	hud_btns["ql"].text = UiTheme.tr_text(lang, "快读", "QL")
	hud_btns["save"].text = UiTheme.tr_text(lang, "存档", "SAVE")
	hud_btns["load"].text = UiTheme.tr_text(lang, "读档", "LOAD")
	hud_btns["auto"].text = UiTheme.tr_text(lang, "自动●" if _auto_mode else "自动", "AUTO●" if _auto_mode else "AUTO")
	hud_btns["skip"].text = UiTheme.tr_text(lang, "快进●" if _skip_mode else "快进", "SKIP●" if _skip_mode else "SKIP")
	hud_btns["log"].text = UiTheme.tr_text(lang, "履历", "LOG")
	hud_btns["voice"].text = UiTheme.tr_text(lang, "语音", "音声")
	hud_btns["lang"].text = "中文" if lang == "cn" else "日本"
	var pubic_off := bool(cfg.get("pubic_hair_hidden", false))
	hud_btns["pubic"].text = UiTheme.tr_text(lang, "无毛" if pubic_off else "有毛", "無毛" if pubic_off else "有毛")
	var danmen_off := bool(cfg.get("cross_section_hidden", false))
	hud_btns["danmen"].text = UiTheme.tr_text(lang, "断面关" if danmen_off else "断面开", "断面切" if danmen_off else "断面入")
	hud_btns["hide"].text = UiTheme.tr_text(lang, "隐藏", "隠す")
	hud_btns["cfg"].text = UiTheme.tr_text(lang, "设置", "設定")
	hud_btns["title"].text = UiTheme.tr_text(lang, "标题", "題")

	var pill_parts: Array[String] = []
	if in_rec:
		pill_parts.append(UiTheme.tr_text(lang, "[H 回想模式]", "[H 回想中]"))
	if _auto_mode:
		pill_parts.append("AUTO")
	if _skip_mode:
		pill_parts.append("SKIP")
	if not _status_toast.is_empty():
		pill_parts.append(_status_toast)
	status_pill.text = "  ".join(pill_parts)

	# 章节切换 / 分支前自动存档（写入 SaveStorage.SLOT_AUTO，回想与禁存期不写）
	if save_ok and (wait_kind == "select" or wait_kind == "dialogue"):
		var cur_sc := str(_latest_state.get("script", ""))
		var auto_key := ("sel:%s#%d" % [cur_sc, int(_latest_state.get("pc", 0))]) if wait_kind == "select" else ("chap:%s" % cur_sc)
		if not cur_sc.is_empty() and auto_key != _last_autosave_key:
			_last_autosave_key = auto_key
			var auto_j := str(engine.call("save_slot_json", SaveStorage.SLOT_AUTO, SaveStorage.now_timestamp()))
			SaveStorage.write_slot(SaveStorage.SLOT_AUTO, auto_j)

	# 渲染对白（含已读文字变色、仅已读快进停驻、瞬间全文显示）
	if wait_kind == "dialogue" and payload is Dictionary:
		var spk := str(payload.get("speaker", ""))
		speaker_label.text = ("【%s】" % spk) if not spk.is_empty() else ""
		var bb := str(payload.get("bbcode_text", payload.get("text", "")))
		var is_read := bool(payload.get("is_read", false))
		var coord_key := "%s#%s" % [str(payload.get("script", "")), str(payload.get("pc", 0))]
		var is_same_line: bool = (str(body_rtl.get_meta("last_coord", "")) == coord_key)

		# 仅已读快进模式遇到未读句自动停止快进
		if not is_same_line and _skip_mode and not bool(cfg.get("skip_unread", false)) and not is_read:
			_skip_mode = false

		# 已读文字变色（保持清晰对比度，淫语标红标签优先级高于 default_color）
		var use_read_color := bool(cfg.get("read_text_color", true)) and is_read
		body_rtl.add_theme_color_override(
			"default_color",
			Color(0.88, 0.72, 1.0) if use_read_color else Color(0.98, 0.97, 0.94)
		)

		body_rtl.text = bb
		body_rtl.set_meta("last_coord", coord_key)
		var cur_voice: Variant = payload.get("voice_id", null)
		hud_btns["voice"].disabled = (cur_voice == null or str(cur_voice).is_empty()) or is_select or has_modal

		_typewriter_total = body_rtl.get_total_character_count()
		var instant_text := int(cfg.get("text_speed", 50)) >= 999
		if is_same_line or _skip_mode or instant_text:
			_typewriter_chars = float(_typewriter_total)
			body_rtl.visible_characters = -1
		else:
			_typewriter_chars = 0.0
			body_rtl.visible_characters = 0
		_auto_acc = 0.0
	elif wait_kind == "wait_ms" and payload is Dictionary:
		_wait_ms_remaining = float(int(payload.get("ms", 0))) / 1000.0

	# 渲染选项层
	if is_select and payload is Array:
		_rebuild_choices(payload)
		choice_layer.visible = true
	else:
		choice_layer.visible = false

	# 渲染原版热区菜单层
	if is_hot and payload is Dictionary:
		_rebuild_hot_menu(payload)
		hot_menu_layer.visible = true
	else:
		hot_menu_layer.visible = false

	# 触发系统级覆盖窗指令（来自脚本 OpenConfig / OpenLoad）
	if wait_kind == "system_overlay" and payload is String:
		match payload:
			"Config":
				_open_settings()
			"Load":
				_open_save_load("load")

func _rebuild_choices(choices: Array) -> void:
	for c in choice_vbox.get_children():
		c.queue_free()
	for i in range(choices.size()):
		var item: Dictionary = choices[i]
		var btn := Button.new()
		btn.name = "ChoiceBtn_%d" % i
		btn.text = str(item.get("text", "Option %d" % (i + 1)))
		btn.custom_minimum_size = Vector2(760, 68)
		btn.add_theme_font_size_override("font_size", 24)
		var local_i := i
		btn.pressed.connect(func():
			_reset_all_button_focus()
			engine.call("choose_option", local_i)
		)
		choice_vbox.add_child(btn)

func _rebuild_hot_menu(hm: Dictionary) -> void:
	for c in hot_menu_layer.get_children():
		c.queue_free()
	var base_img := str(hm.get("base_img", ""))
	if not base_img.is_empty():
		var tex: Variant = engine.call("load_ui_texture", base_img)
		if tex is Texture2D:
			var bg := TextureRect.new()
			bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
			bg.texture = tex
			bg.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			bg.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
			hot_menu_layer.add_child(bg)

	var rects: Array = hm.get("rects", [])
	for i in range(rects.size()):
		var r: Dictionary = rects[i]
		var x := float(r.get("x", 0))
		var y := float(r.get("y", 0))
		var w := maxf(float(r.get("w", 48)), 48.0)
		var h := maxf(float(r.get("h", 48)), 48.0)
		var lbl := str(r.get("target_label", ""))
		var btn := Button.new()
		btn.name = "HotRect_%d" % i
		btn.position = Vector2(x, y)
		btn.size = Vector2(w, h)
		btn.modulate = Color(1, 0.92, 0.72, 0.45)
		btn.tooltip_text = lbl
		btn.pressed.connect(func(): engine.call("choose_hot_label", lbl))
		hot_menu_layer.add_child(btn)

	var cancel_lbl: Variant = hm.get("right_cancel_label", null)
	if cancel_lbl != null and not str(cancel_lbl).is_empty():
		var back := Button.new()
		back.name = "HotMenuCancelBtn"
		back.text = "返回"
		back.position = Vector2(1136, 18)
		back.custom_minimum_size = Vector2(120, 48)
		back.pressed.connect(func(): engine.call("hot_menu_cancel"))
		hot_menu_layer.add_child(back)

func _on_engine_vm_event(event_json: String) -> void:
	var parsed: Variant = JSON.parse_string(event_json)
	if not (parsed is Dictionary):
		return
	emitted_event_count += 1
	last_emitted_events.append(parsed)
	if last_emitted_events.size() > 64:
		last_emitted_events.pop_front()

	var typ := str(parsed.get("type", ""))
	match typ:
		"play_video":
			video_layer.play_loop(str(parsed.get("video_id", "")), bool(parsed.get("loop_play", true)))
		"stop_video":
			video_layer.stop()
		"screen_flash":
			_play_flash(
				int(parsed.get("r", 255)),
				int(parsed.get("g", 255)),
				int(parsed.get("b", 255)),
				int(parsed.get("t1", 100)),
				int(parsed.get("t2", 100)),
				int(parsed.get("t3", 200))
			)
		"screen_shake":
			_shake_time = 0.35
			_shake_intensity = clampf(float(int(parsed.get("param", 8))), 4.0, 22.0)
		_:
			audio_mgr.handle_event(parsed)

func _play_flash(r: int, g: int, b: int, t1: int, t2: int, t3: int) -> void:
	if not bool(_latest_state.get("config", {}).get("fade_effect_enabled", true)):
		return
	var col := Color(r / 255.0, g / 255.0, b / 255.0, 0.0)
	var peak := Color(col.r, col.g, col.b, 0.85)
	flash_rect.color = col
	var tw := create_tween()
	tw.tween_property(flash_rect, "color", peak, maxf(t1 / 1000.0, 0.04))
	tw.tween_interval(maxf(t2 / 1000.0, 0.02))
	tw.tween_property(flash_rect, "color", col, maxf(t3 / 1000.0, 0.06))

# === 帧循环（打字机、等待指令、Auto/Skip、震动） ===

func _process(delta: float) -> void:
	if engine == null:
		return

	# 屏幕抖动
	if _shake_time > 0.0:
		_shake_time = maxf(0.0, _shake_time - delta)
		if _shake_time > 0.0:
			stage_rect.position = Vector2(
				randf_range(-_shake_intensity, _shake_intensity),
				randf_range(-_shake_intensity, _shake_intensity)
			)
		else:
			stage_rect.position = Vector2.ZERO

	# 长按快进判定（单指按住 >= 0.45s）
	if _touch_points.size() == 1 and not is_any_modal_open() and not title_overlay.visible:
		if not _long_press_skip_active and (Time.get_ticks_msec() / 1000.0 - _touch_press_time) >= 0.45:
			if str(_latest_state.get("wait_kind", "")) == "dialogue":
				_long_press_skip_active = true
				_gesture_consumed = true

	if title_overlay.visible or is_any_modal_open():
		return

	var wait_kind := str(_latest_state.get("wait_kind", ""))
	if wait_kind == "wait_ms":
		_wait_ms_remaining -= delta
		if _wait_ms_remaining <= 0.0 or _skip_mode or _long_press_skip_active:
			engine.call("advance")
		return

	if wait_kind != "dialogue":
		return

	# 打字机逐字展开
	var cfg: Dictionary = _latest_state.get("config", {})
	var spd := float(int(cfg.get("text_speed", 50)))
	if body_rtl.visible_characters != -1 and _typewriter_total > 0:
		_typewriter_chars += spd * delta
		if _typewriter_chars >= float(_typewriter_total):
			body_rtl.visible_characters = -1
		else:
			body_rtl.visible_characters = int(_typewriter_chars)
		click_wait_label.visible = false
	else:
		click_wait_label.visible = true
		click_wait_label.modulate.a = 0.45 + 0.55 * absf(sin(Time.get_ticks_msec() / 320.0))

	# 快进（含长按快进；按钮快进严格遵守「仅已读」设置，绝不越过未读句）
	if _skip_mode or _long_press_skip_active:
		if _skip_mode and not _long_press_skip_active and not bool(cfg.get("skip_unread", false)):
			var cur_p: Variant = _latest_state.get("wait_payload", null)
			if cur_p is Dictionary and not bool(cur_p.get("is_read", false)):
				_skip_mode = false
				_status_toast = UiTheme.tr_text(str(_latest_state.get("language", "cn")), "仅已读快进：已停在未读文本", "既読のみ早送り：未読で停止")
				_sync_from_latest()
				return
		_skip_acc += delta
		if _skip_acc >= 0.06:
			_skip_acc = 0.0
			_advance_dialogue()
		return

	# 自动播放
	if _auto_mode and body_rtl.visible_characters == -1 and not audio_mgr.is_voice_playing():
		_auto_acc += delta
		var wait_s := float(int(cfg.get("auto_speed_ms", 1800))) / 1000.0
		if _auto_acc >= wait_s:
			_auto_acc = 0.0
			_advance_dialogue()

# === 触控手势与键盘快捷键 ===

func _on_stage_gui_input(event: InputEvent) -> void:
	if title_overlay.visible or is_any_modal_open():
		return
	var wait_kind := str(_latest_state.get("wait_kind", ""))
	if wait_kind == "select" or wait_kind == "hot_menu":
		return

	if event is InputEventScreenTouch:
		# 拦截由鼠标模拟派生的虚拟触摸，防止 PC 上一次点击触发两次推进
		if event.device == InputEvent.DEVICE_ID_EMULATION:
			return
		if event.pressed:
			_touch_points[event.index] = event.position
			if _touch_points.size() == 1:
				# 快进/自动播放单击即停，且吞掉本轮手势不误跳下一句
				if _skip_mode or _auto_mode:
					_skip_mode = false
					_auto_mode = false
					_gesture_consumed = true
					_long_press_skip_active = false
					_sync_from_latest()
					return
				_drag_start_pos = event.position
				_touch_press_time = Time.get_ticks_msec() / 1000.0
				_gesture_consumed = false
				_long_press_skip_active = false
			elif _touch_points.size() == 2:
				# 双指点击隐藏/恢复 UI
				_gesture_consumed = true
				_long_press_skip_active = false
				_toggle_ui_hidden()
		else:
			_touch_points.erase(event.index)
			if _touch_points.is_empty():
				var was_long := _long_press_skip_active
				_long_press_skip_active = false
				if not _gesture_consumed and not was_long:
					var delta_v: Vector2 = event.position - _drag_start_pos
					if delta_v.y < -90.0 or delta_v.x > 110.0:
						_open_backlog()
					else:
						_handle_primary_tap()
	elif event is InputEventMouseButton:
		# 拦截 iOS 真机由触摸模拟派生的虚拟鼠标点击，彻底避免单指点一次连跳两句
		if event.device == InputEvent.DEVICE_ID_EMULATION:
			return
		if event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			if _skip_mode or _auto_mode:
				_skip_mode = false
				_auto_mode = false
				_sync_from_latest()
				return
			_handle_primary_tap()
		elif event.pressed and event.button_index == MOUSE_BUTTON_RIGHT:
			_toggle_ui_hidden()

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if is_any_modal_open():
			if event.keycode == KEY_ESCAPE:
				_handle_modal_back()
			return
		if title_overlay.visible:
			return
		match event.keycode:
			KEY_SPACE, KEY_ENTER:
				_handle_primary_tap()
			KEY_H:
				_toggle_ui_hidden()
			KEY_L:
				_open_backlog()
			KEY_TAB:
				_toggle_language()
			KEY_A:
				_toggle_auto()
			KEY_CTRL:
				_toggle_skip()
			KEY_ESCAPE:
				_open_settings()

func _handle_primary_tap() -> void:
	if _ui_hidden:
		_ui_hidden = false
		_sync_from_latest()
		return
	var wait_kind := str(_latest_state.get("wait_kind", ""))
	if wait_kind == "wait_ms":
		engine.call("advance")
		return
	if wait_kind != "dialogue":
		return
	if body_rtl.visible_characters != -1:
		body_rtl.visible_characters = -1
		_typewriter_chars = float(_typewriter_total)
		return
	_advance_dialogue()

func _advance_dialogue() -> void:
	if engine == null:
		return
	_status_toast = ""
	if bool(_latest_state.get("config", {}).get("voice_cut_on_advance", true)):
		audio_mgr.stop_voice()
	engine.call("advance")

func _replay_current_voice() -> void:
	var payload: Variant = _latest_state.get("wait_payload", null)
	if payload is Dictionary:
		var vid: Variant = payload.get("voice_id", null)
		if vid != null and not str(vid).is_empty():
			audio_mgr.play_voice(str(vid))

# === 按钮动作与模态互斥控制 ===

func is_any_modal_open() -> bool:
	return save_load_modal.visible or settings_modal.visible or backlog_modal.visible or gallery_modal.visible

func _handle_modal_back() -> void:
	if gallery_modal.visible and gallery_modal.handle_back():
		return
	if save_load_modal.visible and save_load_modal.handle_back():
		return
	if settings_modal.visible:
		settings_modal.close_modal()
		return
	if backlog_modal.visible:
		backlog_modal.close_modal()
		return

func _close_all_modals() -> void:
	if save_load_modal.visible:
		save_load_modal.close_modal()
	if settings_modal.visible:
		settings_modal.close_modal()
	if backlog_modal.visible:
		backlog_modal.close_modal()
	if gallery_modal.visible:
		gallery_modal.close_modal()

func _reset_all_button_focus() -> void:
	var fo := get_viewport().gui_get_focus_owner()
	if fo != null:
		fo.release_focus()

func _on_modal_closed() -> void:
	_reset_all_button_focus()
	_persist_global_config()
	_sync_from_latest()

func _on_slot_loaded(_slot_id: int) -> void:
	title_overlay.visible = false
	_ui_hidden = false
	_auto_mode = false
	_skip_mode = false

func _sync_from_latest() -> void:
	if engine != null:
		_on_engine_state_changed(str(engine.call("get_state_json")))

func _on_title_start() -> void:
	_reset_all_button_focus()
	_ui_hidden = false
	engine.call("start_new_game")

func _on_return_title() -> void:
	_reset_all_button_focus()
	_close_all_modals()
	video_layer.stop()
	engine.call("return_to_title")

func _on_quick_save() -> void:
	if engine == null:
		return
	var j := str(engine.call("save_slot_json", SaveStorage.SLOT_QUICK, SaveStorage.now_timestamp()))
	if SaveStorage.write_slot(SaveStorage.SLOT_QUICK, j):
		status_pill.text = UiTheme.tr_text(str(_latest_state.get("language", "cn")), "快速存档完成", "クイックセーブ完了")

func _on_quick_load() -> void:
	if engine == null:
		return
	var raw := SaveStorage.read_slot(SaveStorage.SLOT_QUICK)
	if not raw.is_empty():
		_status_toast = ""
		engine.call("load_slot_json", raw)
	else:
		_status_toast = UiTheme.tr_text(str(_latest_state.get("language", "cn")), "暂无快速存档", "クイックセーブがありません")
		_sync_from_latest()

func _open_save_load(mode: String) -> void:
	_reset_all_button_focus()
	_auto_mode = false
	_skip_mode = false
	var cfg: Dictionary = _latest_state.get("config", {})
	save_load_modal.open_modal(
		mode,
		str(_latest_state.get("language", "cn")),
		bool(cfg.get("confirm_save", true)),
		bool(cfg.get("confirm_load", true))
	)
	_sync_from_latest()

func _open_settings() -> void:
	_reset_all_button_focus()
	_auto_mode = false
	_skip_mode = false
	settings_modal.open_modal(_latest_state)
	_sync_from_latest()

func _open_backlog() -> void:
	_reset_all_button_focus()
	_auto_mode = false
	_skip_mode = false
	backlog_modal.open_modal(str(_latest_state.get("language", "cn")))
	_sync_from_latest()

func _open_gallery(tab: int) -> void:
	_reset_all_button_focus()
	_auto_mode = false
	_skip_mode = false
	gallery_modal.open_modal(_latest_state, tab)

func _on_recollection_requested(hsc_script: String) -> void:
	_reset_all_button_focus()
	title_overlay.visible = false
	_ui_hidden = false
	engine.call("enter_recollection", hsc_script)

func _exit_recollection_to_gallery() -> void:
	video_layer.stop()
	engine.call("return_to_title")
	_open_gallery(3)

func _toggle_auto() -> void:
	_auto_mode = not _auto_mode
	if _auto_mode:
		_skip_mode = false
	_sync_from_latest()

func _toggle_skip() -> void:
	if not _skip_mode:
		var cfg: Dictionary = _latest_state.get("config", {})
		var cur_p: Variant = _latest_state.get("wait_payload", null)
		if not bool(cfg.get("skip_unread", false)) and cur_p is Dictionary and not bool(cur_p.get("is_read", false)):
			_status_toast = UiTheme.tr_text(str(_latest_state.get("language", "cn")), "仅已读快进：当前为未读文本", "既読のみ早送り：未読テキストです")
			_sync_from_latest()
			return
		_status_toast = ""
	_skip_mode = not _skip_mode
	if _skip_mode:
		_auto_mode = false
	_sync_from_latest()

func _show_missing_assets_overlay(assets_dir: String) -> void:
	if _missing_assets_overlay == null:
		_missing_assets_overlay = Control.new()
		_missing_assets_overlay.name = "MissingAssetsOverlay"
		_missing_assets_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_missing_assets_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
		add_child(_missing_assets_overlay)

		var bg := ColorRect.new()
		bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		bg.color = Color(0.05, 0.03, 0.07, 0.98)
		_missing_assets_overlay.add_child(bg)

		var center := CenterContainer.new()
		center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_missing_assets_overlay.add_child(center)

		var box := PanelContainer.new()
		box.custom_minimum_size = Vector2(820, 380)
		box.add_theme_stylebox_override(
			"panel",
			UiTheme.make_panel_box(Color(0.10, 0.06, 0.12, 0.98), Color(0.88, 0.66, 0.34, 1.0), 12, 24)
		)
		center.add_child(box)

		var vb := VBoxContainer.new()
		vb.add_theme_constant_override("separation", 18)
		box.add_child(vb)

		var title := Label.new()
		title.text = "未检测到外置游戏资产包 (BYOA Assets Missing)"
		title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		title.add_theme_font_size_override("font_size", 26)
		title.add_theme_color_override("font_color", Color(1.0, 0.86, 0.48))
		vb.add_child(title)

		var msg := Label.new()
		msg.name = "MissingAssetsPathLbl"
		msg.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		msg.size_flags_vertical = Control.SIZE_EXPAND_FILL
		msg.add_theme_font_size_override("font_size", 19)
		vb.add_child(msg)

		var retry := Button.new()
		retry.text = "重新检测并加载 (Retry)"
		retry.custom_minimum_size = Vector2(260, 54)
		retry.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
		retry.pressed.connect(func():
			if engine != null:
				engine.queue_free()
				engine = null
			await get_tree().process_frame
			if _mount_rust_engine():
				_load_persisted_global_config()
				_apply_cli_launch_args()
		)
		vb.add_child(retry)

	var lbl := _missing_assets_overlay.find_child("MissingAssetsPathLbl", true, false) as Label
	if lbl != null:
		lbl.text = "请将外置资产（manifest.json、img.vpak、audio.vpak、scripts.vpak 与 movies/ 目录）复制到以下路径后切回游戏或点击重试：\n\n%s\n\niOS 端请打开「文件」App -> 我的 iPhone -> 鉄と裸III -> assets/（或直接放入根目录）" % assets_dir
	_missing_assets_overlay.visible = true

func _toggle_language() -> void:
	if engine == null:
		return
	var cur := str(_latest_state.get("language", "cn"))
	engine.call("set_language", "jp" if cur == "cn" else "cn")
	_persist_global_config()

func _toggle_pubic() -> void:
	if engine == null:
		return
	var cur := bool(_latest_state.get("config", {}).get("pubic_hair_hidden", false))
	engine.call("set_pubic_hair_hidden", not cur)
	_persist_global_config()

func _toggle_danmen() -> void:
	if engine == null:
		return
	var cur := bool(_latest_state.get("config", {}).get("cross_section_hidden", false))
	engine.call("set_cross_section_hidden", not cur)
	_persist_global_config()

func _toggle_ui_hidden() -> void:
	_ui_hidden = not _ui_hidden
	if _ui_hidden:
		_auto_mode = false
		_skip_mode = false
	_sync_from_latest()

# === 移动端切后台 / 恢复保活 ===

func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_PAUSED or what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_auto_mode = false
		_skip_mode = false
		_long_press_skip_active = false
		if audio_mgr != null:
			audio_mgr.set_paused_all(true)
		if video_layer != null:
			video_layer.pause()
		if engine != null:
			engine.call("clear_cpu_cache")
			_persist_global_config()
	elif what == NOTIFICATION_APPLICATION_RESUMED or what == NOTIFICATION_APPLICATION_FOCUS_IN:
		# 若当前处于缺资产引导页，从「文件」App 切回前台时自动重新扫描并挂载
		if _missing_assets_overlay != null and _missing_assets_overlay.visible:
			if engine != null:
				engine.queue_free()
				engine = null
			call_deferred("_retry_mount_assets")
			return
		if audio_mgr != null:
			audio_mgr.set_paused_all(false)
		if video_layer != null:
			video_layer.resume()
	elif what == NOTIFICATION_OS_MEMORY_WARNING:
		if engine != null:
			engine.call("clear_cpu_cache")
	elif what == NOTIFICATION_WM_CLOSE_REQUEST:
		_persist_global_config()

func _retry_mount_assets() -> void:
	if _mount_rust_engine():
		_load_persisted_global_config()
		_apply_cli_launch_args()
