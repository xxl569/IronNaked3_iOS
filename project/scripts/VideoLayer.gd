class_name VideoLayer
extends Control
## 跨平台统一视频叠层抽象：
## - Windows 本地联调桩：加载离线 `movies_stub/<id>.webp` 首帧 + `movies_stub/<id>.ogg` 独立音轨 + 30fps 心跳，零 FFmpeg 依赖；
## - iOS 真机端：自动探测挂载原生 `AvPlayerVideoBridge` (AVPlayerItemVideoOutput 32BGRA 抽帧复用纹理)。

var _assets_dir: String = ""
var _active_video_id: String = ""
var _paused: bool = false
var _volume_linear: float = 0.9
var _stub_heartbeat_acc: float = 0.0
var _stub_frame_ticks: int = 0

var _frame_rect: TextureRect
var _badge_label: Label
var _audio_player: AudioStreamPlayer
var _ios_bridge: Object = null

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	visible = false

	_frame_rect = TextureRect.new()
	_frame_rect.name = "VideoFrameRect"
	_frame_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_frame_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_frame_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_frame_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	add_child(_frame_rect)

	_badge_label = Label.new()
	_badge_label.name = "VideoStubBadge"
	_badge_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_badge_label.position = Vector2(16, 12)
	_badge_label.add_theme_font_size_override("font_size", 14)
	_badge_label.add_theme_color_override("font_color", Color(1.0, 0.92, 0.65, 0.85))
	_badge_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.9))
	_badge_label.add_theme_constant_override("outline_size", 3)
	add_child(_badge_label)

	_audio_player = AudioStreamPlayer.new()
	_audio_player.name = "VideoStubAudio"
	add_child(_audio_player)

	# 预留 M1.5/M3 iOS 原生 AVPlayerItemVideoOutput 插件自动探测挂点
	if ClassDB.class_exists("IronAvVideoBridge"):
		_ios_bridge = ClassDB.instantiate("IronAvVideoBridge")

func configure_assets_dir(dir: String) -> void:
	_assets_dir = dir

func play_loop(video_id: String, loop_play: bool = true) -> void:
	if video_id.is_empty():
		stop()
		return
	_active_video_id = video_id
	_paused = false
	_stub_heartbeat_acc = 0.0
	_stub_frame_ticks = 0
	visible = true

	# iOS 原生硬解分支
	if _ios_bridge != null:
		_frame_rect.texture = null
		var mp4_path := _assets_dir.path_join("movies").path_join("%s.mp4" % video_id)
		if _ios_bridge.has_method("set_volume"):
			_ios_bridge.call("set_volume", _volume_linear)
		if _ios_bridge.has_method("play_loop"):
			_ios_bridge.call("play_loop", mp4_path, loop_play)
			_badge_label.visible = false
			return

	# Windows 联调桩：优先查 <assets_dir>/movies_stub，若指向纯净 iOS 资源包则自动回退本地桩目录
	var stub_dir := _assets_dir.path_join("movies_stub")
	if not DirAccess.dir_exists_absolute(stub_dir):
		stub_dir = "U:/anti/yz/temp/iron_naked3_assets/movies_stub"
	var webp_path := stub_dir.path_join("%s.webp" % video_id)
	if FileAccess.file_exists(webp_path):
		var img := Image.new()
		var err := img.load(webp_path)
		if err == OK:
			var tex := ImageTexture.create_from_image(img)
			_frame_rect.texture = tex
	else:
		_frame_rect.texture = null

	var ogg_path := stub_dir.path_join("%s.ogg" % video_id)
	_audio_player.stop()
	if FileAccess.file_exists(ogg_path):
		var raw := FileAccess.get_file_as_bytes(ogg_path)
		if raw.size() > 0:
			var stream := AudioStreamOggVorbis.load_from_buffer(raw)
			if stream != null:
				stream.loop = loop_play
				_audio_player.stream = stream
				_audio_player.volume_db = _linear_to_db_clamped(_volume_linear)
				_audio_player.play()

	_badge_label.visible = true
	_badge_label.text = "[PC Video Stub] %s.mp4 (loop=%s)" % [video_id, str(loop_play)]

func stop() -> void:
	_active_video_id = ""
	_paused = false
	visible = false
	_frame_rect.texture = null
	_audio_player.stop()
	_audio_player.stream = null
	if _ios_bridge != null and _ios_bridge.has_method("stop"):
		_ios_bridge.call("stop")

func set_volume(linear_vol: float) -> void:
	_volume_linear = clampf(linear_vol, 0.0, 1.0)
	_audio_player.volume_db = _linear_to_db_clamped(_volume_linear)
	if _ios_bridge != null and _ios_bridge.has_method("set_volume"):
		_ios_bridge.call("set_volume", _volume_linear)

func pause() -> void:
	if _active_video_id.is_empty():
		return
	_paused = true
	_audio_player.stream_paused = true
	if _ios_bridge != null and _ios_bridge.has_method("pause"):
		_ios_bridge.call("pause")

func resume() -> void:
	if _active_video_id.is_empty():
		return
	_paused = false
	_audio_player.stream_paused = false
	if _ios_bridge != null and _ios_bridge.has_method("resume"):
		_ios_bridge.call("resume")

func get_active_video_id() -> String:
	return _active_video_id

func get_stub_frame_ticks() -> int:
	return _stub_frame_ticks

func _process(delta: float) -> void:
	if not visible or _paused or _active_video_id.is_empty():
		return
	if _ios_bridge != null and _ios_bridge.has_method("poll_texture"):
		var tex: Variant = _ios_bridge.call("poll_texture")
		if tex is Texture2D:
			_frame_rect.texture = tex
		return
	# Windows 联调桩 30fps 心跳计数
	_stub_heartbeat_acc += delta
	if _stub_heartbeat_acc >= (1.0 / 30.0):
		_stub_heartbeat_acc = fmod(_stub_heartbeat_acc, 1.0 / 30.0)
		_stub_frame_ticks += 1

static func _linear_to_db_clamped(v: float) -> float:
	if v <= 0.001:
		return -80.0
	return linear_to_db(v)
