extends SceneTree
## Гейт 29.11.26: порталы v2 в СЕТИ — хост и клиент. Проверяем, что каст по
## RPC создаёт пару PortalPair2 у ВСЕХ копий (у кастера и у серверной копии
## клиента). Портал НЕ двигает тело — это ожидаемое поведение (перенос только
## при входе в мембрану), поэтому «порталы не телепортируют сразу» — не баг.
## Два процесса: --role host / --role client, порт 17863.
## EXIT 0 = PASS обе стороны.

const PORT := 17863
const PHASE_FILE := "user://p2_gate_phase.txt"

var _fails := 0
var _checks := 0
var _min_checks := 0
var _confirmed := 0
var _rejected: Array[String] = []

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

func _pair_count(node: Node) -> int:
	var n := 0
	for ch in node.get_children():
		if ch.name == "PortalPair2":
			n += 1
	return n

func _run() -> void:
	var role := _arg("--role", "host")
	print("=== PROBE: сетевые порталы v2 (%s) ===" % role)
	await process_frame
	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	var nc = root.get_node_or_null("NetCombat")
	if nm == null or spawner == null or nc == null:
		print("FAIL: нет автолоадов")
		quit(1)
		return
	if role == "host":
		await _run_host(nm, spawner, nc)
	else:
		await _run_client(nm, spawner, nc)
	_ck(_checks >= _min_checks,
			"проба дошла до конца (%d/%d чеков)" % [_checks, _min_checks])
	print("NET PORTALS2 GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

func _configure(ps: Node) -> void:
	if ps == null:
		return
	var clean := PlayerRecord.new()
	clean.unlocked_skills = {"fireball": true, "portals2": true}
	clean.skill_points = 50
	clean.equipped_bar = ["portals2", "fireball"]
	ps.record = clean
	ps.has_state = true
	ps.unlocked_skills = clean.unlocked_skills.duplicate()
	ps.skill_points = clean.skill_points
	ps.bar = clean.equipped_bar.duplicate()

func _run_host(nm: Node, spawner: Node, nc: Node) -> void:
	_min_checks = 8
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PHASE_FILE))
	var err: int = nm.host_game(PORT, MatchTypes.GameMode.COOP_PVE)
	_ck(err == OK, "хост поднят на %d" % PORT)
	if err != OK:
		return
	var w_deadline := Time.get_ticks_msec() + 40000
	while spawner.get_roster().size() < 2 and Time.get_ticks_msec() < w_deadline:
		await process_frame
	_ck(spawner.get_roster().size() >= 2, "клиент подключился (roster=%s)" % str(spawner.get_roster()))
	if spawner.get_roster().size() < 2:
		return
	var client_id := 0
	for id in spawner.get_roster():
		if int(id) != 1:
			client_id = int(id)
	var me = spawner.get_player(1)
	var puppet = spawner.get_player(client_id)
	_ck(me != null and puppet != null, "хост и копия клиента есть")
	if me == null or puppet == null:
		return
	nc.cast_confirmed.connect(func(_peer: int, sid: String):
		if String(sid) == "portals2":
			_confirmed += 1)
	var sc = me.get_node_or_null("SpellCasterComponent")
	if sc != null:
		sc.cast_rejected.connect(func(text: String): _rejected.append(String(text)))
	me.unlocked_skills["portals2"] = true
	var aim: Vector3 = me.global_position + Vector3(0, 0, 10)
	var ok: bool = nc.server_cast(me, "portals2", aim, Vector3.FORWARD)
	_ck(ok, "хост: server_cast(portals2) принят")
	await _wait_ms(1800)
	_ck(_pair_count(me) == 1, "хост: пара PortalPair2 у своего тела")
	_ck(_pair_count(puppet) == 1, "хост: пара PortalPair2 у копии клиента")
	_ck(_confirmed > 0, "хост: cast_confirmed(portals2) получен")
	_ck(_rejected.is_empty(), "хост: каст не отклонён (%s)" % str(_rejected))
	var f := FileAccess.open(PHASE_FILE, FileAccess.WRITE)
	if f != null:
		f.store_line("1" if _pair_count(puppet) == 1 else "0")
		f.close()

func _run_client(nm: Node, spawner: Node, nc: Node) -> void:
	_min_checks = 6
	_configure(root.get_node_or_null("PlayerSession"))
	var err: int = nm.join_game("127.0.0.1", PORT)
	_ck(err == OK, "клиент подключается к :%d" % PORT)
	if err != OK:
		return
	var w_deadline := Time.get_ticks_msec() + 40000
	while spawner.get_local_player() == null and Time.get_ticks_msec() < w_deadline:
		await process_frame
	var me = spawner.get_local_player()
	_ck(me != null, "клиент получил своего персонажа")
	if me == null:
		return
	nc.cast_confirmed.connect(func(peer: int, sid: String):
		if String(sid) == "portals2" and int(peer) == root.get_multiplayer().get_unique_id():
			_confirmed += 1)
	var sc = me.get_node_or_null("SpellCasterComponent")
	if sc != null:
		sc.cast_rejected.connect(func(text: String): _rejected.append(String(text)))
	await _wait_ms(600)
	var aim: Vector3 = me.global_position + Vector3(0, 0, 10)
	nc.request_cast("portals2", aim, Vector3.FORWARD)
	await _wait_ms(2500)
	_ck(_pair_count(me) == 1, "клиент: пара PortalPair2 у своего тела")
	_ck(_confirmed > 0, "клиент: cast_confirmed(portals2) получен")
	_ck(_rejected.is_empty(), "клиент: каст не отклонён (%s)" % str(_rejected))
	var phase := ""
	var s_deadline := Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < s_deadline:
		if FileAccess.file_exists(PHASE_FILE):
			var f := FileAccess.open(PHASE_FILE, FileAccess.READ)
			if f != null:
				phase = f.get_line()
				f.close()
				break
		await process_frame
	_ck(phase == "1", "сервер: пара у копии клиента создана (phase=%s)" % phase)

func _arg(name: String, default_value: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == name and i + 1 < args.size():
			return String(args[i + 1])
		if String(args[i]).begins_with(name + "="):
			return String(args[i]).substr(name.length() + 1)
	return default_value
