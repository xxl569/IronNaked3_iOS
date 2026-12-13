class_name UiTheme
extends RefCounted
## 统一中/日双语字体（支持黑体/明朝/圆体 3 档热切）与原版暗红烫金风格 UI 样式构建器。

static func build_cjk_font(font_style: int = 0) -> SystemFont:
	var sf := SystemFont.new()
	match font_style:
		1:
			# 明朝 / 衬线风格（贴近 PC 原版 ＭＳ 明朝）
			sf.font_names = PackedStringArray([
				"SimSun",
				"NSimSun",
				"Songti SC",
				"Hiragino Mincho ProN",
				"MS Mincho",
				"Yu Mincho",
				"Noto Serif CJK SC",
				"Microsoft YaHei UI",
				"PingFang SC",
			])
		2:
			# 圆体 / 楷体柔体风格
			sf.font_names = PackedStringArray([
				"YouYuan",
				"STKaiti",
				"KaiTi",
				"Hiragino Maru Gothic ProN",
				"PingFang SC",
				"Microsoft YaHei UI",
				"Yu Gothic UI",
			])
		_:
			# 默认无衬线黑体（高可读性，4.7 寸屏最清晰）
			sf.font_names = PackedStringArray([
				"Microsoft YaHei UI",
				"Microsoft YaHei",
				"PingFang SC",
				"Hiragino Sans",
				"Yu Gothic UI",
				"Noto Sans CJK SC",
				"SimHei",
			])
	sf.subpixel_positioning = TextServer.SUBPIXEL_POSITIONING_AUTO
	return sf

static func build_theme(font_style: int = 0) -> Theme:
	var th := Theme.new()
	var font := build_cjk_font(font_style)
	th.default_font = font
	th.default_font_size = 20

	var btn_normal := StyleBoxFlat.new()
	btn_normal.bg_color = Color(0.11, 0.08, 0.12, 0.90)
	btn_normal.border_color = Color(0.76, 0.56, 0.30, 0.85)
	btn_normal.set_border_width_all(2)
	btn_normal.set_corner_radius_all(8)
	btn_normal.set_content_margin_all(10)

	var btn_hover := btn_normal.duplicate()
	btn_hover.bg_color = Color(0.28, 0.11, 0.16, 0.95)
	btn_hover.border_color = Color(0.96, 0.78, 0.42, 1.0)

	var btn_pressed := btn_normal.duplicate()
	btn_pressed.bg_color = Color(0.45, 0.14, 0.18, 0.98)
	btn_pressed.border_color = Color(1.0, 0.88, 0.56, 1.0)

	var btn_disabled := btn_normal.duplicate()
	btn_disabled.bg_color = Color(0.08, 0.08, 0.10, 0.55)
	btn_disabled.border_color = Color(0.35, 0.32, 0.36, 0.45)

	th.set_stylebox("normal", "Button", btn_normal)
	th.set_stylebox("hover", "Button", btn_hover)
	th.set_stylebox("pressed", "Button", btn_pressed)
	th.set_stylebox("focus", "Button", btn_hover)
	th.set_stylebox("disabled", "Button", btn_disabled)
	th.set_color("font_color", "Button", Color(0.97, 0.95, 0.90))
	th.set_color("font_hover_color", "Button", Color(1.0, 0.92, 0.68))
	th.set_color("font_pressed_color", "Button", Color(1.0, 0.96, 0.80))
	th.set_color("font_disabled_color", "Button", Color(0.55, 0.52, 0.55))

	var panel_sb := StyleBoxFlat.new()
	panel_sb.bg_color = Color(0.07, 0.05, 0.09, 0.94)
	panel_sb.border_color = Color(0.74, 0.55, 0.30, 0.90)
	panel_sb.set_border_width_all(2)
	panel_sb.set_corner_radius_all(10)
	panel_sb.set_content_margin_all(14)
	th.set_stylebox("panel", "PanelContainer", panel_sb)

	return th

static func make_panel_box(bg: Color, border: Color, radius: int = 8, margin: int = 10) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.border_color = border
	sb.set_border_width_all(2)
	sb.set_corner_radius_all(radius)
	sb.set_content_margin_all(margin)
	return sb

static func tr_text(lang: String, cn: String, jp: String) -> String:
	return jp if lang == "jp" else cn
