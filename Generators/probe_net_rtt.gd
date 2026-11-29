extends SceneTree
## Гейт N1 (06-ответ спеца): RTT-гейт Фазы 2 — эмуляция 100 мс RTT + 2% потерь.
## netfox симулятора сети НЕ имеет (проверено grep по аддону) — ставим UDP-релей
## между процессами (_tmp_probe/rtt_relay.py): 50 мс в каждую сторону, 2% дроп.
## Хост слушает НАСТОЯЩИЙ порт 17820, клиент подключается к релею 17821.
##   python -I _tmp_probe/rtt_relay.py 17821 17820 50 2        (фон)
##   godot --headless -s res://Generators/probe_net_rtt.gd -- --role host   (фон)
##   godot --headless -s res://Generators/probe_net_rtt.gd -- --role client
## Клиент: спавн через релей; измеренный пинг 60-600 мс (доказательство, что
## релей в пути); предсказание живо (rollback>0, physics==0); скорость
## сеть/оффлайн 0.85-1.15 (при 100 мс RTT допуск шире гейта 0 RTT — там 1.000);
## yaw по мыши; каст fireball подтверждён ≤6 с. Хост: копия клиента движется
## и её yaw сходится с input_yaw клиента. EXIT 0 = PASS (обе стороны).

const PORT_HOST := 17820
const PORT_RELAY := 17821
const PHASE_FILE := "user://probe_net_rtt_phase.txt"
const WARMUP_SEC := 1.0
const MEASURE_SEC := 1.0
const DX := 120.0
const DY := -40.0
const N_EVENTS := 30
## Шире гейта 0 RTT (там YAW_TOL 0.05 и ratio ±5%): 1-2 потерянных тика ввода
## при 2% дропа сдвигают момент схождения на тик, не ломая инвариант.
const YAW_TOL := 0.15
const PING_MIN_MS := 60
const PING_MAX_MS := 600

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
	# Фазовый файл одноразовый: обе стороны стирают его на старте (гонки нет —
	# клиент стартует на ~4 с позже и успевает стереть чужой host_done до
	# собственного ожидания).
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PHASE_FILE))
	print("=== PROBE: RTT 100 мс + 2%% потерь через релей — N1 (%s) ===" % role)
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

	print("NET RTT GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

func _wait_frames(n: int) -> void:
	for i in n:
		await process_frame

## Реальное время (wall-clock) — счётчик кадров в headless едет в разы быстрее
## реального времени (урок D3 straggler).
func _wall_elapsed(sec: float) -> void:
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < int(sec * 1000.0):
		await process_frame

## ── Общее: устоявшаяся горизонтальная скорость (гейт ФИКС 2) ────────────────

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
	_ck(err == OK, "хост поднят на %d (клиент придёт через релей %d)" % [PORT_HOST, PORT_RELAY])
	if err != OK:
		return
	var waited := 0.0
	while spawner.get_roster().size() < 2 and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
		if int(waited * 60.0) % 60 == 0:
			print("  [probe host] t=%.2f жду клиента через релей..." % (Time.get_ticks_msec() / 1000.0))
	_ck(spawner.get_roster().size() >= 2, "клиент подключился через релей (roster=%s)" % str(spawner.get_roster()))
	if spawner.get_roster().size() < 2:
		return
	var client_id := 0
	for id in spawner.get_roster():
		if int(id) != 1:
			client_id = int(id)
	var puppet = spawner.get_player(client_id)
	_ck(puppet != null, "копия клиента на сервере")
	if puppet == null:
		return
	var pos0: Vector3 = puppet.global_position

	# Фаза клиента (спавн, пинг, скорость, мышь, каст) — до 90 с. Потом
	# схождение yaw копии с input_yaw клиента (абсолютное значение ввода,
	# задержка релея только сдвигает момент схождения) и суммарный пробег.
	var got := await _wait_phase("client_done", 90.0)
	_ck(got, "клиент завершил свою фазу (client_done)")
	if not got:
		return
	await _wall_elapsed(0.8)
	var yaw_exp := _expected_yaw(float(puppet.get("mouse_sensitivity")))
	var dyaw := absf(wrapf(puppet.rotation.y - yaw_exp, -PI, PI))
	_ck(dyaw < YAW_TOL,
			"yaw копии на сервере ≈ input_yaw клиента (Δ=%.3f рад, tol=%.2f)" % [dyaw, YAW_TOL])
	var dd: Vector3 = puppet.global_position - pos0
	_ck(Vector2(dd.x, dd.z).length() >= 0.5,
			"копия клиента бежит из ввода через 100 мс RTT (%.2f м суммарно)" % Vector2(dd.x, dd.z).length())
	_write_phase("host_done")

func _expected_yaw(sens: float) -> float:
	return wrapf(-DX * N_EVENTS * sens, -PI, PI)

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
		if int(waited * 60.0) % 60 == 0:
			var peer = root.get_multiplayer().multiplayer_peer
			var st := "null" if peer == null else str(peer.get_connection_status())
			print("  [probe client] t=%.2f жду спавн, статус=%s" %
					[Time.get_ticks_msec() / 1000.0, st])
	var me = spawner.get_local_player()
	_ck(me != null, "свой персонаж спавнится сквозь 100 мс RTT")
	if me == null:
		return

	# 1) Измеренный пинг: RPC-эхо через релей = 2×50 мс + обработка.
	var ping := 0
	waited = 0.0
	while waited < 6.0:
		await _wall_elapsed(0.5)
		waited += 0.5
		ping = int(nm.get_peer_ping(1))
		if ping > 0:
			break
	_ck(ping >= PING_MIN_MS and ping <= PING_MAX_MS,
			"пинг через релей %d мс (ожидание %d-%d, релей реально в пути)" % [ping, PING_MIN_MS, PING_MAX_MS])

	# 2) Оффлайн-эталон и сетевой бег (как в гейте ФИКС 2, но через 100 мс RTT).
	var ref_speed: float = await _offline_ref()
	_ck(ref_speed > 1.0, "оффлайн-эталон значим (%.2f м/с)" % ref_speed)
	if ref_speed <= 1.0:
		return
	await _wall_elapsed(0.5)
	me.set("dbg_sim_physics", 0)
	me.set("dbg_sim_rollback", 0)
	var net_speed: float = await _measure_speed(me)
	var phys_cnt := int(me.get("dbg_sim_physics"))
	var roll_cnt := int(me.get("dbg_sim_rollback"))
	_ck(phys_cnt == 0, "(а) _physics_process не симулирует в сети (факт %d)" % phys_cnt)
	_ck(roll_cnt > 0, "(б) предсказание живёт в _rollback_tick (%d вызовов)" % roll_cnt)
	var ratio := net_speed / maxf(ref_speed, 0.001)
	_ck(absf(ratio - 1.0) <= 0.15,
			"(в) скорость сеть/оффлайн = %.3f (±15%% при 100 мс RTT)" % ratio)

	# 3) Мышь → yaw (реальный путь apply_mouse_motion, как в гейте ФИКС 1).
	var pi = me.get_node_or_null("LocalPlayerRig/PlayerInput")
	_ck(pi != null, "LocalPlayerRig/PlayerInput есть")
	if pi == null:
		return
	for i in N_EVENTS:
		pi.apply_mouse_motion(Vector2(DX, DY))
		await process_frame
	# Пауза на схождение: тело обновляется в _rollback_tick (30 Гц), события
	# шли по процесс-кадрам — последние несколько должны пройти через тики.
	# (без паузы ловили rotation.y на 0.24 рад позади накопителя)
	await _wall_elapsed(0.5)
	var sens: float = float(me.get("mouse_sensitivity"))
	var yaw_exp := _expected_yaw(sens)
	var yaw_now: float = float(pi.get("input_yaw"))
	_ck(absf(wrapf(yaw_now - yaw_exp, -PI, PI)) < 0.001,
			"input_yaw клиента = %.3f (ожидалось %.3f)" % [yaw_now, yaw_exp])
	_ck(absf(wrapf(me.rotation.y - yaw_exp, -PI, PI)) < YAW_TOL,
			"тело клиента следует за yaw (предсказание, rotation.y=%.3f)" % me.rotation.y)

	# 4) Каст стартового скилла подтверждается сервером сквозь RTT+потери.
	var nc = root.get_node_or_null("NetCombat")
	_ck(nc != null, "NetCombat есть")
	if nc == null:
		return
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
	_ck(got_cast, "сервер подтвердил fireball за %.2f с (RTT+2%% потерь)" % w)

	_write_phase("client_done yaw=%.4f" % yaw_exp)
	print("  [probe client] фаза завершена, жду host_done...")
	var got_host := await _wait_phase("host_done", 60.0)
	_ck(got_host, "хост завершил проверки (host_done)")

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
