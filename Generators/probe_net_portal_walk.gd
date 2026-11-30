extends SceneTree
## Гейт 29.11.26: ВХОД в портал v2 в сети (жалоба юзера «в коопе не
## телепортирует, пустота + камера возвращается»). Два ENet-пира, порт 17864.
## Клиент переносит своё тело, сервер — свою копию; затем обе стороны
## синхронно замеряют, удержится ли позиция (борьба с netfox restore).
## Метрика горизонтальная (пола в -s-пробе нет). EXIT 0 = PASS обе стороны.

const PORT := 17864
const READY_FILE := "user://p2walk_ready.txt"
const SERVER_DONE := "user://p2walk_server_done.txt"
const CLIENT_DONE := "user://p2walk_client_done.txt"
const RING_DIST := 2.0

var _fails := 0
var _checks := 0
var _min_checks := 0

func _ck(cond: bool, label: String) -> void:
	_checks += 1
	if cond:
		print("  PASS  %s" % label)
	else:
		_fails += 1
		print("  FAIL  %s" % label)

func _init() -> void:
	call_deferred("_run")

func _wait_ms(ms: int) -> void:
	var deadline := Time.get_ticks_msec() + ms
	while Time.get_ticks_msec() < deadline:
		await process_frame

func _hz(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()

func _write(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_line(text)
		f.close()

func _wait_file(path: String, ms: int) -> bool:
	var p := ProjectSettings.globalize_path(path)
	var deadline := Time.get_ticks_msec() + ms
	while Time.get_ticks_msec() < deadline:
		if FileAccess.file_exists(p):
			return true
		await process_frame
	return false

func _read(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var s := f.get_line()
	f.close()
	return s

## Портал смотрит +Z наружу; вход перехватывает при переходе z +→−.
func _place_pair(player: Node3D) -> void:
	var tree := player.get_tree()
	var world: Node = tree.current_scene if tree and tree.current_scene else tree.root
	var pair := Node3D.new()
	pair.name = "WalkTestPair"
	world.add_child(pair)
	var ps = load("res://Logic/PortalNode2.gd")
	var p: Vector3 = player.global_position
	var a := Area3D.new()
	a.set_script(ps)
	pair.add_child(a)
	# Тело-болванка в -s-пробе не имеет коллизии — Area не детектит вход.
	# Зовём перенос напрямую, как это делает _physics_process при z +→−.
	a.global_transform = Transform3D(Basis(Vector3.UP, PI), p + Vector3(0, 0, -RING_DIST))
	var b := Area3D.new()
	b.set_script(ps)
	pair.add_child(b)
	b.global_transform = Transform3D(Basis(), p + Vector3(0, 0, RING_DIST * 4.0))
	a.call("build", Color(0.25, 0.85, 0.8), 0.0)
	b.call("build", Color(0.85, 0.4, 1.0), 3.1)
	a.partner = b
	b.partner = a
	a.call("_transfer", player)
	player.set_meta("walk_pair", pair)

func _run() -> void:
	var role := _arg("--role", "host")
	print("=== PROBE: вход в портал v2 в сети (%s) ===" % role)
	await process_frame
	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	if nm == null or spawner == null:
		print("FAIL: нет автолоадов")
		quit(1)
		return
	if role == "host":
		await _run_host(nm, spawner)
	else:
		await _run_client(nm, spawner)
	_ck(_checks >= _min_checks,
			"проба дошла до конца (%d/%d чеков)" % [_checks, _min_checks])
	print("PORTAL2 WALK GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

func _run_host(nm: Node, spawner: Node) -> void:
	_min_checks = 6
	for p in [READY_FILE, SERVER_DONE, CLIENT_DONE]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(p))
	var err: int = nm.host_game(PORT)
	_ck(err == OK, "хост поднят на %d" % PORT)
	if err != OK:
		return
	var w_deadline := Time.get_ticks_msec() + 40000
	while spawner.get_roster().size() < 2 and Time.get_ticks_msec() < w_deadline:
		await process_frame
	_ck(spawner.get_roster().size() >= 2, "клиент подключился")
	if spawner.get_roster().size() < 2:
		return
	var me = spawner.get_player(1)
	_ck(me != null, "хост-игрок есть")
	if me == null:
		return
	# Хост: перенос держится (authority-сервер и предсказание совпадают).
	var host_from: Vector3 = me.global_position
	_place_pair(me)
	await _wait_ms(2600)
	_ck(_hz(me.global_position, host_from) > 5.0,
		"хост: перенос ЗАКРЕПИЛСЯ (Δxz=%.2f м)" % _hz(me.global_position, host_from))
	# Клиент перенёс своего игрока и ждёт серверный state.
	var ready := await _wait_file(READY_FILE, 15000)
	_ck(ready, "клиент сообщил о переносе")
	if not ready:
		return
	var puppet: Node3D = null
	for peer_id in spawner.get_roster():
		if int(peer_id) != 1:
			puppet = spawner.get_player(peer_id)
	if puppet == null:
		_ck(false, "серверная копия клиента есть")
		return
	_ck(true, "серверная копия клиента есть")
	var copy_from: Vector3 = puppet.global_position
	_place_pair(puppet)
	await _wait_ms(2600)
	_ck(_hz(puppet.global_position, copy_from) > 5.0,
		"хост: копия клиента перенесена (Δxz=%.2f м)" % _hz(puppet.global_position, copy_from))
	_write(SERVER_DONE, "%f,%f,%f" % [puppet.global_position.x, puppet.global_position.y, puppet.global_position.z])
	# Клиент сверяет свою позицию с серверной.
	var done := await _wait_file(CLIENT_DONE, 15000)
	_ck(done, "клиент завершил замер")
	await _wait_ms(600)

func _run_client(nm: Node, spawner: Node) -> void:
	_min_checks = 4
	var ps = root.get_node_or_null("PlayerSession")
	if ps != null:
		var clean := PlayerRecord.new()
		clean.unlocked_skills = {"fireball": true, "portals2": true}
		clean.skill_points = 50
		clean.equipped_bar = ["portals2", "fireball"]
		ps.record = clean
		ps.has_state = true
		ps.unlocked_skills = clean.unlocked_skills.duplicate()
		ps.skill_points = clean.skill_points
		ps.bar = clean.equipped_bar.duplicate()
	var err: int = nm.join_game("127.0.0.1", PORT)
	_ck(err == OK, "клиент подключается к :%d" % PORT)
	if err != OK:
		return
	var w_deadline := Time.get_ticks_msec() + 40000
	while spawner.get_local_player() == null and Time.get_ticks_msec() < w_deadline:
		await process_frame
	var me = spawner.get_local_player()
	_ck(me != null, "клиент получил персонажа")
	if me == null:
		return
	await _wait_ms(600)
	var from: Vector3 = me.global_position
	_place_pair(me)
	_write(READY_FILE, "%f,%f,%f" % [from.x, from.y, from.z])
	# Ждём, пока сервер перенесёт свою копию — только после этого state
	# сервера перестанет откатывать клиентское предсказание.
	var srv := await _wait_file(SERVER_DONE, 15000)
	_ck(srv, "сервер перенёс копию")
	await _wait_ms(2600)
	var after: Vector3 = me.global_position
	print("  DIAG client from=%s after=%s Δxz=%.2f" % [from, after, _hz(after, from)])
	_ck(_hz(after, from) > 5.0, "клиент: позиция ЗАКРЕПИЛАСЬ (Δxz=%.2f м)" % _hz(after, from))
	_write(CLIENT_DONE, "%f,%f,%f" % [after.x, after.y, after.z])

func _arg(name: String, default_value: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == name and i + 1 < args.size():
			return String(args[i + 1])
		if String(args[i]).begins_with(name + "="):
			return String(args[i]).substr(name.length() + 1)
	return default_value
