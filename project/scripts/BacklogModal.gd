class_name BacklogModal
extends Control
## 履历弹窗：直接由 Rust `get_backlog_json()` 按当前语言重建全部对白，每句支持点击重播语音。
## 强制使用 `set_anchors_and_offsets_preset(PRESET_FULL_RECT)` 防止 Godot 4 缩角折叠成 0 高度。

signal closed
signal replay_voice_requested(voice_id: String)

var _engine: Object = null
var _lang: String = "cn"
var _title_lbl: Label
var _close_btn: Button
var _list_box: VBoxContainer
var _scroll: ScrollContainer
var _panel: PanelContainer

func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_build_ui()

func bind_engine(engine: Object) -> void:
	_engine = engine

func open_modal(lang: String) -> void:
	_lang = lang
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	visible = true
	_refresh()

func close_modal() -> void:
	visible = false
	closed.emit()

func _build_ui() -> void:
	var dim := ColorRect.new()
	dim.name = "BacklogDim"
	dim.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	dim.color = Color(0.02, 0.01, 0.04, 0.86)
	dim.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(dim)

	_panel = PanelContainer.new()
	_panel.name = "BacklogPanel"
	_panel.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_panel.offset_left = 44
	_panel.offset_top = 26
	_panel.offset_right = -44
	_panel.offset_bottom = -26
	add_child(_panel)

	var vbox := VBoxContainer.new()
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vbox.add_theme_constant_override("separation", 10)
	_panel.add_child(vbox)

	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 12)
	vbox.add_child(top)

	_title_lbl = Label.new()
	_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_lbl.add_theme_font_size_override("font_size", 26)
	_title_lbl.add_theme_color_override("font_color", Color(0.98, 0.85, 0.56))
	top.add_child(_title_lbl)

	_close_btn = Button.new()
	_close_btn.name = "BacklogCloseBtn"
	_close_btn.text = "返回"
	_close_btn.custom_minimum_size = Vector2(116, 48)
	_close_btn.pressed.connect(close_modal)
	top.add_child(_close_btn)

	_scroll = ScrollContainer.new()
	_scroll.name = "BacklogScroll"
	_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vbox.add_child(_scroll)

	_list_box = VBoxContainer.new()
	_list_box.name = "BacklogList"
	_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list_box.add_theme_constant_override("separation", 10)
	_scroll.add_child(_list_box)

func _refresh() -> void:
	_title_lbl.text = UiTheme.tr_text(_lang, "剧情履历 (支持语音重播)", "バックログ (ボイス再生対応)")
	_close_btn.text = UiTheme.tr_text(_lang, "返回", "戻る")
	for c in _list_box.get_children():
		c.queue_free()
	if _engine == null:
		return
	var raw := str(_engine.call("get_backlog_json"))
	var parsed: Variant = JSON.parse_string(raw)
	if not (parsed is Array) or parsed.is_empty():
		var empty_lbl := Label.new()
		empty_lbl.text = UiTheme.tr_text(_lang, "暂无履历记录", "まだバックログはありません")
		empty_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		empty_lbl.add_theme_font_size_override("font_size", 22)
		empty_lbl.add_theme_color_override("font_color", Color(0.76, 0.72, 0.70))
		empty_lbl.custom_minimum_size = Vector2(0, 120)
		empty_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		_list_box.add_child(empty_lbl)
		return

	for entry in parsed:
		if not (entry is Dictionary):
			continue
		var card := PanelContainer.new()
		card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		card.add_theme_stylebox_override(
			"panel",
			UiTheme.make_panel_box(Color(0.11, 0.08, 0.14, 0.92), Color(0.50, 0.37, 0.24, 0.72), 6, 12)
		)
		var row := HBoxContainer.new()
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_theme_constant_override("separation", 12)
		card.add_child(row)

		var txt_box := VBoxContainer.new()
		txt_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		txt_box.add_theme_constant_override("separation", 4)
		row.add_child(txt_box)

		var spk := str(entry.get("speaker", ""))
		if not spk.is_empty():
			var spk_lbl := Label.new()
			spk_lbl.text = "【%s】" % spk
			spk_lbl.add_theme_font_size_override("font_size", 19)
			spk_lbl.add_theme_color_override("font_color", Color(1.0, 0.84, 0.50))
			txt_box.add_child(spk_lbl)

		var rtl := RichTextLabel.new()
		rtl.bbcode_enabled = true
		rtl.fit_content = true
		rtl.scroll_active = false
		rtl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		rtl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		rtl.add_theme_font_size_override("normal_font_size", 21)
		rtl.add_theme_color_override("default_color", Color(0.96, 0.95, 0.92))
		rtl.text = str(entry.get("bbcode_text", entry.get("text", "")))
		txt_box.add_child(rtl)

		var vid: Variant = entry.get("voice_id", null)
		if vid != null and not str(vid).is_empty():
			var vbtn := Button.new()
			vbtn.text = UiTheme.tr_text(_lang, "语音", "再生")
			vbtn.custom_minimum_size = Vector2(96, 48)
			vbtn.pressed.connect(func(): replay_voice_requested.emit(str(vid)))
			row.add_child(vbtn)

		_list_box.add_child(card)

	await get_tree().process_frame
	if _scroll != null and _scroll.get_v_scroll_bar() != null:
		_scroll.scroll_vertical = int(_scroll.get_v_scroll_bar().max_value)
