extends SceneTree
## Гейт В3 (ССОТ «24.11.26 Кооператив (сеть).md»): единый PlayerRecord +
## персист профиля между запусками. Без сети (локальный roundtrip — первый
## шаг диагностики, урок N4): PlayerSession.record → LocalProfileStore
## (user://profiles/offline_profile.json) → load_record → restore.
##   godot --headless -s res://Generators/probe_b3_profile_persist.gd
## Реальный профиль юзера БЭКАПИТСЯ в память до теста и восстанавливается
## после (файл юзера не трогаем).
## EXIT 0 = PASS.

const PROF := "user://profiles/offline_profile.json"

var _fails := 0

func _ck(cond: bool, label: String) -> void:
	if cond:
		print("  PASS  %s" % label)
	else:
		_fails += 1
		print("  FAIL  %s" % label)

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	print("=== PROBE: В3 persist PlayerRecord/LocalProfileStore ===")
	await process_frame

	var ps = root.get_node_or_null("PlayerSession")
	var nm = root.get_node_or_null("NetworkManager")
	if ps == null or nm == null:
		print("FAIL: нет автолоадов PlayerSession/NetworkManager")
		quit(1)
		return

	# ── Бэкап реального профиля юзера ──────────────────────────────────────
	# Гейт записи снят: этот пробник ТЕСТИРУЕТ запись профиля в диск; файл
	# юзера защищён бэкапом/восстановлением (низ этого файла).
	ps.save_enabled = true
	var had := FileAccess.file_exists(PROF)
	var backup := PackedByteArray()
	if had:
		backup = FileAccess.get_file_as_bytes(PROF)
		print("  [probe] бэкап профиля: %d байт" % backup.size())
	# Чистый старт: PlayerSession._ready уже мог загрузить реальный профиль —
	# сбрасываем в фабричное состояние и удаляем файл.
	ps.record = PlayerRecord.new()
	ps.has_state = false
	ps.unlocked_skills = {}
	ps.skill_points = 50
	ps.bar = []
	if had:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(PROF))
	_ck(not FileAccess.file_exists(PROF), "профиль-файл отсутствует на старте (чистый запуск)")

	# ── Dummy-игрок: runtime-скрипты (Node.set на голом Node молчит) ──────
	var script_a := GDScript.new()
	script_a.source_code = "extends Node\nvar unlocked_skills: Dictionary = {\"fireball\": true, \"meteor\": true}\nvar skill_points: int = 33\n"
	script_a.reload()
	var script_b := GDScript.new()
	script_b.source_code = """
extends Node
var slots: Array = []
var _idx: int = 0
func set_skill(id: String) -> void:
	if _idx < slots.size():
		slots[_idx]["skill_id"] = id
	_idx += 1
"""
	script_b.reload()

	var player1 := Node.new()
	player1.set_script(script_a)
	var bar1 := Node.new()
	bar1.name = "ActionBar"
	bar1.set_script(script_b)
	bar1.slots = [{"skill_id": "fireball"}, {"skill_id": "meteor"}]
	player1.add_child(bar1)
	root.add_child(player1)

	# ── 1. capture → record + файл на диске ────────────────────────────────
	ps.capture(player1)
	_ck(ps.has_state, "capture: has_state")
	_ck(ps.record.unlocked_skills == {"fireball": true, "meteor": true},
			"capture: record.unlocked_skills (fireball+meteor)")
	_ck(int(ps.record.skill_points) == 33, "capture: record.skill_points = 33")
	_ck(ps.record.equipped_bar == ["fireball", "meteor"],
			"capture: record.equipped_bar из ActionBar.slots")
	_ck(int(ps.record.peer_id) == 1, "capture: оффлайн peer_id = 1")
	_ck(ps.unlocked_skills == ps.record.unlocked_skills and int(ps.skill_points) == 33,
			"capture: зеркала обновлены из record")
	_ck(FileAccess.file_exists(PROF), "LocalProfileStore: файл записан на диск")

	# ── 2. load_record: roundtrip через JSON ───────────────────────────────
	var loaded := LocalProfileStore.load_record()
	_ck(loaded != null and loaded != ps.record, "load_record: отдельный инстанс")
	_ck(loaded != null and loaded.unlocked_skills == {"fireball": true, "meteor": true},
			"load_record: unlocked_skills roundtrip")
	_ck(loaded != null and int(loaded.skill_points) == 33, "load_record: skill_points roundtrip")
	_ck(loaded != null and loaded.equipped_bar == ["fireball", "meteor"],
			"load_record: equipped_bar roundtrip")
	_ck(loaded != null and int(loaded.peer_id) == 1, "load_record: peer_id roundtrip")

	# ── 3. restore: мерж в НОВЫЙ инстанс игрока ────────────────────────────
	var script_c := GDScript.new()
	script_c.source_code = "extends Node\nvar unlocked_skills: Dictionary = {\"fireball\": false, \"icebolt\": false}\nvar skill_points: int = 7\n"
	script_c.reload()
	var player2 := Node.new()
	player2.set_script(script_c)
	root.add_child(player2)
	ps.restore(player2)
	_ck(bool(player2.unlocked_skills.get("fireball", false)), "restore: fireball=true из record")
	_ck(not player2.unlocked_skills.has("meteor"), "restore: meteor отсутствует в ключах — скип (чужой id)")
	_ck(player2.unlocked_skills.get("icebolt") == false, "restore: icebolt не тронут")
	_ck(int(player2.skill_points) == 33, "restore: skill_points = 33")
	# БАГ 29.11.26 «умения пропадают при подключении»: equipped_bar должен
	# ехать в ActionBar, иначе новый сетевой игрок встаёт с пустой панелью.
	var bar2 := Node.new()
	bar2.name = "ActionBar"
	var script_b2 := GDScript.new()
	script_b2.source_code = script_b.source_code
	script_b2.reload()
	bar2.set_script(script_b2)
	bar2.slots = [{"skill_id": ""}, {"skill_id": ""}]
	player2.add_child(bar2)
	# player1 тоже «поглотил» первые два вызова set_skill при предыдущем restore
	# (там был player2 без ActionBar) — сбрасываем счётчик, чтобы проверить
	# именно восстановление панели, а не побочный эффект старого вызова.
	bar2.set("_idx", 0)
	ps.restore(player2)
	_ck(str((bar2.slots[0] as Dictionary).get("skill_id", "")) == "fireball",
			"restore: equipped_bar → ActionBar слот 0 (fireball)")
	_ck(str((bar2.slots[1] as Dictionary).get("skill_id", "")) == "meteor",
			"restore: equipped_bar → ActionBar слот 1 (meteor)")

	# ── 4. NetworkManager-реестр (без «if offline» в геймплее) ─────────────
	var rec1 = nm.get_player_record(1)
	_ck(rec1 == ps.record, "get_player_record(1): оффлайн-фолбэк на PlayerSession.record")
	var upd_fired := [false]
	nm.profile_updated.connect(func(_pid: int) -> void: upd_fired[0] = true)
	var rec5 := PlayerRecord.new()
	rec5.peer_id = 5
	rec5.skill_points = 9
	nm.set_player_record(5, rec5)
	_ck(upd_fired[0], "set_player_record: сигнал profile_updated")
	_ck(nm.get_player_record(5) == rec5, "get_player_record(5): реестр сессии")
	var left_fired := [false]
	nm.peer_left.connect(func(_pid: int) -> void: left_fired[0] = true)
	nm._on_peer_disconnected(5)
	_ck(left_fired[0], "_on_peer_disconnected: peer_left")
	_ck(nm.get_player_record(5) == null, "уход пира: запись вычищена из реестра")

	# ── Восстановление реального профиля юзера ─────────────────────────────
	# Спавнер пересоздал локального игрока при peer_left: при его _exit_tree
	# capture() снова пишет профиль-файл. Чистим ДО восстановления бэкапа —
	# ждём кадры, пока _exit_tree (и его capture) отработают.
	for grp in ["players", "player"]:
		for n in get_nodes_in_group(grp):
			n.queue_free()
	await process_frame
	await process_frame
	ps.record = PlayerRecord.new()  # сброс рантайма после чужих capture
	ps.has_state = false
	if had:
		var f := FileAccess.open(PROF, FileAccess.WRITE)
		if f != null:
			f.store_buffer(backup)
			f.close()
		_ck(FileAccess.get_file_as_bytes(PROF) == backup, "бэкап профиля юзера восстановлен байт-в-байт")
	elif FileAccess.file_exists(PROF):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(PROF))
		_ck(not FileAccess.file_exists(PROF), "тестовый профиль удалён (у юзера его не было)")

	print("В3 PERSIST GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)
