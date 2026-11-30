extends SceneTree
## Гейт Фазы D (матч и урон, один общий сервер):
##   все игроки TEAM_ALPHA; по умолчанию свой своего не бьёт; PvP включается
##   ТОЛЬКО флагом зоны (PvpZones) у ОБОИХ бойцов; снятие флага возвращает
##   дружественный фильтр. set_mode — no-op, BRAVO и смены режима больше нет.
## EXIT 0 = PASS.

const PORT := 17832
const PHASE_FILE := "user://probe_match_combat_phase.txt"
const FLAG_MS := 12000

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
	var pz = root.get_node_or_null("PvpZones")
	_ck(nm != null, "автолоад NetworkManager")
	_ck(spawner != null, "автолоад PlayerSpawner")
	_ck(nc != null, "автолоад NetCombat")
	_ck(mm != null, "автолоад MatchManager")
	_ck(pz != null, "автолоад PvpZones")
	if nm == null or spawner == null or nc == null or mm == null or pz == null:
		print("MATCH COMBAT GATE: FAIL (нет автолоадов)")
		quit(1)
		return

	if role == "host":
		await _run_host(mm, nm, spawner, nc, pz)
	else:
		await _run_client(mm, nm, spawner, nc)

	print("MATCH COMBAT GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

## ── Хост ───────────────────────────────────────────────────────────────────

func _run_host(mm: Node, nm: Node, spawner: Node, nc: Node, pz: Node) -> void:
	_write_phase("starting")
	var err: int = nm.host_game(PORT)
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

	var p_ident = puppet.get_node_or_null("CombatIdentity")
	var h_ident = host_player.get_node_or_null("CombatIdentity")
	_ck(p_ident != null and int(p_ident.get("team_id")) == MatchTypes.TeamId.TEAM_ALPHA,
			"копия клиента ALPHA")
	_ck(h_ident != null and int(h_ident.get("team_id")) == MatchTypes.TeamId.TEAM_ALPHA,
			"хост ALPHA")
	if p_ident == null or h_ident == null:
		return

	# set_mode больше ничего не меняет: режим один, все остаются ALPHA.
	mm.call("set_mode", 2)
	_ck(int(mm.get("mode")) == MatchTypes.GameMode.OPEN_WORLD,
			"set_mode no-op: OPEN_WORLD")
	_ck(int(mm.call("get_team_of", a_id)) == MatchTypes.TeamId.TEAM_ALPHA,
			"set_mode не перевёл клиента в BRAVO")
	_ck(int(p_ident.get("team_id")) == MatchTypes.TeamId.TEAM_ALPHA,
			"set_mode не тронул CombatIdentity")

	# Клиент зафиксировал исходный HP — теперь можно бить.
	_write_phase("host_ready")
	if not await _wait_phase("client_ready", 45.0):
		_ck(false, "клиент готов к проверке")
		return

	var hp_before := int(puppet.get("player_hp"))
	_ck(hp_before > 0, "у копии клиента есть HP (%d)" % hp_before)

	var blocked: int = nc.apply_damage(puppet, 15, Vector3.ZERO, host_player)
	_ck(blocked == 0, "свой своего не бьёт без зоны (%d)" % blocked)
	_ck(int(puppet.get("player_hp")) == hp_before,
			"HP не изменился вне зоны (%d)" % hp_before)

	# PvP включается зоной: оба флагнуты — урон идёт сквозь общую команду.
	var until_ms := Time.get_ticks_msec() + FLAG_MS
	pz.call("set_flag_for", 1, until_ms)
	pz.call("set_flag_for", a_id, until_ms)
	pz.call("apply_to_player", host_player, 1)
	pz.call("apply_to_player", puppet, a_id)
	_ck(bool(h_ident.get("pvp_flagged")) and bool(p_ident.get("pvp_flagged")),
			"оба бойца флагнуты зоной")

	var dealt: int = nc.apply_damage(puppet, 15, Vector3.ZERO, host_player)
	_ck(dealt == 15, "PvP-урон по флагнутому прошёл (%d)" % dealt)
	var hp_after := int(puppet.get("player_hp"))
	_ck(hp_after == hp_before - 15, "HP %d → %d" % [hp_before, hp_after])
	_ck(nc.get_hp(a_id) == hp_after, "HP в реестре NetCombat (%d)" % nc.get_hp(a_id))

	# Один флагнутый — урон снова заблокирован (правило «оба»).
	pz.call("clear_flag", 1)
	_ck(not bool(h_ident.get("pvp_flagged")), "флаг хоста снят")
	var one_flagged: int = nc.apply_damage(puppet, 15, Vector3.ZERO, host_player)
	_ck(one_flagged == 0, "один флагнутый — урон заблокирован (%d)" % one_flagged)
	_ck(int(puppet.get("player_hp")) == hp_after, "HP не изменился после снятия флага")

	_write_phase("damaged")
	if await _wait_phase("client_checked", 30.0):
		_ck(true, "клиент подтвердил HP")
	else:
		_ck(false, "клиент не подтвердил HP")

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
			"клиент ALPHA")
	_ck(int(mm.call("get_team_of", me_id)) == MatchTypes.TeamId.TEAM_ALPHA,
			"матч считает клиента ALPHA")
	var hp_before := int(me.get("player_hp"))
	_ck(hp_before > 0, "у клиента есть HP (%d)" % hp_before)

	_write_phase("client_ready")

	if not await _wait_phase("damaged", 45.0):
		_ck(false, "дождались PvP-урона")
		return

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
