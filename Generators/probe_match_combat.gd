extends SceneTree
## Гейт PRP Фаза 2.3: урон через арбитр CombatRules зависит от режима матча.
##   COOP_PVE: двое своих (ALPHA/ALPHA) НЕ бьют друг друга;
##   PVP_1V1:  после set_mode на сервере хост бьёт копию клиента (ALPHA→BRAVO),
##             HP доезжает до клиента, team_id в CombatIdentity клиента
##             обновляется по players_changed — без респавна.
##
## EXIT 0 = PASS.

const PORT := 17832
const PHASE_FILE := "user://probe_match_combat_phase.txt"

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
	var role := _arg("--role", "host")
	print("=== PROBE: матч и урон (%s) ===" % role)
	await process_frame

	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	var nc = root.get_node_or_null("NetCombat")
	var mm = root.get_node_or_null("MatchManager")
	_ck(nm != null, "автолоад NetworkManager")
	_ck(spawner != null, "автолоад PlayerSpawner")
	_ck(nc != null, "автолоад NetCombat")
	_ck(mm != null, "автолоад MatchManager")
	if nm == null or spawner == null or nc == null or mm == null:
		print("MATCH COMBAT GATE: FAIL (нет автолоадов)")
		quit(1)
		return

	if role == "host":
		await _run_host(mm, nm, spawner, nc)
	else:
		await _run_client(mm, nm, spawner, nc)

	print("MATCH COMBAT GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

## ── Хост ───────────────────────────────────────────────────────────────────

func _run_host(mm: Node, nm: Node, spawner: Node, nc: Node) -> void:
	_write_phase("starting")
	var err: int = nm.host_game(PORT, MatchTypes.GameMode.COOP_PVE)
	_ck(err == OK, "хост поднят на %d" % PORT)
	if err != OK:
		return

	var waited := 0.0
	while (mm.get("players") as Dictionary).size() < 2 and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	if (mm.get("players") as Dictionary).size() < 2:
		_ck(false, "клиент вошёл в матч")
		return
	var a_id := 0
	for id in (mm.get("players") as Dictionary).keys():
		if int(id) != 1:
			a_id = int(id)

	var puppet = spawner.get_player(a_id)
	waited = 0.0
	while puppet == null and waited < 10.0:
		await process_frame
		waited += 1.0 / 60.0
		puppet = spawner.get_player(a_id)
	_ck(puppet != null, "сервер видит копию клиента")
	if puppet == null:
		return

	var host_player = spawner.get_player(1)
	waited = 0.0
	while host_player == null and waited < 10.0:
		await process_frame
		waited += 1.0 / 60.0
		host_player = spawner.get_player(1)
	_ck(host_player != null, "сервер видит своего игрока")
	if host_player == null:
		return

	# Идентичности на месте и обе ALPHA (COOP).
	var p_ident = puppet.get_node_or_null("CombatIdentity")
	var h_ident = host_player.get_node_or_null("CombatIdentity")
	_ck(p_ident != null and int(p_ident.get("team_id")) == MatchTypes.TeamId.TEAM_ALPHA,
			"COOP: копия клиента ALPHA")
	_ck(h_ident != null and int(h_ident.get("team_id")) == MatchTypes.TeamId.TEAM_ALPHA,
			"COOP: хост ALPHA")
	if p_ident == null or h_ident == null:
		return

	# Клиент зафиксировал исходный HP — теперь можно бить.
	_write_phase("host_ready")
	if not await _wait_phase("client_ready", 45.0):
		_ck(false, "клиент готов к проверке")
		return

	var hp_before := int(puppet.get("player_hp"))
	_ck(hp_before > 0, "у копии клиента есть HP (%d)" % hp_before)

	var blocked: int = nc.apply_damage(puppet, 15, Vector3.ZERO, host_player)
	_ck(blocked == 0, "COOP: урон по своим заблокирован арбитром (%d)" % blocked)
	_ck(int(puppet.get("player_hp")) == hp_before,
			"COOP: HP не изменился (%d)" % hp_before)

	mm.call("set_mode", MatchTypes.GameMode.PVP_1V1)
	var got_bravo := false
	waited = 0.0
	while waited < 5.0 and not got_bravo:
		await process_frame
		waited += 1.0 / 60.0
		var ident2 = puppet.get_node_or_null("CombatIdentity")
		got_bravo = ident2 != null and int(ident2.get("team_id")) == MatchTypes.TeamId.TEAM_BRAVO
	_ck(got_bravo, "PVP: идентичность копии → BRAVO после set_mode")

	var dealt: int = nc.apply_damage(puppet, 15, Vector3.ZERO, host_player)
	_ck(dealt == 15, "PVP: урон по чужому прошёл (%d)" % dealt)
	var hp_after := int(puppet.get("player_hp"))
	_ck(hp_after == hp_before - 15, "HP %d → %d" % [hp_before, hp_after])
	_ck(nc.get_hp(a_id) == hp_after, "HP в реестре NetCombat (%d)" % nc.get_hp(a_id))

	_write_phase("damaged")
	if await _wait_phase("client_checked", 30.0):
		_ck(true, "клиент подтвердил смену команды и урон")
	else:
		_ck(false, "клиент не подтвердил")

## ── Клиент ─────────────────────────────────────────────────────────────────

func _run_client(mm: Node, nm: Node, spawner: Node, nc: Node) -> void:
	var err: int = nm.join_game("127.0.0.1", PORT)
	_ck(err == OK, "клиент подключается")
	if err != OK:
		return

	var waited := 0.0
	while spawner.get_local_player() == null and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	var me = spawner.get_local_player()
	_ck(me != null, "клиент получил персонажа")
	if me == null:
		return
	waited = 0.0
	while (mm.get("players") as Dictionary).size() < 2 and waited < 10.0:
		await process_frame
		waited += 1.0 / 60.0

	var me_id := _my_id()
	var ident = me.get_node_or_null("CombatIdentity")
	_ck(ident != null, "у клиента есть CombatIdentity")
	_ck(ident != null and int(ident.get("team_id")) == MatchTypes.TeamId.TEAM_ALPHA,
			"COOP: клиент ALPHA")
	_ck(int(mm.call("get_team_of", me_id)) == MatchTypes.TeamId.TEAM_ALPHA,
			"COOP: матч считает клиента ALPHA")
	var hp_before := int(me.get("player_hp"))
	_ck(hp_before > 0, "у клиента есть HP (%d)" % hp_before)

	_write_phase("client_ready")

	if not await _wait_phase("damaged", 45.0):
		_ck(false, "дождались смены режима и урона")
		return

	# Команда обновляется по players_changed — без респавна.
	var got_bravo := false
	waited = 0.0
	while waited < 10.0 and not got_bravo:
		await process_frame
		waited += 1.0 / 60.0
		var ident2 = me.get_node_or_null("CombatIdentity")
		got_bravo = ident2 != null and int(ident2.get("team_id")) == MatchTypes.TeamId.TEAM_BRAVO
	_ck(got_bravo, "PVP: идентичность клиента → BRAVO без респавна")
	_ck(int(mm.call("get_team_of", me_id)) == MatchTypes.TeamId.TEAM_BRAVO,
			"PVP: матч считает клиента BRAVO")

	var hp_target := hp_before - 15
	var hp_ok := false
	waited = 0.0
	while waited < 10.0 and not hp_ok:
		await process_frame
		waited += 1.0 / 60.0
		hp_ok = nc.get_hp(me_id) == hp_target and int(me.get("player_hp")) == hp_target
	_ck(hp_ok, "серверный урон доехал (%d, реестр %d)"
			% [int(me.get("player_hp")), nc.get_hp(me_id)])

	_write_phase("client_checked")

## ── Утилиты ────────────────────────────────────────────────────────────────

func _my_id() -> int:
	return root.multiplayer.get_unique_id()

func _arg(name: String, default_value: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == name and i + 1 < args.size():
			return String(args[i + 1])
		if String(args[i]).begins_with(name + "="):
			return String(args[i]).substr(name.length() + 1)
	return default_value

func _wait_phase(target: String, timeout_s: float) -> bool:
	var waited := 0.0
	while waited < timeout_s:
		await process_frame
		waited += 1.0 / 60.0
		if _read_phase() == target:
			return true
	return false

func _write_phase(v: String) -> void:
	var f := FileAccess.open(PHASE_FILE, FileAccess.WRITE)
	if f != null:
		f.store_string(v)
		f.close()

func _read_phase() -> String:
	if not FileAccess.file_exists(PHASE_FILE):
		return ""
	var f := FileAccess.open(PHASE_FILE, FileAccess.READ)
	if f == null:
		return ""
	var s := f.get_as_text().strip_edges()
	f.close()
	return s
