class_name SaveLoadModal
extends Control
## 180 格（10 页 × 18 槽）+ 快速/自动存档触控重排弹窗，中/日双语摘要即时同步，
## 支持 PC 原版「セーブ確認 / ロード確認」二次确认弹窗开关。

signal closed
signal slot_saved(slot_id: int)
signal slot_loaded(slot_id: int)

var _engine: Object = null
var _mode: String = "load" # "save" | "load"
var _page: int = 0
var _lang: String = "cn"
var _confirm_save: bool = true
var _confirm_load: bool = true
var _pending_slot_id: int = -1

var _title_label: Label
var _close_btn: Button
var _page_bar: HBoxContainer
var _grid: GridContainer
var _status_label: Label
var _special_bar: HBoxContainer
var _confirm_overlay: Control
var _confirm_msg: Label
var _confirm_ok_btn: Button
var _confirm_cancel_btn: Button

func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build_ui()

func bind_engine(engine: Object) -> void:
	_engine = engine

func open_modal(mode: String, lang: String, confirm_save: bool = true, confirm_load: bool = true) -> void:
	_mode = mode
	_lang = lang
	_confirm_save = confirm_save
	_confirm_load = confirm_load
	_pending_slot_id = -1
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	if _confirm_overlay != null:
		_confirm_overlay.visible = false
	visible = true
	_refresh()

func close_modal() -> void:
	if _confirm_overlay != null:
		_confirm_overlay.visible = false
	_pending_slot_id = -1
	visible = false
	closed.emit()

func handle_back() -> bool:
	if not visible:
		return false
	if _confirm_overlay != null and _confirm_overlay.visible:
		_confirm_overlay.visible = false
		_pending_slot_id = -1
		return true
	close_modal()
	return true

func _build_ui() -> void:
	var dim := ColorRect.new()
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0.02, 0.01, 0.04, 0.84)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(dim)

	var panel := PanelContainer.new()
	panel.name = "SaveLoadPanel"
	panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	panel.offset_left = 36
	panel.offset_top = 24
	panel.offset_right = -36
	panel.offset_bottom = -24
	add_child(panel)

	var vbox := VBoxContainer.new()
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vbox.add_theme_constant_override("separation", 10)
	panel.add_child(vbox)

	# 顶部标题与关闭
	var top := HBoxContainer.new()
	vbox.add_child(top)

	_title_label = Label.new()
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_label.add_theme_font_size_override("font_size", 26)
	_title_label.add_theme_color_override("font_color", Color(0.98, 0.85, 0.56))
	top.add_child(_title_label)

	_close_btn = Button.new()
	_close_btn.name = "SaveLoadCloseBtn"
	_close_btn.text = "返回"
	_close_btn.custom_minimum_size = Vector2(110, 48)
	_close_btn.pressed.connect(close_modal)
	top.add_child(_close_btn)

	# 快速存档 / 自动存档快捷行
	_special_bar = HBoxContainer.new()
	_special_bar.add_theme_constant_override("separation", 12)
	vbox.add_child(_special_bar)

	# 10 页分页按钮（每页 18 槽 = 180 格，手指友好 >= 88x46）
	_page_bar = HBoxContainer.new()
	_page_bar.add_theme_constant_override("separation", 6)
	vbox.add_child(_page_bar)

	# 3 列 × 6 行可滚动大按钮网格（18 槽每页）
	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vbox.add_child(scroll)

	_grid = GridContainer.new()
	_grid.columns = 3
	_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_grid.add_theme_constant_override("h_separation", 10)
	_grid.add_theme_constant_override("v_separation", 10)
	scroll.add_child(_grid)

	_status_label = Label.new()
	_status_label.add_theme_font_size_override("font_size", 16)
	_status_label.add_theme_color_override("font_color", Color(0.85, 0.82, 0.78))
	vbox.add_child(_status_label)

	# 二次确认覆层（对应 PC 原版 セーブ確認 / ロード確認）
	_confirm_overlay = Control.new()
	_confirm_overlay.name = "SaveLoadConfirmOverlay"
	_confirm_overlay.visible = false
	_confirm_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	_confirm_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(_confirm_overlay)

	var cdim := ColorRect.new()
	cdim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	cdim.color = Color(0.0, 0.0, 0.0, 0.62)
	_confirm_overlay.add_child(cdim)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_confirm_overlay.add_child(center)

	var cpanel := PanelContainer.new()
	cpanel.custom_minimum_size = Vector2(520, 210)
	cpanel.add_theme_stylebox_override(
		"panel",
		UiTheme.make_panel_box(Color(0.11, 0.07, 0.13, 0.98), Color(0.92, 0.72, 0.36, 1.0), 12, 22)
	)
	center.add_child(cpanel)

	var cv := VBoxContainer.new()
	cv.add_theme_constant_override("separation", 20)
	cpanel.add_child(cv)

	_confirm_msg = Label.new()
	_confirm_msg.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_confirm_msg.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_confirm_msg.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_confirm_msg.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_confirm_msg.add_theme_font_size_override("font_size", 22)
	cv.add_child(_confirm_msg)

	var ch := HBoxContainer.new()
	ch.alignment = BoxContainer.ALIGNMENT_CENTER
	ch.add_theme_constant_override("separation", 24)
	cv.add_child(ch)

	_confirm_ok_btn = Button.new()
	_confirm_ok_btn.name = "ConfirmOkBtn"
	_confirm_ok_btn.custom_minimum_size = Vector2(160, 52)
	_confirm_ok_btn.pressed.connect(_on_confirm_accepted)
	ch.add_child(_confirm_ok_btn)

	_confirm_cancel_btn = Button.new()
	_confirm_cancel_btn.name = "ConfirmCancelBtn"
	_confirm_cancel_btn.custom_minimum_size = Vector2(160, 52)
	_confirm_cancel_btn.pressed.connect(func():
		_confirm_overlay.visible = false
		_pending_slot_id = -1
	)
	ch.add_child(_confirm_cancel_btn)

func _refresh() -> void:
	_title_label.text = UiTheme.tr_text(
		_lang,
		"保存进度 (180格 · 跨语种互通)" if _mode == "save" else "读取进度 (180格 · 跨语种互通)",
		"セーブ (180枠 · 日中共通)" if _mode == "save" else "ロード (180枠 · 日中共通)"
	)
	_close_btn.text = UiTheme.tr_text(_lang, "返回", "戻る")
	_status_label.text = UiTheme.tr_text(
		_lang,
		"第 %d / 10 页（每页 18 槽位，支持中/日文随时切换读取）" % (_page + 1),
		"ページ %d / 10（各18枠・日中切替ロード対応）" % (_page + 1)
	)

	# 重绘 QS / Auto 行
	for c in _special_bar.get_children():
		c.queue_free()
	for spec in [
		{"id": SaveStorage.SLOT_QUICK, "cn": "快速存档 (Q.Save)", "jp": "クイックセーブ"},
		{"id": SaveStorage.SLOT_AUTO, "cn": "自动存档 (Auto)", "jp": "オートセーブ"},
	]:
		var sid: int = spec["id"]
		var meta := SaveStorage.read_slot_meta(sid)
		var btn := Button.new()
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.custom_minimum_size = Vector2(260, 50)
		var label_prefix := UiTheme.tr_text(_lang, spec["cn"], spec["jp"])
		if meta.is_empty():
			btn.text = "%s — [%s]" % [label_prefix, UiTheme.tr_text(_lang, "空", "空き")]
			if _mode == "load":
				btn.disabled = true
		else:
			var preview := str(meta.get("preview_jp" if _lang == "jp" else "preview_cn", ""))
			btn.text = "%s | %s | %s" % [label_prefix, str(meta.get("timestamp", "")), preview.left(20)]
		btn.pressed.connect(_on_slot_pressed.bind(sid))
		_special_bar.add_child(btn)

	# 重绘 10 页页码
	for c in _page_bar.get_children():
		c.queue_free()
	for p in range(10):
		var pbtn := Button.new()
		pbtn.text = "P%02d" % (p + 1)
		pbtn.custom_minimum_size = Vector2(88, 46)
		pbtn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		if p == _page:
			pbtn.modulate = Color(1.0, 0.86, 0.48)
		pbtn.pressed.connect(_on_page_selected.bind(p))
		_page_bar.add_child(pbtn)

	# 重绘当前页 18 槽位
	for c in _grid.get_children():
		c.queue_free()
	var base_slot := _page * 18 + 1
	for i in range(18):
		var sid := base_slot + i
		var meta := SaveStorage.read_slot_meta(sid)
		var btn := Button.new()
		btn.name = "SaveSlot_%03d" % sid
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.custom_minimum_size = Vector2(360, 72)
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		btn.clip_text = true
		if meta.is_empty():
			btn.text = "No.%03d  [%s]" % [sid, UiTheme.tr_text(_lang, "空槽位", "NO DATA")]
			if _mode == "load":
				btn.disabled = true
		else:
			var ts := str(meta.get("timestamp", ""))
			var sc := str(meta.get("script", ""))
			var sub_tag := " [SUB]" if bool(meta.get("in_subscript", false)) else ""
			var preview := str(meta.get("preview_jp" if _lang == "jp" else "preview_cn", ""))
			btn.text = "No.%03d  %s  (%s%s)\n%s" % [sid, ts, sc, sub_tag, preview.left(26)]
		btn.pressed.connect(_on_slot_pressed.bind(sid))
		_grid.add_child(btn)

func _on_page_selected(p: int) -> void:
	_page = clampi(p, 0, 9)
	_refresh()

func _slot_display_name(slot_id: int) -> String:
	if slot_id == SaveStorage.SLOT_QUICK:
		return UiTheme.tr_text(_lang, "快速存档", "クイックセーブ")
	if slot_id == SaveStorage.SLOT_AUTO:
		return UiTheme.tr_text(_lang, "自动存档", "オートセーブ")
	return "No.%03d" % slot_id

func _on_slot_pressed(slot_id: int) -> void:
	if _engine == null:
		return
	var need_confirm := (_confirm_save if _mode == "save" else _confirm_load)
	if need_confirm:
		_pending_slot_id = slot_id
		var sname := _slot_display_name(slot_id)
		if _mode == "save":
			_confirm_msg.text = UiTheme.tr_text(
				_lang,
				"确认将当前进度保存至 %s 吗？" % sname,
				"%s にセーブしますか？" % sname
			)
		else:
			_confirm_msg.text = UiTheme.tr_text(
				_lang,
				"确认读取 %s 的存档进度吗？" % sname,
				"%s をロードしますか？" % sname
			)
		_confirm_ok_btn.text = UiTheme.tr_text(_lang, "确认", "はい")
		_confirm_cancel_btn.text = UiTheme.tr_text(_lang, "取消", "いいえ")
		_confirm_overlay.visible = true
		return
	_execute_slot_action(slot_id)

func _on_confirm_accepted() -> void:
	var sid := _pending_slot_id
	_pending_slot_id = -1
	_confirm_overlay.visible = false
	if sid >= 0:
		_execute_slot_action(sid)

func _execute_slot_action(slot_id: int) -> void:
	if _engine == null:
		return
	if _mode == "save":
		var j: String = str(_engine.call("save_slot_json", slot_id, SaveStorage.now_timestamp()))
		if SaveStorage.write_slot(slot_id, j):
			_status_label.text = UiTheme.tr_text(
				_lang,
				"已保存至槽位 %s" % _slot_display_name(slot_id),
				"スロット %s にセーブしました" % _slot_display_name(slot_id)
			)
			slot_saved.emit(slot_id)
			_refresh()
	else:
		var raw := SaveStorage.read_slot(slot_id)
		if raw.is_empty():
			return
		var ok: bool = bool(_engine.call("load_slot_json", raw))
		if ok:
			slot_loaded.emit(slot_id)
			close_modal()
