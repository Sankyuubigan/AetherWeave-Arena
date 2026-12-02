extends Node
## Хранилище персонажей игрока (MainMenu → CharacterSelect → MainArena).
##
## ССОТ данных: `user://characters.json`
##   { "characters": [ {id, name, skin_id, created_at} ], "last_character_id": "" }
## Реестр скинов: `res://Data/skins.json` (id, display_name, scene, preview).
##
## Автолоад достаём по пути (`/root/CharacterStore`), а не по имени: check_parse
## грузит скрипты по одному, и голая ссылка на имя автолоада не компилируется.
##
## `menu_flow` — сессия начата из MainMenu. Прямой запуск `Scenes/MainArena.tscn`
## для отладки меню не проходит → PlayerController оставляет скин по умолчанию
## (требование ТЗ). `active_skin_id` — скин выбранного персонажа для локального
## игрока ("" = дефолтный скин player.tscn).

const CHARACTERS_PATH := "user://characters.json"
const SKINS_PATH := "res://Data/skins.json"
const NAME_MAX := 24

var menu_flow := false
var active_skin_id := ""

var _characters: Array = []
var _last_id := ""
var _skins: Array = []
var _loaded := false

func _ready() -> void:
	_load()

## ── Сессия ─────────────────────────────────────────────────────────────────

## MainMenu._ready: с этого момента скин выбранного персонажа применяется.
func begin_menu_flow() -> void:
	menu_flow = true

## Скин для локального игрока ("" — дефолтный). Вне menu_flow всегда "".
## Скин, которого больше нет в реестре, тоже даёт "": иначе PlayerBuilder
## молча упал бы в дефолтную модель без следов в логе (предупреждение уже
## выдано при загрузке в _normalize).
func get_active_skin_id() -> String:
	if not menu_flow or active_skin_id == "":
		return ""
	if get_skin(active_skin_id).is_empty():
		return ""
	return active_skin_id

## ── Персонажи ──────────────────────────────────────────────────────────────

func get_characters() -> Array:
	_ensure_loaded()
	return _characters.duplicate(true)

func get_character(id: String) -> Dictionary:
	_ensure_loaded()
	for c in _characters:
		if String(c.get("id", "")) == id:
			return (c as Dictionary).duplicate(true)
	return {}

func get_last_character_id() -> String:
	_ensure_loaded()
	return _last_id

## Выбрать персонажа (список/превью): запоминает last_character_id и его скин.
func set_active_character(id: String) -> void:
	_ensure_loaded()
	var c := get_character(id)
	if c.is_empty():
		return
	_last_id = id
	active_skin_id = String(c.get("skin_id", ""))
	_save()

## Создать персонажа. Возвращает {"ok": bool, "error": String, "character": Dictionary}.
func create_character(name: String, skin_id: String) -> Dictionary:
	_ensure_loaded()
	var n := name.strip_edges()
	if n == "":
		return {"ok": false, "error": "Имя не может быть пустым", "character": {}}
	if n.length() > NAME_MAX:
		return {"ok": false, "error": "Имя длиннее %d символов" % NAME_MAX, "character": {}}
	if get_skin(skin_id).is_empty():
		return {"ok": false, "error": "Неизвестный скин: %s" % skin_id, "character": {}}
	for c in _characters:
		if String(c.get("name", "")).to_lower() == n.to_lower():
			return {"ok": false, "error": "Персонаж с таким именем уже есть", "character": {}}
	var ch := {
		"id": _new_id(),
		"name": n,
		"skin_id": skin_id,
		"created_at": Time.get_datetime_string_from_system(true),
	}
	_characters.append(ch)
	_last_id = String(ch["id"])
	active_skin_id = skin_id
	_save()
	return {"ok": true, "error": "", "character": ch.duplicate(true)}

## Удалить персонажа. Если удалили выбранного — выбираем первого из оставшихся.
func delete_character(id: String) -> void:
	_ensure_loaded()
	for i in _characters.size():
		if String(_characters[i].get("id", "")) == id:
			_characters.remove_at(i)
			break
	if _last_id == id:
		if _characters.is_empty():
			_last_id = ""
			active_skin_id = ""
		else:
			_last_id = String(_characters[0].get("id", ""))
			active_skin_id = String(_characters[0].get("skin_id", ""))
	_save()

## ── Скины ──────────────────────────────────────────────────────────────────

func get_skins() -> Array:
	_ensure_loaded()
	return _skins.duplicate(true)

func get_skin(skin_id: String) -> Dictionary:
	_ensure_loaded()
	for s in _skins:
		if String(s.get("id", "")) == skin_id:
			return (s as Dictionary).duplicate(true)
	return {}

func get_skin_scene_path(skin_id: String) -> String:
	return String(get_skin(skin_id).get("scene", ""))

## ── Загрузка / сохранение ──────────────────────────────────────────────────

func _ensure_loaded() -> void:
	if not _loaded:
		_load()

func _load() -> void:
	_loaded = true
	_skins = _load_skins()
	_characters = []
	_last_id = ""
	var f := FileAccess.open(CHARACTERS_PATH, FileAccess.READ)
	if f == null:
		return
	var text := f.get_as_text()
	f.close()
	var data = JSON.parse_string(text)
	if not (data is Dictionary):
		_quarantine_corrupt("битый JSON")
		return
	var arr = data.get("characters", [])
	if arr is Array:
		for c in arr:
			if c is Dictionary and String(c.get("id", "")) != "":
				_characters.append(_normalize(c))
	_last_id = String(data.get("last_character_id", ""))
	if _last_id != "" and get_character(_last_id).is_empty():
		_last_id = ""

func _load_skins() -> Array:
	var out: Array = []
	var f := FileAccess.open(SKINS_PATH, FileAccess.READ)
	if f == null:
		push_error("[CharacterStore] нет реестра скинов %s" % SKINS_PATH)
		return out
	var text := f.get_as_text()
	f.close()
	var data = JSON.parse_string(text)
	if not (data is Dictionary):
		push_error("[CharacterStore] битый JSON в %s" % SKINS_PATH)
		return out
	var arr = data.get("skins", [])
	if arr is Array:
		for s in arr:
			if s is Dictionary and String(s.get("id", "")) != "":
				out.append(s)
	return out

func _save() -> void:
	var f := FileAccess.open(CHARACTERS_PATH, FileAccess.WRITE)
	if f == null:
		push_error("[CharacterStore] не удалось записать %s" % CHARACTERS_PATH)
		return
	f.store_string(JSON.stringify({
		"characters": _characters,
		"last_character_id": _last_id,
	}, "\t"))
	f.close()

func _normalize(c: Dictionary) -> Dictionary:
	var skin_id := String(c.get("skin_id", ""))
	if skin_id != "" and get_skin(skin_id).is_empty():
		# Скин убрали из реестра: персонаж остаётся, но играть им нельзя —
		# превью/арена молча дали бы дефолтную модель. Честно логируем.
		push_warning("[CharacterStore] персонаж «%s» ссылается на неизвестный скин «%s»" % [
			String(c.get("name", "")), skin_id])
	return {
		"id": String(c.get("id", "")),
		"name": String(c.get("name", "")),
		"skin_id": skin_id,
		"created_at": String(c.get("created_at", "")),
	}

## Битый файл НЕ затираем следующим _save(): усечение = потеря персонажей.
## Переименовываем в user://characters.corrupt-<unix>.json и начинаем с чистого.
func _quarantine_corrupt(reason: String) -> void:
	var backup := "user://characters.corrupt-%d.json" % int(Time.get_unix_time_from_system())
	var err := DirAccess.rename_absolute(
		ProjectSettings.globalize_path(CHARACTERS_PATH),
		ProjectSettings.globalize_path(backup))
	if err != OK:
		push_error("[CharacterStore] %s в %s, переименовать не удалось (%s) — файл оставлен как есть" % [
			reason, CHARACTERS_PATH, error_string(err)])
		return
	push_error("[CharacterStore] %s в %s — сохранён как %s, начинаем с пустого списка" % [
		reason, CHARACTERS_PATH, backup])

func _new_id() -> String:
	var base := "ch_%d" % int(Time.get_unix_time_from_system())
	var id := base
	var n := 1
	while not get_character(id).is_empty():
		n += 1
		id = "%s_%d" % [base, n]
	return id
