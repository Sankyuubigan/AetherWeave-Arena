extends SceneTree
## Гейты PRP Фаза 3 (машина состояний матча, спец п.10 часть 1):
##   3.1 (роль local) — ВСЕ 36 пар состояний против таблицы _STATE_TRANSITIONS:
##       разрешённые проходят, запрещённые отклоняются (push_error в логе —
##       ожидаемая часть проверки запрещённых пар).
##   3.2 (host/client) — барьер загрузки: LOADING_ARENA → каждый клиент шлёт
##       c2s_arena_ready (confirm_arena_ready) → COUNTDOWN ~3 с → PLAYING;
##       касты в COUNTDOWN отказывают, в PLAYING проходят (cast_confirmed).
##       Сценарий straggler: зависший клиент не подтверждает — исключается по
##       таймауту 20 с, хост стартует с кем есть.
##   3.3 (сценарий normal) — смерть единственного противника в PVP_1V1 даёт
##       ROUND_END у обоих, счёт +1; при достижении лимита — MATCH_END.
##
## EXIT 0 = PASS.

const PORT := 17833
const PHASE_FILE := "user://probe_match_states_phase.txt"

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
	print("=== PROBE: машина состояний матча (%s) ===" % role)
	await process_frame
	# Headless-прогон без vsync разгоняется до сотен fps, и счётчик кадров
	# «waited += 1.0/60.0» уезжает вперёд реального времени: реальные дедлайны
	# (барьер 20 с) истекают позже, чем проба «дождётся». Кэп 60 fps держит
	# waited ≈ секундам; критичные к дедлайнам поллы ниже всё равно на
	# стеночном времени (Time.get_ticks_msec).
	Engine.max_fps = 60

	var mm = root.get_node_or_null("MatchManager")
	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	var nc = root.get_node_or_null("NetCombat")
	_ck(mm != null, "автолоад MatchManager")
	_ck(nm != null, "автолоад NetworkManager")
	_ck(spawner != null, "автолоад PlayerSpawner")
	_ck(nc != null, "автолоад NetCombat")
	if mm == null or nm == null:
		print("MATCH STATES GATE: FAIL (нет автолоадов)")
		quit(1)
		return

	if role == "local":
		await _run_local(mm)
	elif role == "host":
		await _run_host(mm, nm, spawner, nc)
	else:
		await _run_client(mm, nm, spawner, nc)

	print("MATCH STATES GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

## ── 3.1 контракт: все пары состояний (оффлайн) ─────────────────────────────

func _run_local(mm: Node) -> void:
	var all_states: Array = MatchTypes.MatchState.values()
	var table: Dictionary = mm.get_script().get_script_constant_map() \
			.get("_STATE_TRANSITIONS", {})
	_ck(not table.is_empty(), "таблица переходов прочитана из скрипта")
	var covered := 0
	for s in all_states:
		if table.has(s):
			covered += 1
	_ck(covered == all_states.size(),
			"таблица покрывает все %d состояний" % all_states.size())

	var bad := 0
	for from_s in all_states:
		var allowed: Array = table.get(from_s, [])
		for to_s in all_states:
			mm.set("state", from_s)
			var ok: bool = mm.call("set_state", to_s)
			# X→X — идемпотентный no-op (ранний return в set_state), не переход.
			var want: bool = from_s == to_s or allowed.has(to_s)
			if ok != want:
				bad += 1
				print("    FAIL пара %s → %s: ждали %s, получили %s"
						% [String(MatchTypes.MatchState.keys()[int(from_s)]),
						   String(MatchTypes.MatchState.keys()[int(to_s)]),
						   "разрешён" if want else "запрещён",
						   "прошёл" if ok else "отклонён"])
	mm.set("state", MatchTypes.MatchState.LOBBY)
	_ck(bad == 0, "все %d пар совпали с таблицей"
			% [all_states.size() * all_states.size()])

## ── 3.2/3.3 сеть: хост ─────────────────────────────────────────────────────

func _run_host(mm: Node, nm: Node, spawner: Node, nc: Node) -> void:
	var scenario := _arg("--scenario", "normal")
	var err: int = nm.host_game(PORT, MatchTypes.GameMode.COOP_PVE)
	_ck(err == OK, "хост поднят на %d (%s)" % [PORT, scenario])
	if err != OK:
		return

	# Ждём клиента в матче.
	var waited := 0.0
	while (mm.get("players") as Dictionary).size() < 2 and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	if (mm.get("players") as Dictionary).size() < 2:
		_ck(false, "клиент вошёл в матч")
		return
	_ck(true, "клиент в матче: %s" % str((mm.get("players") as Dictionary).keys()))

	if scenario == "straggler":
		await _host_straggler(mm)
		return

	# 3.3: дуэль PVP_1V1, лимит 2 раунда — короче проверка.
	mm.call("set_mode", MatchTypes.GameMode.PVP_1V1)
	mm.set("round_wins_limit", 2)
	var started: bool = mm.call("start_loading", 777)
	_ck(started, "хост: start_loading LOBBY → LOADING_ARENA")
	_ck(int(mm.get("arena_seed")) == 777, "хост: seed арены 777")
	mm.call("confirm_arena_ready")

	# Клиент подтвердит готовность → COUNTDOWN → PLAYING автоматически.
	var playing := false
	waited = 0.0
	while waited < 15.0 and not playing:
		await process_frame
		waited += 1.0 / 60.0
		playing = int(mm.get("state")) == MatchTypes.MatchState.PLAYING
	_ck(playing, "хост: барьер+отсчёт → PLAYING (%.1f с)" % waited)
	if not playing:
		return

	var c_id := 0
	for id in (mm.get("players") as Dictionary).keys():
		if int(id) != 1:
			c_id = int(id)
	var puppet = spawner.get_player(c_id)
	waited = 0.0
	while puppet == null and waited < 10.0:
		await process_frame
		waited += 1.0 / 60.0
		puppet = spawner.get_player(c_id)
	_ck(puppet != null, "сервер видит копию клиента")
	if puppet == null:
		return
	var host_player = spawner.get_player(1)
	_ck(host_player != null, "сервер видит своего игрока")
	if host_player == null:
		return

	# Каст-гейт клиента уже проверен; ждём его отчёт перед убийством.
	if not await _wait_phase("client_playing_checked", 30.0):
		_ck(false, "клиент проверил касты в COUNTDOWN/PLAYING")
		return

	# Раунд 1: убить единственного противника → ROUND_END, счёт ALPHA 1.
	var dealt: int = nc.apply_damage(puppet, 999, Vector3.ZERO, host_player)
	_ck(dealt == 999, "смертельный урон прошёл (%d)" % dealt)
	var round_end := false
	waited = 0.0
	while waited < 10.0 and not round_end:
		await process_frame
		waited += 1.0 / 60.0
		round_end = int(mm.get("state")) == MatchTypes.MatchState.ROUND_END
	_ck(round_end, "хост: смерть противника → ROUND_END")
	var score := (mm.get("score") as Dictionary)
	_ck(int(score.get(MatchTypes.TeamId.TEAM_ALPHA, 0)) == 1,
			"хост: счёт ALPHA = 1 (%s)" % str(score))

	_write_phase("round1_done")
	if not await _wait_phase("client_checked_r1", 40.0):
		_ck(false, "клиент подтвердил раунд 1")
		return

	# Раунд 2: респавн персонажа — вне скоупа Фазы 3, проба оживляет копию
	# вручную, чтобы смерть во втором раунде дошла до менеджера.
	puppet.set("is_dying", false)
	puppet.set("player_hp", 100)
	var started2: bool = mm.call("start_next_round")
	_ck(started2, "start_next_round: ROUND_END → COUNTDOWN")
	var playing2 := false
	waited = 0.0
	while waited < 12.0 and not playing2:
		await process_frame
		waited += 1.0 / 60.0
		playing2 = int(mm.get("state")) == MatchTypes.MatchState.PLAYING
	_ck(playing2, "хост: второй отсчёт → PLAYING")

	var dealt2: int = nc.apply_damage(puppet, 999, Vector3.ZERO, host_player)
	_ck(dealt2 == 999, "второй смертельный урон прошёл (%d)" % dealt2)
	var match_end := false
	waited = 0.0
	while waited < 10.0 and not match_end:
		await process_frame
		waited += 1.0 / 60.0
		match_end = int(mm.get("state")) == MatchTypes.MatchState.MATCH_END
	_ck(match_end, "хост: лимит раундов → MATCH_END")
	var score2 := (mm.get("score") as Dictionary)
	_ck(int(score2.get(MatchTypes.TeamId.TEAM_ALPHA, 0)) == 2,
			"хост: счёт ALPHA = 2 (%s)" % str(score2))
	_write_phase("match_end_done")

## Зависший клиент: не подтверждает загрузку — исключается по таймауту 20 с,
## хост стартует с кем есть (Шаг 3.2).
func _host_straggler(mm: Node) -> void:
	mm.call("start_loading", 12345)
	_ck(int(mm.get("state")) == MatchTypes.MatchState.LOADING_ARENA,
			"хост: LOADING_ARENA (клиент молчит)")
	mm.call("confirm_arena_ready")
	var playing := false
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 35000 and not playing:
		await process_frame
		playing = int(mm.get("state")) == MatchTypes.MatchState.PLAYING
	_ck(playing, "хост: стартовал без зависшего (таймаут 20 с + отсчёт)")
	var keys := (mm.get("players") as Dictionary).keys()
	_ck(keys.size() == 1 and int(keys[0]) == 1,
			"зависший исключён из матча: %s" % str(keys))
	_ck(int(mm.get("arena_seed")) == 12345, "seed арены сохранился")

## ── 3.2/3.3 сеть: клиент ───────────────────────────────────────────────────

func _run_client(mm: Node, nm: Node, spawner: Node, nc: Node) -> void:
	var scenario := _arg("--scenario", "normal")
	if scenario == "straggler":
		await _client_hung(mm, nm, spawner)
		return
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
	var me_id := _my_id()
	# Режим PVP_1V1 хост ставит ПОСЛЕ нашего входа — ждём, не требуем сразу.
	var bravo := false
	waited = 0.0
	while waited < 10.0 and not bravo:
		await process_frame
		waited += 1.0 / 60.0
		bravo = int(mm.call("get_team_of", me_id)) == MatchTypes.TeamId.TEAM_BRAVO
	_ck(bravo, "клиент в матче BRAVO (PVP_1V1)")

	# Ждём барьера от хоста (снимок приносит LOADING_ARENA).
	var loading := false
	waited = 0.0
	while waited < 20.0 and not loading:
		await process_frame
		waited += 1.0 / 60.0
		loading = int(mm.get("state")) == MatchTypes.MatchState.LOADING_ARENA
	_ck(loading, "клиент: LOADING_ARENA от хоста")

	# Отвечаем c2s_arena_ready.
	mm.call("confirm_arena_ready")

	# COUNTDOWN: каст отказывает (гейт в cast_skill).
	var countdown := false
	waited = 0.0
	while waited < 10.0 and not countdown:
		await process_frame
		waited += 1.0 / 60.0
		countdown = int(mm.get("state")) == MatchTypes.MatchState.COUNTDOWN
	_ck(countdown, "клиент: COUNTDOWN после подтверждения")
	var sc = me.get_node_or_null("SpellCasterComponent")
	_ck(sc != null, "у клиента есть SpellCasterComponent")
	if sc == null:
		return
	var unlocked = me.get("unlocked_skills")
	if unlocked != null:
		unlocked["fireball"] = true
	if nc != null:
		nc.call("send_loadout")
	await process_frame
	await process_frame
	var refused_cast: bool = sc.call("cast_with_result", "fireball")
	_ck(not refused_cast, "каст в COUNTDOWN отказал (барьер)")

	# PLAYING: use_skill → request → сервер исполняет → confirmed доезжает.
	var playing := false
	waited = 0.0
	while waited < 12.0 and not playing:
		await process_frame
		waited += 1.0 / 60.0
		playing = int(mm.get("state")) == MatchTypes.MatchState.PLAYING
	_ck(playing, "клиент: PLAYING после отсчёта")
	if not playing:
		return

	var confirmed := [false]
	nc.connect("cast_confirmed",
			func(_pid: int, _sid: String) -> void: confirmed[0] = true)
	var used: bool = me.call("use_skill", "fireball")
	_ck(used, "use_skill в PLAYING отправил запрос")
	var got_confirm := false
	waited = 0.0
	while waited < 10.0 and not got_confirm:
		await process_frame
		waited += 1.0 / 60.0
		got_confirm = bool(confirmed[0])
	_ck(got_confirm, "сервер подтвердил каст (cast_confirmed)")
	_write_phase("client_playing_checked")

	# Раунд 1: клиент — жертва; ждём ROUND_END и счёт в снимке.
	# Синхронизация: ждём фазу хоста ПЕРЕД своим отчётом — иначе наш write
	# выигрывает гонку, хост перезаписывает его round1_done, оба вечно ждут.
	if not await _wait_phase("round1_done", 45.0):
		_ck(false, "дождались раунда 1 от хоста")
		return
	var round_end := false
	waited = 0.0
	while waited < 40.0 and not round_end:
		await process_frame
		waited += 1.0 / 60.0
		round_end = int(mm.get("state")) == MatchTypes.MatchState.ROUND_END
	_ck(round_end, "клиент: смерть жертвы → ROUND_END у обоих")
	var score := (mm.get("score") as Dictionary)
	_ck(int(score.get(MatchTypes.TeamId.TEAM_ALPHA, 0)) == 1,
			"клиент: счёт ALPHA = 1 в снимке")
	_write_phase("client_checked_r1")

	# Раунд 2 → MATCH_END по лимиту.
	var match_end := false
	waited = 0.0
	while waited < 45.0 and not match_end:
		await process_frame
		waited += 1.0 / 60.0
		match_end = int(mm.get("state")) == MatchTypes.MatchState.MATCH_END
	_ck(match_end, "клиент: MATCH_END по лимиту раундов")
	var score2 := (mm.get("score") as Dictionary)
	_ck(int(score2.get(MatchTypes.TeamId.TEAM_ALPHA, 0)) == 2,
			"клиент: счёт ALPHA = 2 в снимке")

## Зависший клиент: входит и молчит (не подтверждает загрузку).
func _client_hung(mm: Node, nm: Node, spawner: Node) -> void:
	var err: int = nm.join_game("127.0.0.1", PORT)
	_ck(err == OK, "клиент подключается (и молчит дальше)")
	if err != OK:
		return
	var waited := 0.0
	while spawner.get_local_player() == null and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	_ck(spawner.get_local_player() != null, "персонаж получен — подтверждения не будет")
	# Хост стартует барьер — мы его игнорируем, ждём исключения по таймауту.
	var excluded := false
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 40000 and not excluded:
		await process_frame
		var keys := (mm.get("players") as Dictionary).keys()
		excluded = keys.size() == 1 and keys.has(1) and not keys.has(_my_id())
	_ck(excluded, "клиент исключён из матча по таймауту: %s"
			% str((mm.get("players") as Dictionary).keys()))
	var playing := false
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 15000 and not playing:
		await process_frame
		playing = int(mm.get("state")) == MatchTypes.MatchState.PLAYING
	_ck(playing, "клиент видит: хост стартовал без него (PLAYING)")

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
