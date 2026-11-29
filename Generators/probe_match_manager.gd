extends SceneTree
## Гейт PRP Фаза 2 (MatchManager, спец п.9):
##   2.1 контракт (роль local): состав/команды/слоты пересобираются по режиму,
##       state_changed срабатывает, спавн-оффсеты = MatchTypes.spawn_offsets.
##   2.2 сеть (host/client): сервер ставит PVP_1V1 — клиент видит его быстро
##       (бюджет 1 с, гейт < 2.0 с), mobs_ignore_duelists и команда BRAVO
##       доезжают; вышедший пир исчезает из состава (нет мёртвых записей);
##       новый клиент входит в чистый состав и спавнится на стороне BRAVO.
##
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
		_finish()
	elif role == "host":
		await _run_host(mm)
		_finish()
	else:
		await _run_client(mm)
		_finish()

func _finish() -> void:
	print("MATCH MANAGER GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

## ── 2.1 контракт (оффлайн) ─────────────────────────────────────────────────

func _run_local(mm: Node) -> void:
	_ck(int(mm.get("mode")) == MatchTypes.GameMode.COOP_PVE, "старт: режим COOP_PVE")
	_ck(int(mm.get("state")) == MatchTypes.MatchState.LOBBY, "старт: состояние LOBBY")
	_ck(bool(mm.get("mobs_ignore_duelists")), "старт: мобы не мешают дуэлянтам")

	mm.call("join_player", 1)
	mm.call("join_player", 2)
	mm.call("join_player", 3)
	_ck((mm.get("players") as Dictionary).size() == 3, "в матч вошли 3 пира")
	for i in range(3):
		var pid := i + 1
		_ck(int(mm.call("get_team_of", pid)) == MatchTypes.TeamId.TEAM_ALPHA,
				"COOP: пир %d в TEAM_ALPHA" % pid)
		_ck(int(mm.call("get_slot_of", pid)) == i,
				"COOP: пир %d на слоте %d" % [pid, i])
	var coop_off := MatchTypes.spawn_offsets(MatchTypes.GameMode.COOP_PVE,
			MatchTypes.TeamId.TEAM_ALPHA, 0)
	_ck(is_equal_approx(coop_off.length(), 4.0), "COOP: спавн-кольцо r=4")

	mm.call("set_mode", MatchTypes.GameMode.PVP_2V2)
	_ck(int(mm.call("get_team_of", 1)) == MatchTypes.TeamId.TEAM_ALPHA,
			"PVP_2V2: пир 1 → ALPHA")
	_ck(int(mm.call("get_team_of", 2)) == MatchTypes.TeamId.TEAM_BRAVO,
			"PVP_2V2: пир 2 → BRAVO")
	_ck(int(mm.call("get_team_of", 3)) == MatchTypes.TeamId.TEAM_ALPHA,
			"PVP_2V2: пир 3 → ALPHA")
	_ck(int(mm.call("get_slot_of", 3)) == 1, "PVP_2V2: слот внутри команды = 1")

	var off_a := MatchTypes.spawn_offsets(MatchTypes.GameMode.PVP_2V2,
			MatchTypes.TeamId.TEAM_ALPHA, 0)
	var off_b := MatchTypes.spawn_offsets(MatchTypes.GameMode.PVP_2V2,
			MatchTypes.TeamId.TEAM_BRAVO, 0)
	_ck(off_a.x < 0.0 and off_b.x > 0.0,
			"PVP: команды по разные стороны X (%.0f / %.0f)" % [off_a.x, off_b.x])
	var z0 := MatchTypes.spawn_offsets(MatchTypes.GameMode.PVP_2V2,
			MatchTypes.TeamId.TEAM_ALPHA, 0).z
	var z1 := MatchTypes.spawn_offsets(MatchTypes.GameMode.PVP_2V2,
			MatchTypes.TeamId.TEAM_ALPHA, 1).z
	_ck(not is_equal_approx(z0, z1), "PVP: слот меняет Z (%.0f / %.0f)" % [z0, z1])

	mm.call("remove_player", 3)
	_ck((mm.get("players") as Dictionary).size() == 2, "пир 3 удалён из матча")
	# Контракт _assign_teams: состав пересобирается ЦЕЛИКОМ по чётности
	# отсортированного индекса (детерминизм на всех пирах важнее стабильности).
	_ck(int(mm.call("get_team_of", 2)) == MatchTypes.TeamId.TEAM_BRAVO,
			"после удаления пересборка целиком: пир 2 → BRAVO (индекс 1)")
	_ck(int(mm.call("get_slot_of", 2)) == 0,
			"слот пира 2 пересобран (счётчик команды = 0)")

	# Машина состояний в оффлайне (Фаза 3.1/3.2 локальная часть): полный
	# перебор пар — в probe_match_states; здесь легальная цепочка барьера.
	mm.call("remove_player", 2)
	_ck((mm.get("players") as Dictionary).size() == 1, "остался один пир (хост)")
	var saw := [0]
	mm.connect("state_changed",
			func(_o: int, _n: int) -> void: saw[0] += 1)
	var started: bool = mm.call("start_loading", 42)
	_ck(started, "start_loading: LOBBY → LOADING_ARENA")
	_ck(int(mm.get("state")) == MatchTypes.MatchState.LOADING_ARENA,
			"состояние LOADING_ARENA")
	_ck(int(mm.get("arena_seed")) == 42, "seed арены записан (42)")
	mm.call("confirm_arena_ready")
	var waited := 0.0
	while int(mm.get("state")) != MatchTypes.MatchState.PLAYING and waited < 8.0:
		await process_frame
		waited += 1.0 / 60.0
	_ck(int(mm.get("state")) == MatchTypes.MatchState.PLAYING,
			"барьер+отсчёт дошли до PLAYING (%.1f с)" % waited)
	_ck(saw[0] >= 3, "state_changed ≥3 раз (LOADING/COUNTDOWN/PLAYING): %d" % saw[0])
	# Запрещённый переход отклоняется (Фаза 3.1) — push_error в логе.
	var refused: bool = mm.call("set_state", MatchTypes.MatchState.LOADING_ARENA)
	_ck(not refused and int(mm.get("state")) == MatchTypes.MatchState.PLAYING,
			"запрещённый PLAYING→LOADING_ARENA отклонён")

## ── 2.2 сеть: хост ─────────────────────────────────────────────────────────

func _run_host(mm: Node) -> void:
	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	if nm == null or spawner == null:
		_ck(false, "автолоады сети (host)")
		return
	var err: int = nm.host_game(PORT, MatchTypes.GameMode.COOP_PVE)
	_ck(err == OK, "хост поднят на %d" % PORT)
	if err != OK:
		return
	_ck(int(mm.call("get_team_of", 1)) == MatchTypes.TeamId.TEAM_ALPHA,
			"хост в матче — TEAM_ALPHA")

	# Клиент A входит (ещё в COOP).
	var waited := 0.0
	while (mm.get("players") as Dictionary).size() < 2 and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	if (mm.get("players") as Dictionary).size() < 2:
		_ck(false, "клиент A вошёл в матч")
		return
	var a_id := 0
	for id in (mm.get("players") as Dictionary).keys():
		if int(id) != 1:
			a_id = int(id)
	_ck(a_id != 0, "клиент A = пир %d" % a_id)

	mm.call("set_mode", MatchTypes.GameMode.PVP_1V1)
	_ck(int(mm.call("get_team_of", 1)) == MatchTypes.TeamId.TEAM_ALPHA,
			"PVP_1V1: хост ALPHA")
	_ck(int(mm.call("get_team_of", a_id)) == MatchTypes.TeamId.TEAM_BRAVO,
			"PVP_1V1: клиент A → BRAVO")

	# Клиент A выходит — запись должна исчезнуть.
	waited = 0.0
	while (mm.get("players") as Dictionary).size() != 1 and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	var keys_after := (mm.get("players") as Dictionary).keys()
	_ck(keys_after.size() == 1 and int(keys_after[0]) == 1,
			"после выхода A остался только хост (нет мёртвых записей)")

	# Клиент B входит УЖЕ в PVP_1V1.
	waited = 0.0
	while (mm.get("players") as Dictionary).size() < 2 and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	var b_id := 0
	for id in (mm.get("players") as Dictionary).keys():
		if int(id) != 1:
			b_id = int(id)
	_ck(b_id != 0 and b_id != a_id,
			"клиент B вошёл (пир %d, прежний был %d)" % [b_id, a_id])
	if b_id == 0:
		return
	_ck(int(mm.call("get_team_of", b_id)) == MatchTypes.TeamId.TEAM_BRAVO,
			"клиент B BRAVO (режим сохранился)")

	var puppet = spawner.get_player(b_id)
	waited = 0.0
	while puppet == null and waited < 10.0:
		await process_frame
		waited += 1.0 / 60.0
		puppet = spawner.get_player(b_id)
	_ck(puppet != null, "сервер видит копию клиента B")
	if puppet == null:
		return
	var ident = puppet.get_node_or_null("CombatIdentity")
	_ck(ident != null and int(ident.get("team_id")) == MatchTypes.TeamId.TEAM_BRAVO,
			"идентичность копии B = BRAVO")
	var px: float = (puppet as Node3D).global_position.x
	_ck(px > 20.0, "копия B на стороне BRAVO (x=%.1f)" % px)

	# Дождаться, пока клиент B отчитается, и только затем гасить хост.
	if await _wait_phase("client_b_done", 30.0):
		_ck(true, "клиент B подтвердил свои проверки")
	else:
		_ck(false, "клиент B не отчитался")

## ── 2.2 сеть: клиент ───────────────────────────────────────────────────────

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
	var t0 := Time.get_ticks_msec()
	var me_id := _my_id()

	if phase == "a":
		# Режим хост ставит сразу после нашего входа — меряем доезд.
		var got := false
		waited = 0.0
		while waited < 15.0 and not got:
			await process_frame
			waited += 1.0 / 60.0
			got = int(mm.get("mode")) == MatchTypes.GameMode.PVP_1V1
		var elapsed := float(Time.get_ticks_msec() - t0) / 1000.0
		_ck(got, "клиент A видит PVP_1V1")
		if got:
			_ck(elapsed < 2.0, "режим доехал за %.2f с (< 2.0)" % elapsed)
		_ck(bool(mm.get("mobs_ignore_duelists")), "mobs_ignore_duelists доехал")
		_ck(int(mm.call("get_team_of", me_id)) == MatchTypes.TeamId.TEAM_BRAVO,
				"клиент A в матче BRAVO")
		_ck(int(mm.call("get_team_of", 1)) == MatchTypes.TeamId.TEAM_ALPHA,
				"хост в матче ALPHA")
		_ck(int(mm.call("get_slot_of", me_id)) == 0, "слот A = 0")
	else:
		# B: состав ровно {хост, я} — A уже вышел.
		var clean := false
		waited = 0.0
		while waited < 10.0 and not clean:
			await process_frame
			waited += 1.0 / 60.0
			var keys := (mm.get("players") as Dictionary).keys()
			clean = keys.size() == 2 and keys.has(1) and keys.has(me_id)
		var keys2 := (mm.get("players") as Dictionary).keys()
		_ck(clean, "состав ровно {1, я}: %s" % str(keys2))
		_ck(int(mm.get("mode")) == MatchTypes.GameMode.PVP_1V1,
				"режим PVP_1V1 сохранён")
		_ck(int(mm.call("get_team_of", me_id)) == MatchTypes.TeamId.TEAM_BRAVO,
				"клиент B в матче BRAVO")
		var me = spawner.get_local_player()
		if me != null:
			var mx: float = (me as Node3D).global_position.x
			_ck(mx > 20.0, "клиент B спавнится на стороне BRAVO (x=%.1f)" % mx)
		_write_phase("client_b_done")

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
