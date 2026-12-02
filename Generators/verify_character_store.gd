extends SceneTree
## Гейт хранилища персонажей: битый user://characters.json НЕ затирается
## следующим _save(), а уезжает в user://characters.corrupt-<unix>.json.
## Реальный файл пользователя сохраняется и возвращается на место.
##
## Запуск:
##   godot --headless --path <worktree> -s res://Generators/verify_character_store.gd
## Код выхода 0 = PASS, 1 = FAIL.

const STORE := "res://Logic/CharacterStore.gd"
const FILE := "user://characters.json"
const CORRUPT_PREFIX := "characters.corrupt-"

func _init() -> void:
	var fails: Array[String] = []
	var backup := _read_bytes(FILE)
	_cleanup_corrupts()

	# 1) Кладём заведомо битый JSON и грузим хранилище.
	_write_text(FILE, "{ это не json ,,, ")
	var store = load(STORE).new()
	var chars = store.get_characters()
	if not (chars is Array) or not (chars as Array).is_empty():
		fails.append("битый файл дал непустой список персонажей")
	else:
		print("OK   битый файл → пустой список персонажей")

	# 2) Файл должен быть переименован, а не оставлен на месте.
	var corrupts := _find_corrupts()
	if corrupts.is_empty():
		fails.append("битый файл не переименован в %s<unix>.json" % CORRUPT_PREFIX)
	else:
		print("OK   битый файл сохранён как %s" % corrupts[0])
	if FileAccess.file_exists(FILE):
		fails.append("битый characters.json остался на месте — следующий _save() его усечёт")
	else:
		print("OK   битый characters.json убран с рабочего пути")

	# 3) Дальше хранилище работает нормально и пишет валидный файл.
	var res = store.create_character("Тест-Коррапт", "Ch24_nonPBR")
	if not (res is Dictionary) or not bool((res as Dictionary).get("ok", false)):
		fails.append("после карантина не удалось создать персонажа: %s" % str(res))
	else:
		print("OK   после карантина персонаж создан")
	var after := _read_text(FILE)
	if after == "" or JSON.parse_string(after) == null:
		fails.append("новый characters.json не записан или битый")
	else:
		print("OK   новый characters.json валиден")
	store.free()

	# 4) Возвращаем данные пользователя как было.
	_cleanup_corrupts()
	if backup.is_empty():
		DirAccess.remove_absolute(ProjectSettings.globalize_path(FILE))
	else:
		_write_bytes(FILE, backup)

	if fails.is_empty():
		print("VERIFY PASS: битый characters.json уходит в карантин, данные не теряются")
		quit(0)
	else:
		for f in fails:
			printerr("FAIL: %s" % f)
		print("VERIFY FAIL: %d проблем" % fails.size())
		quit(1)

func _read_bytes(path: String) -> PackedByteArray:
	if not FileAccess.file_exists(path):
		return PackedByteArray()
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return PackedByteArray()
	var data := f.get_buffer(f.get_length())
	f.close()
	return data

func _write_bytes(path: String, data: PackedByteArray) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		printerr("FAIL: не удалось записать %s" % path)
		return
	f.store_buffer(data)
	f.close()

func _read_text(path: String) -> String:
	return _read_bytes(path).get_string_from_utf8()

func _write_text(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		printerr("FAIL: не удалось записать %s" % path)
		return
	f.store_string(text)
	f.close()

func _find_corrupts() -> Array[String]:
	var out: Array[String] = []
	var dir := DirAccess.open("user://")
	if dir == null:
		return out
	for name in dir.get_files():
		if String(name).begins_with(CORRUPT_PREFIX):
			out.append(String(name))
	return out

func _cleanup_corrupts() -> void:
	for name in _find_corrupts():
		DirAccess.remove_absolute(ProjectSettings.globalize_path("user://" + name))
