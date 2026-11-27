class_name LocalProfileStore
extends RefCounted
## Оффлайн-хранилище профиля (SPEC §В3): user://profiles/offline_profile.json.
## Совместимо с прежним PlayerSession (unlocked_skills/skill_points/bar) —
## старые сохранения читаются как есть. Онлайн-хранилища (Steam/серверные
## профили) реализуются отдельными классами с тем же интерфейсом.

const DIR := "user://profiles"
const PATH := "user://profiles/offline_profile.json"

static func save(record: PlayerRecord) -> bool:
	if record == null:
		return false
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(DIR))
	var f := FileAccess.open(PATH, FileAccess.WRITE)
	if f == null:
		push_warning("LocalProfileStore: не могу записать %s" % PATH)
		return false
	f.store_string(JSON.stringify(record.to_dict(), "\t"))
	f.close()
	return true

static func load_record() -> PlayerRecord:
	if not FileAccess.file_exists(PATH):
		var fresh := PlayerRecord.new()
		fresh.peer_id = 1
		return fresh
	var f := FileAccess.open(PATH, FileAccess.READ)
	if f == null:
		return PlayerRecord.new()
	var text := f.get_as_text()
	f.close()
	var parsed = JSON.parse_string(text)
	if not (parsed is Dictionary):
		push_warning("LocalProfileStore: битый %s — стартуем с чистого профиля" % PATH)
		return PlayerRecord.new()
	return PlayerRecord.from_dict(parsed)

static func has_profile() -> bool:
	return FileAccess.file_exists(PATH)
