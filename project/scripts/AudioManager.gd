class_name AudioManager
extends Node
## 无状态音轨执行器：消费来自 Rust `GdIronEngine` 的音频事件与按需 `pread` Ogg 流，
## 支持 BGM 淡入淡出、双通道循环 H-SE、普通 SE、以及 8 组角色独立语音音量调节。

var _engine: Object = null
var _bgm: AudioStreamPlayer
var _se: AudioStreamPlayer
var _hse1: AudioStreamPlayer
var _hse2: AudioStreamPlayer
var _voice: AudioStreamPlayer
var _bgm_tween: Tween = null

var _bgm_vol: float = 0.75
var _se_vol: float = 0.85
var _voice_vol: float = 1.0
var _chara_voice_vols: Array[float] = [1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0]
var _current_voice_chara_idx: int = -1

func _ready() -> void:
	_bgm = _mk_player("BgmPlayer")
	_se = _mk_player("SePlayer")
	_hse1 = _mk_player("HSe1Player")
	_hse2 = _mk_player("HSe2Player")
	_voice = _mk_player("VoicePlayer")

func bind_engine(engine: Object) -> void:
	_engine = engine

## 严格按原盘 `_system` `[CHARACTER]` 表映射角色语音通道索引：
## 0=ティリアナ(c01), 1=コレンティーナ(c02), 2=ジュン(c03), 3=ユイ(c04),
## 4=イヨ(c05), 5=ノエル(c07), 6=ナヴァーリ(c06), 7=その他(etc/其余)。
static func resolve_chara_index(voice_id: String) -> int:
	var low := voice_id.strip_edges().to_lower()
	if low.begins_with("vic/"):
		low = low.substr(4)
	if low.begins_with("c01"):
		return 0
	if low.begins_with("c02"):
		return 1
	if low.begins_with("c03"):
		return 2
	if low.begins_with("c04"):
		return 3
	if low.begins_with("c05"):
		return 4
	if low.begins_with("c07"):
		return 5
	if low.begins_with("c06"):
		return 6
	return 7

func apply_volumes(bgm: float, se: float, voice: float, chara_vols: Array = []) -> void:
	_bgm_vol = clampf(bgm, 0.0, 1.0)
	_se_vol = clampf(se, 0.0, 1.0)
	_voice_vol = clampf(voice, 0.0, 1.0)
	if chara_vols.size() >= 8:
		for i in range(8):
			_chara_voice_vols[i] = clampf(float(chara_vols[i]), 0.0, 1.0)
	if _bgm_tween == null or not _bgm_tween.is_running():
		_bgm.volume_db = _to_db(_bgm_vol)
	_se.volume_db = _to_db(_se_vol)
	_hse1.volume_db = _to_db(_se_vol)
	_hse2.volume_db = _to_db(_se_vol)
	var mult := 1.0
	if _current_voice_chara_idx >= 0 and _current_voice_chara_idx < 8:
		mult = _chara_voice_vols[_current_voice_chara_idx]
	_voice.volume_db = _to_db(_voice_vol * mult)

func handle_event(ev: Dictionary) -> void:
	if _engine == null:
		return
	var typ := str(ev.get("type", ""))
	match typ:
		"play_bgm":
			play_bgm(str(ev.get("track_id", "")), int(ev.get("fade_ms", 0)), true)
		"stop_bgm":
			stop_bgm()
		"fade_bgm":
			fade_out_bgm(int(ev.get("fade_ms", 500)))
		"play_se":
			play_se(str(ev.get("name", "")))
		"stop_se":
			_se.stop()
		"play_hse":
			play_hse(int(ev.get("channel", 1)), str(ev.get("name", "")))
		"stop_hse":
			stop_hse(int(ev.get("channel", 1)))
		"play_voice":
			play_voice(str(ev.get("voice_id", "")))
		"stop_all_audio":
			stop_all()

func play_bgm(track_id: String, fade_ms: int = 0, loop_enabled: bool = true) -> void:
	if _engine == null or track_id.is_empty():
		return
	var stream: Variant = _engine.call("load_bgm_stream", track_id, loop_enabled)
	if stream == null:
		return
	_kill_tween()
	_bgm.stream = stream
	var target_db := _to_db(_bgm_vol)
	if fade_ms > 50 and _bgm_vol > 0.001:
		_bgm.volume_db = -40.0
		_bgm.play()
		_bgm_tween = create_tween()
		_bgm_tween.tween_property(_bgm, "volume_db", target_db, clampf(fade_ms / 1000.0, 0.05, 5.0))
	else:
		_bgm.volume_db = target_db
		_bgm.play()

func stop_bgm() -> void:
	_kill_tween()
	_bgm.stop()
	_bgm.stream = null

func fade_out_bgm(fade_ms: int) -> void:
	_kill_tween()
	if not _bgm.playing:
		return
	_bgm_tween = create_tween()
	_bgm_tween.tween_property(_bgm, "volume_db", -50.0, clampf(fade_ms / 1000.0, 0.05, 5.0))
	_bgm_tween.tween_callback(Callable(self, "stop_bgm"))

func play_se(se_name: String) -> void:
	if _engine == null or se_name.is_empty():
		return
	var stream: Variant = _engine.call("load_se_stream", se_name)
	if stream == null:
		return
	_se.stream = stream
	_se.volume_db = _to_db(_se_vol)
	_se.play()

func play_hse(channel: int, hse_name: String) -> void:
	if _engine == null or hse_name.is_empty():
		return
	var stream: Variant = _engine.call("load_hse_stream", hse_name)
	if stream == null:
		return
	var player := _hse2 if channel == 2 else _hse1
	player.stream = stream
	player.volume_db = _to_db(_se_vol)
	player.play()

func stop_hse(channel: int) -> void:
	if channel == 2:
		_hse2.stop()
		_hse2.stream = null
	else:
		_hse1.stop()
		_hse1.stream = null

func play_voice(voice_id: String) -> void:
	if _engine == null or voice_id.is_empty():
		return
	var chara_idx := resolve_chara_index(voice_id)
	_current_voice_chara_idx = chara_idx
	var eff_vol := _voice_vol * _chara_voice_vols[chara_idx]
	_voice.stop()
	if eff_vol <= 0.001:
		return
	var stream: Variant = _engine.call("load_voice_stream", voice_id)
	if stream == null:
		return
	_voice.stream = stream
	_voice.volume_db = _to_db(eff_vol)
	_voice.play()

func stop_voice() -> void:
	_voice.stop()

func is_voice_playing() -> bool:
	return _voice.playing

func stop_all() -> void:
	stop_bgm()
	_se.stop()
	_hse1.stop()
	_hse2.stop()
	_voice.stop()

func set_paused_all(paused: bool) -> void:
	_bgm.stream_paused = paused
	_se.stream_paused = paused
	_hse1.stream_paused = paused
	_hse2.stream_paused = paused
	_voice.stream_paused = paused

func _mk_player(node_name: String) -> AudioStreamPlayer:
	var p := AudioStreamPlayer.new()
	p.name = node_name
	add_child(p)
	return p

func _kill_tween() -> void:
	if _bgm_tween != null and _bgm_tween.is_valid():
		_bgm_tween.kill()
	_bgm_tween = null

static func _to_db(v: float) -> float:
	if v <= 0.001:
		return -80.0
	return linear_to_db(v)
