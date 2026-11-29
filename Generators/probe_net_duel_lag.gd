extends SceneTree
## Гейт N3 (06-ответ спеца, Фаза 3): лаг-компенсация + ProjectileManager +
## ритм-античит + DuelManager — всё в одной двухпроцессной пробе.
## Транспорт как в N1: UDP-релей 50 мс в одну сторону (пинг ~100 мс — иначе
## begin_rewind честно отказывается откатывать при ping<=0).
##   python -I _tmp_probe/rtt_relay.py 17831 17830 50 0      (фон)
##   godot --headless -s res://Generators/probe_net_duel_lag.gd -- --role host   (фон)
##   godot --headless -s res://Generators/probe_net_duel_lag.gd -- --role client
## Хост: буфер позиций наполняется; rewound≠live у бегущего клиента; cast
## клиента проходит через отмотку; ритм-валидатор ловит 3 фальшивых бита и
## принимает валидные; дуэль: оффер→accept→одинаковый duel_id у обоих, кольцо
## ~8 м, урон 999 оставляет 1 HP, победа хосту, флаг мобов false после финала.
## Клиент: безвредная net_visual-копия снаряда с catch-up, damage_enabled
## ==false, своя identity получает duel_id, HP сходится к 1, duel_ended + чистка.
## EXIT 0 = PASS (обе стороны).

const PORT_HOST := 17830
const PORT_RELAY := 17831
const PHASE_FILE := "user://probe_net_duel_lag_phase.txt"
const RING_DIST_MIN := 5.5   # ожидаемые ~8 м между дуэлянтами (±запас на физику)
const RING_DIST_MAX := 10.5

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
	Engine.max_fps = 60
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PHASE_FILE))
	print("=== PROBE: N3 lag-comp + projectiles + rhythm + duel (%s) ===" % role)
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

	print("N3 GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

func _wait_frames(n: int) -> void:
	for i in n:
		await process_frame

func _wall_elapsed(sec: float) -> void:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < int(sec * 1000.0):
		await process_frame

func _press(key: Key, down: bool) -> void:
	var ev := InputEventKey.new()
	ev.keycode = key
	ev.physical_keycode = key
	ev.pressed = down
	Input.parse_input_event(ev)
	Input.flush_buffered_events()

## ── Хост ───────────────────────────────────────────────────────────────────

func _run_host(nm: Node, spawner: Node) -> void:
	var err: int = nm.host_game(PORT_HOST, MatchTypes.GameMode.COOP_PVE)
	_ck(err == OK, "хост поднят на %d (клиент через релей %d)" % [PORT_HOST, PORT_RELAY])
	if err != OK:
		return
	var waited := 0.0
	while spawner.get_roster().size() < 2 and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	_ck(spawner.get_roster().size() >= 2, "клиент подключился (roster=%s)" % str(spawner.get_roster()))
	if spawner.get_roster().size() < 2:
		return
	var client_id := 0
	for id in spawner.get_roster():
		if int(id) != 1:
			client_id = int(id)
	var puppet = spawner.get_player(client_id)
	var my_player = spawner.get_player(1)
	_ck(puppet != null and my_player != null, "оба игрока на сервере")
	if puppet == null or my_player == null:
		return

	var lag = root.get_node_or_null("LagCompensation")
	var nc = root.get_node_or_null("NetCombat")
	var dm = root.get_node_or_null("DuelManager")
	var mm = root.get_node_or_null("MatchManager")
	if lag == null or nc == null or dm == null or mm == null:
		_ck(false, "автолоады Фазы 3 на месте (LagComp/NetCombat/DuelManager/Match)")
		return

	# ── 1. Буфер лаг-компенсации: клиент бежит, сервер пишет кольцо ──
	var got := await _wait_phase("moving", 30.0)
	_ck(got, "клиент начал бег (moving)")
	if not got:
		return
	await _wall_elapsed(1.0)
	_ck(lag.history_size(puppet) >= 5,
			"буфер позиций наполняется (%d записей, лимит 20)" % lag.history_size(puppet))

	# Отматка «как видел кастер»: при живом пинге у бегущего клиента позиция
	# 3 тика назад отличается от текущей.
	var diff := 0.0
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 6000 and diff <= 0.1:
		lag.begin_rewind(client_id)
		diff = lag.rewound_position(puppet).distance_to(puppet.global_position)
		lag.end_rewind()
		await process_frame
	_ck(diff > 0.1, "rewound_position ≠ live у бегущего клиента (Δ=%.2f м)" % diff)

	# ── 2. Каст клиента проходит через отмотку (server_cast wrap) ──
	var rewinds_before := int(lag.rewinds_done)
	_write_phase("cast_go")
	got = await _wait_phase("beats_done", 60.0)
	_ck(got, "клиент закончил каст и ритм-фазу (beats_done)")
	if not got:
		return
	await _wall_elapsed(0.6)
	_ck(int(lag.rewinds_done) > rewinds_before and int(lag.last_rewind_peer) == client_id,
			"server_cast отмотал каст удалённого игрока (rewinds %d→%d, peer %d)" %
			[rewinds_before, lag.rewinds_done, lag.last_rewind_peer])

	# ── 3. Ритм-античит: клиент послал валидные + 3 фальшивых бита ──
	_ck(int(nc.get_beat_violations(client_id)) == 3,
			"ритм-валидатор поймал ровно 3 фальшивых бита (факт %d)" % nc.get_beat_violations(client_id))
	_ck(int(nc.get("_last_beat").get(client_id, -1)) == 4,
			"последний ВАЛИДНЫЙ бит принят (last=4, античит не душит честных)")

	# ── 4. Дуэль: оффер → accept → один duel_id у обоих, кольцо ──
	var ended_info: Array = []
	dm.duel_ended.connect(func(duel_id, winner, reason):
		ended_info.append([int(duel_id), int(winner), String(reason)]))
	dm.request_duel(client_id)
	got = await _wait_phase("duel_client_started", 30.0)
	_ck(got, "клиент принял оффер, дуэль началась на обеих машинах")
	if not got:
		return
	await _wall_elapsed(0.8)
	var duel_id := int(dm.active_duel_of(client_id))
	_ck(duel_id != 0 and int(dm.active_duel_of(1)) == duel_id,
			"дуэль id=%d одинакова у хоста и клиента" % duel_id)
	var my_ident = my_player.get_node_or_null("CombatIdentity")
	var puppet_ident = puppet.get_node_or_null("CombatIdentity")
	_ck(my_ident != null and int(my_ident.active_duel_id) == duel_id,
			"identity хоста в дуэли (active_duel_id=%s)" % str(my_ident.active_duel_id if my_ident else null))
	_ck(puppet_ident != null and int(puppet_ident.active_duel_id) == duel_id,
			"identity клиента в дуэли (active_duel_id=%s)" % str(puppet_ident.active_duel_id if puppet_ident else null))
	_ck(bool(mm.mobs_ignore_duelists), "мобы не мешают дуэли (флаг поднят)")

	var ring_d: float = my_player.global_position.distance_to(puppet.global_position)
	_ck(ring_d >= RING_DIST_MIN and ring_d <= RING_DIST_MAX,
			"кольцо: дуэлянты разведены на %.1f м (ожидание ~8)" % ring_d)

	# ── 5. Non-lethal: 999 урона → 1 HP → дуэль окончена, победил хост ──
	var hp_before := int(puppet.get("player_hp"))
	_ck(hp_before > 1, "HP клиента до финала %d (>1)" % hp_before)
	nc.apply_damage(puppet, 999, Vector3.ZERO, my_player)
	await _wall_elapsed(0.8)
	_ck(int(puppet.get("player_hp")) == 1,
			"non-lethal: урон 999 оставил ровно 1 HP (факт %d)" % int(puppet.get("player_hp")))
	_ck(int(dm.active_duel_of(client_id)) == 0 and int(dm.active_duel_of(1)) == 0,
			"дуэль закрыта после финала у обоих")
	_ck(not bool(mm.mobs_ignore_duelists), "флаг мобов опущен после дуэли")
	_ck(not ended_info.is_empty() and ended_info[0][1] == 1,
			"duel_ended: победитель — хост (%s)" % str(ended_info))

	got = await _wait_phase("client_duel_done", 30.0)
	_ck(got, "клиент подтвердил финал и чистку (client_duel_done)")
	_write_phase("host_done")

## ── Клиент ─────────────────────────────────────────────────────────────────

func _run_client(nm: Node, spawner: Node) -> void:
	var err: int = nm.join_game("127.0.0.1", PORT_RELAY)
	_ck(err == OK, "клиент подключается через релей 127.0.0.1:%d" % PORT_RELAY)
	if err != OK:
		return
	var waited := 0.0
	while spawner.get_local_player() == null and waited < 30.0:
		await process_frame
		waited += 1.0 / 60.0
	var me = spawner.get_local_player()
	_ck(me != null, "свой персонаж заспавнился")
	if me == null:
		return

	# Пинг через релей (нужен >0 — иначе отмотка честно отказывает).
	var ping := 0
	waited = 0.0
	while waited < 6.0:
		await _wall_elapsed(0.5)
		waited += 0.5
		ping = int(nm.get_peer_ping(1))
		if ping > 0:
			break
	_ck(ping >= 60 and ping <= 600, "пинг через релей %d мс (60-600)" % ping)

	var dm = root.get_node_or_null("DuelManager")
	var nc = root.get_node_or_null("NetCombat")
	if dm == null or nc == null:
		_ck(false, "DuelManager/NetCombat на клиенте")
		return

	# Бег для буфера позиций и отматки.
	_write_phase("moving")
	_press(KEY_W, true)
	var got := await _wait_phase("cast_go", 30.0)
	_press(KEY_W, false)
	_ck(got, "хост закончил лаг-фазу (cast_go)")
	if not got:
		return
	await _wall_elapsed(0.3)

	# Каст: сервер отмотает, разошлёт net_visual-копию, подтвердит каст.
	var confirmed: Array = []
	var my_id := root.get_multiplayer().get_unique_id()
	nc.cast_confirmed.connect(func(peer, sid):
		if int(peer) == my_id:
			confirmed.append(String(sid)))
	var ok_cast: bool = me.use_skill("fireball")
	_ck(ok_cast, "fireball ушёл в request_cast")
	var got_cast := false
	var w := 0.0
	while w < 6.0 and not got_cast:
		await process_frame
		w += 1.0 / 60.0
		got_cast = confirmed.has("fireball")
	_ck(got_cast, "сервер подтвердил fireball за %.2f с" % w)

	# Безвредная копия снаряда (meta net_visual) приходит клиенту.
	var copies := 0
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 8000 and copies == 0:
		await process_frame
		copies = _count_visual()
	_ck(copies >= 1, "пришла net_visual-копия снаряда с catch-up (%d)" % copies)
	_ck(not NetCombatAPI.damage_enabled(),
			"клиент: damage_enabled()==false — копии безвредны, HP с сервера")

	# Ритм: 2 валидных бита, 3 фальшивых, снова валидный. @rpc-метод — только
	# через .rpc(): прямой вызов исполняется ЛОКАЛЬНО (прогон 3, sender=0).
	nc.report_beat.rpc(1)
	await _wall_elapsed(0.4)
	nc.report_beat.rpc(2)
	nc.report_beat.rpc(50)   # скачок > 4
	nc.report_beat.rpc(1)    # назад по монотонности
	nc.report_beat.rpc(3)    # темп быстрее 250 мс/бит
	await _wall_elapsed(0.6)  # бит 4 = claimed 2 от валидного бита 2 → нужно ≥500 мс
	nc.report_beat.rpc(4)    # снова честный — должен пройти
	_write_phase("beats_done")

	# Дуэль: авто-принимаем оффер; слушатели вешаем ЗАРАНЕЕ — RPC финала
	# может приехать раньше, чем клиент дойдёт до своих ожиданий.
	var started := {"v": false}
	var ended := {"v": false}
	dm.duel_started.connect(func(duel_id, a, b): started["v"] = true)
	dm.duel_ended.connect(func(duel_id, winner, reason): ended["v"] = true)
	dm.duel_offer_received.connect(func(from_peer): dm.respond_duel(true))
	got = await _wait_flag(started, 30.0)
	_ck(got, "дуэль началась (duel_started на клиенте)")
	if not got:
		return
	var my_ident = me.get_node_or_null("CombatIdentity")
	_ck(my_ident != null and int(my_ident.active_duel_id) != 0,
			"своя identity получила duel_id=%s" % str(my_ident.active_duel_id if my_ident else null))
	_write_phase("duel_client_started")

	# Non-lethal: сервер клампит до 1 HP → hp прилетает синком.
	var got_hp := false
	t0 = Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 8000 and not got_hp:
		await process_frame
		got_hp = int(me.get("player_hp")) == 1
	_ck(got_hp, "HP сошлось к 1 (non-lethal финал)")

	# Дуэль окончена + identity чистая (слушатель повешен заранее).
	var got_end := await _wait_flag(ended, 10.0)
	_ck(got_end, "duel_ended получен")
	_ck(my_ident == null or int(my_ident.active_duel_id) == 0,
			"identity очищена после дуэли (active_duel_id=%s)" %
			str(my_ident.active_duel_id if my_ident else null))
	_write_phase("client_duel_done")

	var got_host := await _wait_phase("host_done", 60.0)
	_ck(got_host, "хост завершил проверки (host_done)")

var _copy_target: Node = null  # не используется: поиск копий по всему дереву

func _count_visual() -> int:
	var n := 0
	var stack: Array = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if is_instance_valid(node) and node is Node3D and node.has_meta("net_visual"):
			n += 1
		for c in node.get_children():
			stack.append(c)
	return n

## ── Фазовый файл / аргументы ───────────────────────────────────────────────

func _wait_phase(target: String, timeout_s: float) -> bool:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < int(timeout_s * 1000.0):
		await process_frame
		if _read_phase().begins_with(target):
			return true
	return _read_phase().begins_with(target)

func _wait_flag(d: Dictionary, timeout_s: float) -> bool:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < int(timeout_s * 1000.0):
		await process_frame
		if bool(d.get("v", false)):
			return true
	return bool(d.get("v", false))

func _write_phase(v: String) -> void:
	var f := FileAccess.open(PHASE_FILE, FileAccess.WRITE)
	if f != null:
		f.store_string(v)
		f.close()

func _read_phase() -> String:
	var f := FileAccess.open(PHASE_FILE, FileAccess.READ)
	if f == null:
		return ""
	var v := f.get_as_text()
	f.close()
	return v

func _arg(name: String, default_value: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == name and i + 1 < args.size():
			return String(args[i + 1])
		if String(args[i]).begins_with(name + "="):
			return String(args[i]).substr(name.length() + 1)
	return default_value
