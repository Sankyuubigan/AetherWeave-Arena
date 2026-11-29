extends SceneTree
## Гейт ФИКС 2 + ФИКС 4.1 (06-ответ спеца 28.11.26): двойная симуляция
## и повторный хост. Два процесса: --role host / --role client.
##
##   A) Оффлайн-эталон (ДО сети): вручную заспавненный player.tscn держит W,
##      меряем УСТОЯВШУЮСЯ горизонтальную скорость — ref_speed (симуляция из
##      _physics_process).
##   B) Сеть (спавн по roster): то же — net_speed:
##      (а) dbg_sim_physics == 0 — _physics_process в сети НЕ симулирует;
##      (б) dbg_sim_rollback > 0 — симуляция живёт в _rollback_tick;
##      (в) |net_speed/ref_speed − 1| ≤ 5% — двойного сима нет (был бы ≈×2).
##   C) (только хост) leave() → host_game() снова: MatchManager.players
##      ровно 1, state LOBBY, пир CONNECTION_CONNECTED (гард _pump_ping
##      здоров, «No multiplayer peer» не воспроизводится).
## EXIT 0 = PASS (обе стороны).

const PORT := 17813
const PORT2 := 17814
## Окно измерения — по WALL-CLOCK, не по кадрам: процесс-кадры в headless не
## привязаны к реальному времени (STALL'ы 300-430 мс), физ-кадры идут 60/с,
## тики netfox 30/с. Одинаковый отрезок реального времени = одинаковое
## покрытие симуляции в обеих фазах. Скорость меряем УСТОЯВШУЮСЯ (после
## разгона), сравнивая горизонтальную velocity — дистанция зависела бы от
## доли разгона в окне (36 кадров ловили −78% именно так).
const WARMUP_SEC := 1.0
const MEASURE_SEC := 1.0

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
	print("=== PROBE: без двойной симуляции — ФИКС 2 (%s) ===" % role)
	await process_frame

	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	var mm = root.get_node_or_null("MatchManager")
	if nm == null or spawner == null or mm == null:
		print("FAIL: нет автолоадов")
		quit(1)
		return

	if role == "host":
		await _run_host(nm, spawner, mm)
	else:
		await _run_client(nm, spawner)

	print("NET NO DOUBLE SIM GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

func _wait_frames(n: int) -> void:
	for i in n:
		await process_frame

## Реальное время от старта ожидания (wall-clock, не кадры).
func _wall_elapsed(sec: float) -> void:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < int(sec * 1000.0):
		await process_frame

## ── Фаза A: оффлайн-эталон ─────────────────────────────────────────────────

## Уставшая горизонтальная скорость: W держим WARMUP_SEC (разгон), затем
## усредняем velocity MEASURE_SEC. Скорость — прямой инвариант одной и той
## же симуляции (ФИКС 2), независимый от доли разгона в окне.
func _measure_speed(p: Node) -> float:
	var acc := 0.0
	var samples := 0
	_press(KEY_W, true)
	await _wall_elapsed(WARMUP_SEC)
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < int(MEASURE_SEC * 1000.0):
		await physics_frame
		var v: Vector3 = p.get("velocity")
		acc += Vector2(v.x, v.z).length()
		samples += 1
	_press(KEY_W, false)
	await _wall_elapsed(0.2)
	return acc / maxf(float(samples), 1.0)

func _offline_ref() -> float:
	var p := (load("res://Scenes/player.tscn") as PackedScene).instantiate()
	p.name = "RefPlayer"
	root.add_child(p)
	await _wait_frames(2)
	var s: float = await _measure_speed(p)
	p.queue_free()
	await _wait_frames(2)
	return s

## ── Фаза B: сетевой бег + счётчики ────────────────────────────────────────

func _net_phase(nm: Node, spawner: Node, port: int, join: bool, tag: String) -> float:
	# Подключение с ретраями: фаза A у обеих сторон идёт ДО сети, порт хоста
	# может открыться позже попытки клиента; ENet-коннект тогда умирает молча.
	var me: Node = null
	var err := OK
	# 6 попыток по 5 с: ENet-коннект, созданный ДО bind'а сервера, не сходится
	# даже ретрансмиссией — живым его делает только leave()+rejoin (прогон:
	# join в t=3.11, host_game в t=3.36, статус CONNECTING все 15 с).
	for attempt in range(6):
		if attempt > 0:
			nm.leave()
			await _wall_elapsed(1.0)
		err = nm.join_game("127.0.0.1", port) if join \
				else nm.host_game(port, MatchTypes.GameMode.COOP_PVE)
		print("  [probe %s] t=%.2f попытка %d: join/host err=%d" %
				[tag, Time.get_ticks_msec() / 1000.0, attempt + 1, err])
		if err != OK:
			return 0.0
		var waited := 0.0
		while spawner.get_local_player() == null and waited < 5.0:
			await process_frame
			waited += 1.0 / 60.0
			# Диагностика раз в секунду: статус ENet-пира в ожидании спавна.
			if int(waited * 60.0) % 60 == 0:
				var peer = root.get_multiplayer().multiplayer_peer
				var st := "null" if peer == null else str(peer.get_connection_status())
				print("  [probe %s] t=%.2f жду спавн, статус=%s" %
						[tag, Time.get_ticks_msec() / 1000.0, st])
		me = spawner.get_local_player()
		if me != null:
			break
	_ck(me != null, "%s: свой персонаж" % tag)
	if me == null:
		return 0.0
	await _wall_elapsed(0.5)  # стабилизация репликации после спавна
	me.set("dbg_sim_physics", 0)
	me.set("dbg_sim_rollback", 0)
	var net_speed: float = await _measure_speed(me)
	var phys_cnt := int(me.get("dbg_sim_physics"))
	var roll_cnt := int(me.get("dbg_sim_rollback"))
	_ck(phys_cnt == 0,
			"(%s а) _physics_process вызвал _simulate 0 раз (факт %d)" % [tag, phys_cnt])
	_ck(roll_cnt > 0,
			"(%s б) симуляция живёт в _rollback_tick (%d вызовов)" % [tag, roll_cnt])
	return net_speed

## ── Хост ───────────────────────────────────────────────────────────────────

func _run_host(nm: Node, spawner: Node, mm: Node) -> void:
	print("--- Фаза A: оффлайн-эталон ---")
	var ref_speed: float = await _offline_ref()
	_ck(ref_speed > 1.0, "оффлайн-эталон значим (%.2f м/с)" % ref_speed)
	if ref_speed <= 1.0:
		return
	print("--- Фаза B: сетевой бег (хост) ---")
	var net_speed: float = await _net_phase(nm, spawner, PORT, false, "host")
	var ratio := net_speed / maxf(ref_speed, 0.001)
	_ck(absf(ratio - 1.0) <= 0.05, "(host в) скорость сеть/оффлайн = %.3f (±5%%)" % ratio)

	# Хост НЕ спешит в фазу C: клиент замеряет свою скорость ПОСЛЕ нас, и
	# leave() закроет порт у него под ногами (ловили: клиент стучался в 17813,
	# хост уже переехал на 17814). Держим сеть, пока клиент не отвалился сам.
	# СНАЧАЛА ждём подключение: «roster >= 2» при так и не подключившемся
	# клиенте выходит мгновенно, и хост уезжал на 17814 под ногами клиента
	# (гонка прогонов: join в t=3.11 против host_game в t=3.36 не сходится).
	print("--- Ожидание клиента (подключение + замер + выход) ---")
	var w2 := 0.0
	while spawner.get_roster().size() < 2 and w2 < 30.0:
		await process_frame
		w2 += 1.0 / 60.0
	_ck(spawner.get_roster().size() >= 2,
			"клиент подключился до фазы C (roster=%s)" % str(spawner.get_roster()))
	w2 = 0.0
	while spawner.get_roster().size() >= 2 and w2 < 120.0:
		await process_frame
		w2 += 1.0 / 60.0
	_ck(spawner.get_roster().size() < 2, "клиент завершил замер и отключился")

	print("--- Фаза C: leave() → host_game() ---")
	nm.leave()
	var waited := 0.0
	while nm.is_networked() and waited < 10.0:
		await process_frame
		waited += 1.0 / 60.0
	_ck(not nm.is_networked(), "leave(): сеть остановлена")
	await _wait_frames(10)
	_ck(int(mm.get("players").size()) == 0,
			"после leave() состав матча очищен (%d)" % mm.get("players").size())
	var err2: int = nm.host_game(PORT2, MatchTypes.GameMode.COOP_PVE)
	_ck(err2 == OK, "повторный host_game на %d" % PORT2)
	waited = 0.0
	var connected := false
	while waited < 10.0 and not connected:
		await process_frame
		waited += 1.0 / 60.0
		var peer = root.get_multiplayer().multiplayer_peer
		connected = peer != null \
				and peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
	_ck(connected, "пир CONNECTION_CONNECTED (гард _pump_ping здоров)")
	_ck(int(mm.get("players").size()) == 1,
			"(г) MatchManager.players ровно 1 (%d)" % mm.get("players").size())
	_ck(int(mm.get("state")) == int(MatchTypes.MatchState.LOBBY), "state = LOBBY")

## ── Клиент ─────────────────────────────────────────────────────────────────

func _run_client(nm: Node, spawner: Node) -> void:
	print("--- Фаза A: оффлайн-эталон ---")
	var ref_speed: float = await _offline_ref()
	_ck(ref_speed > 1.0, "оффлайн-эталон значим (%.2f м/с)" % ref_speed)
	if ref_speed <= 1.0:
		return
	print("--- Фаза B: сетевой бег (клиент) ---")
	var net_speed: float = await _net_phase(nm, spawner, PORT, true, "client")
	var ratio := net_speed / maxf(ref_speed, 0.001)
	_ck(absf(ratio - 1.0) <= 0.05, "(client в) скорость сеть/оффлайн = %.3f (±5%%)" % ratio)

## ── Синтетические клавиши / аргументы ──────────────────────────────────────

func _press(key: Key, down: bool) -> void:
	var ev := InputEventKey.new()
	ev.keycode = key
	ev.physical_keycode = key
	ev.pressed = down
	Input.parse_input_event(ev)
	Input.flush_buffered_events()

func _arg(name: String, default_value: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == name and i + 1 < args.size():
			return String(args[i + 1])
		if String(args[i]).begins_with(name + "="):
			return String(args[i]).substr(name.length() + 1)
	return default_value
