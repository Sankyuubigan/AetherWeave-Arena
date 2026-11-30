extends SceneTree
## Гейт Фазы D (MatchManager, один общий сервер):
##   локально: OPEN_WORLD/LOBBY, все ALPHA, слот = индекс, кольцо r=4,
##             set_mode no-op, mobs_ignore_duelists;
##   сеть: снимок режима доезжает, состав пересобирается без мёртвых записей,
##         новый клиент спавнится в том же кольце.
## EXIT 0 = PASS.

const PORT := 17831
const PHASE_FILE := "user://probe_match_manager_phase.txt"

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
	var role := _arg("--role", "local")
	print("=== PROBE: MatchManager (%s) ===" % role)
	await process_frame

	var mm = root.get_node_or_null("MatchManager")
	_ck(mm != null, "автолоад MatchManager")
	if mm == null:
		_finish()
		return

	if role == "local":
		await _run_local(mm)
	elif role == "host":
		await _run_host(mm)
	else:
		await _run_client(mm)
	_finish()

func _finish() -> void:
	print("MATCH MANAGER GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

## ── Локально ────────────────────────────────────────────────────────────────

func _run_local(mm: Node) -> void:
	_ck(int(mm.get("mode")) == MatchTypes.GameMode.OPEN_WORLD, "старт: OPEN_WORLD")
	_ck(int(mm.get("state")) == MatchTypes.MatchState.LOBBY, "старт: LOBBY")
	_ck(bool(mm.get("mobs_ignore_duelists")), "мобы не мешают дуэлянтам")

	mm.call("join_player", 1)
	mm.call("join_player", 2)
	mm.call("join_player", 3)
	_ck((mm.get("players") as Dictionary).size() == 3, "в матч вошли 3 пира")
	for i in range(3):
		var pid := i + 1
		_ck(int(mm.call("get_team_of", pid)) == MatchTypes.TeamId.TEAM_ALPHA,
				"пир %d в TEAM_ALPHA" % pid)
		_ck(int(mm.call("get_slot_of", pid)) == i, "пир %d на слоте %d" % [pid, i])

	# set_mode — no-op: режим один, старые вызовы не должны ломать состав.
	mm.call("set_mode", 2)
	_ck(int(mm.get("mode")) == MatchTypes.GameMode.OPEN_WORLD,
			"set_mode no-op: OPEN_WORLD сохранён")
	_ck((mm.get("players") as Dictionary).size() == 3, "set_mode не тронул состав")

	# spawn_offsets всегда кольцо r=4, команда и старый режим не влияют.
	for slot in range(4):
		var off := MatchTypes.spawn_offsets(0, 0, slot)
		_ck(is_equal_approx(off.length(), 4.0), "слот %d: кольцо r=4" % slot)
	var off_a := MatchTypes.spawn_offsets(0, MatchTypes.TeamId.TEAM_ALPHA, 0)
	var off_b := MatchTypes.spawn_offsets(2, MatchTypes.TeamId.TEAM_BRAVO, 0)
	_ck(off_a.is_equal_approx(off_b), "offline: режим/команда не меняют спавн")

	mm.call("remove_player", 3)
	_ck((mm.get("players") as Dictionary).size() == 2, "пир 3 удалён из матча")
	_ck(int(mm.call("get_team_of", 2)) == MatchTypes.TeamId.TEAM_ALPHA,
			"после удаления все ALPHA")
	_ck(int(mm.call("get_slot_of", 2)) == 1, "слот пересобран по индексу")

## ── Сеть: хост ──────────────────────────────────────────────────────────────

func _run_host(mm: Node) -> void:
	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	if nm == null or spawner == null:
		_ck(false, "автолоады сети (host)")
		return
	var err: int = nm.host_game(PORT)
	_ck(err == OK, "хост поднят на %d" % PORT)
	if err != OK:
		return
	_ck(int(mm.call("get_team_of", 1)) == MatchTypes.TeamId.TEAM_ALPHA,
			"хост в матче — TEAM_ALPHA")

	var client_id := await _wait_other(mm, 0.0)
	_ck(client_id != 0, "клиент A вошёл в матч (пир %d)" % client_id)
	if client_id == 0:
		return
	_ck(int(mm.call("get_team_of", client_id)) == MatchTypes.TeamId.TEAM_ALPHA,
			"клиент A тоже ALPHA")

	# Клиент A вышел — запись исчезает.
	var waited := 0.0
	while (mm.get("players") as Dictionary).size() != 1 and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	var keys_after := (mm.get("players") as Dictionary).keys()
	_ck(keys_after.size() == 1 and int(keys_after[0]) == 1,
			"после выхода A остался только хост")

	var b_id := await _wait_other(mm, waited)
	_ck(b_id != 0 and b_id != client_id, "клиент B вошёл (пир %d)" % b_id)
	if b_id == 0:
		return
	_ck(int(mm.call("get_team_of", b_id)) == MatchTypes.TeamId.TEAM_ALPHA,
			"клиент B тоже ALPHA")

	var puppet = spawner.get_player(b_id)
	waited = 0.0
	while puppet == null and waited < 10.0:
		await process_frame
		waited += 1.0 / 60.0
		puppet = spawner.get_player(b_id)
	_ck(puppet != null, "сервер видит копию клиента B")
	if puppet != null:
		var ident = puppet.get_node_or_null("CombatIdentity")
		_ck(ident != null and int(ident.get("team_id")) == MatchTypes.TeamId.TEAM_ALPHA,
				"идентичность копии B = ALPHA")
		var p: Node3D = puppet as Node3D
		if p != null:
			var d := Vector2(p.global_position.x, p.global_position.z).length()
			_ck(is_equal_approx(d, 4.0), "копия B в кольце r=4 (%.1f)" % d)

	if await _wait_phase("client_b_done", 30.0):
		_ck(true, "клиент B подтвердил свои проверки")
	else:
		_ck(false, "клиент B не отчитался")

## ── Сеть: клиент ────────────────────────────────────────────────────────────

func _run_client(mm: Node) -> void:
	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	if nm == null or spawner == null:
		_ck(false, "автолоады сети (client)")
		return
	var phase := _arg("--phase", "a")
	var err: int = nm.join_game("127.0.0.1", PORT)
	_ck(err == OK, "клиент подключается")
	if err != OK:
		return

	var waited := 0.0
	while spawner.get_local_player() == null and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	_ck(spawner.get_local_player() != null, "клиент получил персонажа")
	waited = 0.0
	while (mm.get("players") as Dictionary).size() < 2 and waited < 10.0:
		await process_frame
		waited += 1.0 / 60.0
	var me_id := _my_id()

	# Снимок режима доезжает быстро (бюджет 2 с).
	var got := false
	waited = 0.0
	while waited < 15.0 and not got:
		await process_frame
		waited += 1.0 / 60.0
		got = int(mm.get("mode")) == MatchTypes.GameMode.OPEN_WORLD
	_ck(got, "клиент видит OPEN_WORLD")
	_ck(bool(mm.get("mobs_ignore_duelists")), "mobs_ignore_duelists доехал")
	_ck(int(mm.call("get_team_of", me_id)) == MatchTypes.TeamId.TEAM_ALPHA,
			"клиент в матче ALPHA")
	_ck(int(mm.call("get_team_of", 1)) == MatchTypes.TeamId.TEAM_ALPHA,
			"хост в матче ALPHA")

	if phase == "b":
		var clean := false
		waited = 0.0
		while waited < 10.0 and not clean:
			await process_frame
			waited += 1.0 / 60.0
			var keys := (mm.get("players") as Dictionary).keys()
			clean = keys.size() == 2 and keys.has(1) and keys.has(me_id)
		_ck(clean, "состав ровно {1, я}: %s" % str((mm.get("players") as Dictionary).keys()))
		var me = spawner.get_local_player()
		if me != null:
			var p: Node3D = me as Node3D
			if p != null:
				var d := Vector2(p.global_position.x, p.global_position.z).length()
				_ck(is_equal_approx(d, 4.0), "копия в кольце r=4 (%.1f)" % d)
		_write_phase("client_b_done")

## ── Утилиты ────────────────────────────────────────────────────────────────

func _wait_other(mm: Node, start_waited: float) -> int:
	var waited := start_waited
	while (mm.get("players") as Dictionary).size() < 2 and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	for id in (mm.get("players") as Dictionary).keys():
		if int(id) != 1:
			return int(id)
	return 0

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
