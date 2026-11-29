extends SceneTree
## Гейт N4 (Фаза 4, ССОТ «24.11.26 Кооператив (сеть).md»): PVPVE —
## серверные враги + марионетки на клиенте. Транспорт как N1/N3:
## UDP-релей 50 мс в одну сторону + 2% потерь (мобы должны быть плавными
## при 100 мс RTT).
##   python -I _tmp_probe/rtt_relay.py listen_port target_port delay_ms drop_pct
##   ... 17841 17840 50 2
##   godot --headless -s res://Generators/probe_net_pvpve.gd -- --role host   (фон)
##   godot --headless -s res://Generators/probe_net_pvpve.gd -- --role client
## Хост: 13 РЕАЛЬНЫХ врагов (5 Melee r=16, 5 Ranged r=26, 3 EliteBot r=36)
##   около игроков; группа net_enemies = 13; трафик батчей <45 КБ/с;
##   Performance.TIME_PHYSICS <3 мс/тик при симуляции ИИ.
## Клиент: 13 пуппетов EnemyNetSync, приём <45 КБ/с, ~20 батчей/с,
##   скачок рендера любого пуппета <1.5 м за кадр (плавность при 100 мс).
## EXIT 0 = PASS (обе стороны).

const PORT_HOST := 17840
const PORT_RELAY := 17841
const PHASE_FILE := "user://probe_net_pvpve_phase.txt"
const TRAFFIC_LIMIT := 45000   # бюджет гейта ССОТ
const MEASURE_SEC := 6.0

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
	print("=== PROBE: N4 PVPVE enemies+пуппеты (%s) ===" % role)
	await process_frame

	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	var ens = root.get_node_or_null("EnemyNetSync")
	if nm == null or spawner == null or ens == null:
		print("FAIL: нет автолоадов (NetworkManager/PlayerSpawner/EnemyNetSync)")
		quit(1)
		return

	if role == "host":
		await _run_host(nm, spawner, ens)
	else:
		await _run_client(nm, spawner, ens)

	print("N4 PVPVE GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

func _wait_frames(n: int) -> void:
	for i in n:
		await process_frame

func _wall_elapsed(sec: float) -> void:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < int(sec * 1000.0):
		await process_frame

## ── Хост ───────────────────────────────────────────────────────────────────

func _run_host(nm: Node, spawner: Node, ens: Node) -> void:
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
	await _wall_elapsed(0.5)

	# 13 РЕАЛЬНЫХ врагов вокруг живых игроков (кольца как в HellArena).
	var spawned := _spawn_enemies(spawner)
	_ck(spawned == 13, "13 врагов заспавнено (факт %d)" % spawned)
	if spawned < 13:
		return
	await _wall_elapsed(0.5)
	# get_nodes_in_group — метод SceneTree (self), у root/Window его НЕТ.
	_ck(get_nodes_in_group("net_enemies").size() == 13,
			"группа net_enemies = 13")

	# Окно измерения: цена физ-тика при 13 ИИ + трафик батчей.
	print("--- Замер %s с: ИИ 13 мобов, снапшоты 20 Гц ---" % MEASURE_SEC)
	var max_ms := 0.0
	var sum_ms := 0.0
	var samples := 0
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < int(MEASURE_SEC * 1000.0):
		await physics_frame
		var ms: float = Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
		max_ms = maxf(max_ms, ms)
		sum_ms += ms
		samples += 1
	var avg_ms := sum_ms / maxf(float(samples), 1.0)
	var bps := int(ens.get_bytes_per_sec())
	_ck(avg_ms < 3.0, "сервер: средняя цена физ-тика %.2f мс < 3 (пик %.2f)" % [avg_ms, max_ms])
	_ck(bps < TRAFFIC_LIMIT, "сервер: трафик снапшотов %d Б/с < 45 000" % bps)
	print("  [host] реестр id: %d, батчей отправлено: %d" %
			[ens._id_of_name.size(), ens._server_batch])

	_write_phase("measured")
	var got := await _wait_phase("client_done", 90.0)
	_ck(got, "клиент подтвердил замеры пуппетов (client_done)")
	_write_phase("host_done")

## Спавн 13 врагов: 5 melee r=16 + 5 ranged r=26 + 3 elite r=36 вокруг игроков.
func _spawn_enemies(spawner: Node) -> int:
	var center := Vector3.ZERO
	var players: Array = []
	for pid in spawner.get_roster():
		var p = spawner.get_player(pid)
		if p is Node3D and is_instance_valid(p):
			players.append((p as Node3D).global_position)
	if not players.is_empty():
		center = players[0]
	print("  [host] центр спавна мобов: %s (игроков: %d)" % [center, players.size()])
	var plans: Array = [
		["res://Logic/Enemies/HellMeleeEnemy.gd", 5, 16.0, "Melee_"],
		["res://Logic/Enemies/HellRangedEnemy.gd", 5, 26.0, "Ranged_"],
		["res://Logic/Enemies/EliteBotEnemy.gd", 3, 36.0, "EliteBot_"],
	]
	var n := 0
	for plan in plans:
		var script := load(plan[0]) as GDScript
		if script == null:
			continue
		for i in int(plan[1]):
			var e: Node3D = script.new()
			var ang := TAU * float(i) / float(plan[1])
			e.name = "%s%d" % [plan[3], i]
			e.position = center + Vector3(cos(ang), 0.0, sin(ang)) * float(plan[2])
			root.add_child(e)
			n += 1
	return n

## ── Клиент ─────────────────────────────────────────────────────────────────

func _run_client(nm: Node, spawner: Node, ens: Node) -> void:
	# --direct=1: без релея, прямо в 17840 (диагностика потери unreliable).
	var direct := _arg("--direct", "0") == "1"
	var port := PORT_HOST if direct else PORT_RELAY
	# Мониторы соединения: peer_connected/connected_to_server — ENet-уровень
	# ок; их отсутствие = handshake не сходится сам, а не RPC виноват.
	var mp := root.get_multiplayer()
	mp.peer_connected.connect(func(id: int) -> void: print("  [probe] peer_connected id=%d t=%dms" % [id, Time.get_ticks_msec()]))
	mp.connected_to_server.connect(func() -> void: print("  [probe] connected_to_server t=%dms" % Time.get_ticks_msec()))
	mp.connection_failed.connect(func() -> void: print("  [probe] connection_failed t=%dms" % Time.get_ticks_msec()))
	# Ретраи как в no_double_sim: ENet-коннект ДО bind'а сервера не сходится.
	var joined := false
	for attempt in range(6):
		if attempt > 0:
			nm.leave()
			await _wall_elapsed(1.0)
		var err: int = nm.join_game("127.0.0.1", port)
		print("  [client] попытка %d: join_game err=%d" % [attempt, err])
		if err != OK:
			continue
		var w := 0.0
		while spawner.get_local_player() == null and w < 5.0:
			await process_frame
			w += 1.0 / 60.0
		if spawner.get_local_player() != null:
			joined = true
			break
	_ck(joined, "клиент подключился через релей (свой персонаж)")
	if not joined:
		return

	# Пинг через релей.
	var ping := 0
	var waited := 0.0
	while waited < 6.0:
		await _wall_elapsed(0.5)
		waited += 0.5
		ping = int(nm.get_peer_ping(1))
		if ping > 0:
			break
	_ck(ping >= 60 and ping <= 600, "пинг через релей %d мс (60-600)" % ping)

	# 13 пуппетов (спавн-пакеты reliable).
	var w2 := 0.0
	while ens.puppet_count() < 13 and w2 < 15.0:
		await process_frame
		w2 += 1.0 / 60.0
	_ck(ens.puppet_count() == 13, "13 пуппетов на клиенте (факт %d)" % ens.puppet_count())
	if ens.puppet_count() != 13:
		return

	# Окно замера: батчи/с, байты/с, скачки рендера.
	# Плавность — ГОРИЗОНТАЛЬНАЯ (Vector2 x/z): в -s-пробе нет арены, мобы и
	# игроки в свободном падении, вертикальная скорость растёт без пола и
	# даёт ложные скачки (прецедент: probe_net_rollback, C-блок).
	print("--- Замер %s с: пуппеты ---" % MEASURE_SEC)
	var batches_before := int(ens.batches_recv)
	var max_jump := 0.0
	var prev: Dictionary = {}   # puppet → последняя позиция
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < int(MEASURE_SEC * 1000.0):
		await process_frame
		for id in ens._puppets.keys():
			var p = ens._puppets[id]
			if p == null or not is_instance_valid(p) or not p.visible:
				continue
			var pos: Vector3 = p.global_position
			var p2 := Vector2(pos.x, pos.z)
			if prev.has(id):
				var jump: float = p2.distance_to(prev[id])
				max_jump = maxf(max_jump, jump)
			prev[id] = p2
	var batches_per_sec := float(int(ens.batches_recv) - batches_before) / MEASURE_SEC
	var rbps := int(ens.get_recv_bytes_per_sec())
	print("  [client] raw: batches_got=%d batches_recv=%d" % [int(ens.batches_got), int(ens.batches_recv)])
	_ck(batches_per_sec >= 15.0 and batches_per_sec <= 25.0,
			"батчей/с %.1f (ожидание ~20)" % batches_per_sec)
	_ck(rbps < TRAFFIC_LIMIT, "клиент: приём %d Б/с < 45 000" % rbps)
	_ck(max_jump < 1.5, "мобы плавные: макс скачок рендера %.3f м < 1.5" % max_jump)
	print("  [client] пинг %d мс, лаг рендера = %d мс интерп + пинг" % [ping, ens._puppets.values()[0].INTERP_DELAY_MS])

	_write_phase("client_done")
	await _wait_phase("host_done", 60.0)

## ── Фазовый файл / аргументы ───────────────────────────────────────────────

func _wait_phase(target: String, timeout_s: float) -> bool:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < int(timeout_s * 1000.0):
		await process_frame
		if _read_phase().begins_with(target):
			return true
	return _read_phase().begins_with(target)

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
