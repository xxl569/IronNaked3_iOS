class_name SaveStorage
extends RefCounted
## 磁盘存档与全局配置 I/O 助手（统一收口至 `user://saves/` 与 `user://global_data.json`）。
## 不缓存第二份业务状态，所有快照均直接透传给 Rust `GdIronEngine`。

const SAVE_DIR := "user://saves"
const GLOBAL_PATH := "user://global_data.json"
const MAX_SLOTS := 180
const SLOT_QUICK := 0
const SLOT_AUTO := -1

static func ensure_dir() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(SAVE_DIR))

static func slot_path(slot_id: int) -> String:
	if slot_id == SLOT_QUICK:
		return SAVE_DIR.path_join("quick.json")
	if slot_id == SLOT_AUTO:
		return SAVE_DIR.path_join("auto.json")
	return SAVE_DIR.path_join("slot_%03d.json" % slot_id)

static func write_slot(slot_id: int, json_str: String) -> bool:
	if json_str.is_empty():
		return false
	ensure_dir()
	var f := FileAccess.open(slot_path(slot_id), FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(json_str)
	f.close()
	return true

static func read_slot(slot_id: int) -> String:
	var p := slot_path(slot_id)
	if not FileAccess.file_exists(p):
		return ""
	return FileAccess.get_file_as_string(p)

static func read_slot_meta(slot_id: int) -> Dictionary:
	var raw := read_slot(slot_id)
	if raw.is_empty():
		return {}
	var parsed: Variant = JSON.parse_string(raw)
	if parsed is Dictionary and parsed.has("meta") and parsed["meta"] is Dictionary:
		return parsed["meta"]
	return {}

static func delete_slot(slot_id: int) -> void:
	var p := slot_path(slot_id)
	if FileAccess.file_exists(p):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(p))

static func save_global_json(json_str: String) -> void:
	if json_str.is_empty():
		return
	var f := FileAccess.open(GLOBAL_PATH, FileAccess.WRITE)
	if f != null:
		f.store_string(json_str)
		f.close()

static func load_global_json() -> String:
	if not FileAccess.file_exists(GLOBAL_PATH):
		return ""
	return FileAccess.get_file_as_string(GLOBAL_PATH)

static func now_timestamp() -> String:
	var dt := Time.get_datetime_dict_from_system()
	return "%04d-%02d-%02d %02d:%02d" % [
		int(dt.get("year", 2026)),
		int(dt.get("month", 1)),
		int(dt.get("day", 1)),
		int(dt.get("hour", 0)),
		int(dt.get("minute", 0)),
	]
