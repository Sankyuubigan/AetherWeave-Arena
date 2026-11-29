extends SceneTree
## Гейт ФИКС 1 (06-ответ спеца 28.11.26): мышь/yaw по сети.
## Нужны два реальных ENet-пира: запуск ДВУМЯ процессами
##   godot --headless -s res://Generators/probe_net_mouse_yaw.gd -- --role host
##   godot --headless -s res://Generators/probe_net_mouse_yaw.gd -- --role client
## (одиночный запуск = FAIL «клиент подключился» — это НЕ регресс).
##
## Клиенту скармливается N синтетических движений мыши (relative = 120,-40):
##   1) input_yaw накопителя PlayerInput изменился ровно на -Σ(rel.x·sens)
##      (тело НИКЕМ не крутится напрямую — ФИКС 1.1);
##   2) CameraRig повернулся и по pitch (cam_pitch = clamp(pitch0-Σrel.y·sens)),
##      и по yaw (spring_arm ушёл с нулевым лагом — ФИКС 1.4);
##   3) тело клиента следует за proxy.yaw (предсказание);
##   4) сервер: NetInputProxy клиента получил ожидаемый yaw, и rotation.y
##      марионетки совпал с ним (допуск 0.05 рад) — сервер крутит копию
##      из СЕТЕВОГО ввода, а не из тела (ФИКС 1.2/1.3).
## EXIT 0 = PASS (обе стороны).

const PORT := 17811
const N_EVENTS := 6
const DX := 120.0
const DY := -40.0
const YAW_TOL := 0.05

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
	print("=== PROBE: мышь/yaw по сети — ФИКС 1 (%s) ===" % role)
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

	print("NET MOUSE YAW GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

func _expected_yaw(sens: float) -> float:
	return wrapf(-DX * N_EVENTS * sens, -PI, PI)

func _expected_pitch(pitch0: float, sens: float) -> float:
	return clampf(pitch0 - DY * N_EVENTS * sens, -1.2, 1.2)

## ── Хост ───────────────────────────────────────────────────────────────────

func _run_host(nm: Node, spawner: Node) -> void:
	var err: int = nm.host_game(PORT, MatchTypes.GameMode.COOP_PVE)
	_ck(err == OK, "хост поднят на %d" % PORT)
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
	_ck(puppet != null, "копия клиента на сервере")
	if puppet == null:
		return
	var sens: float = float(puppet.get("mouse_sensitivity"))
	var expected := _expected_yaw(sens)
	_ck(absf(expected) > 0.1, "санити: ожидаемый yaw значим (%.3f рад, sens=%.4f)" % [expected, sens])
	# Ждём сходимость: ввод едет тиками (30 Гц), сервер крутит марионетку.
	var converged := false
	var waited2 := 0.0
	while waited2 < 8.0 and not converged:
		await process_frame
		waited2 += 1.0 / 60.0
		if not is_instance_valid(puppet):
			break
		converged = absf(wrapf(puppet.rotation.y - expected, -PI, PI)) < YAW_TOL
	_ck(converged, "сервер: Player_%d.rotation.y ≈ input_yaw клиента (±%.2f рад)" % [client_id, YAW_TOL])
	var proxy = puppet.get_node_or_null("NetInputProxy")
	if proxy != null:
		var pyaw: float = float(proxy.get("yaw"))
		_ck(absf(wrapf(pyaw - expected, -PI, PI)) < 0.001,
				"NetInputProxy клиента получил yaw (%.3f)" % pyaw)
	else:
		_ck(false, "NetInputProxy марионетки есть")

## ── Клиент ─────────────────────────────────────────────────────────────────

func _run_client(nm: Node, spawner: Node) -> void:
	var err: int = nm.join_game("127.0.0.1", PORT)
	_ck(err == OK, "клиент подключается к 127.0.0.1:%d" % PORT)
	if err != OK:
		return
	var waited := 0.0
	while spawner.get_local_player() == null and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	var me = spawner.get_local_player()
	_ck(me != null, "клиент получил своего персонажа")
	if me == null:
		return
	var pi = me.get_node_or_null("LocalPlayerRig/PlayerInput")
	_ck(pi != null, "LocalPlayerRig/PlayerInput есть")
	var rig = me.get("_cam_rig")
	_ck(rig != null, "CameraRig создан")
	if pi == null or rig == null:
		return
	var sens: float = float(me.get("mouse_sensitivity"))
	var expected := _expected_yaw(sens)
	var pitch0: float = float(rig.get("cam_pitch"))
	var arm = rig.get("spring_arm")
	_ck(arm != null, "spring_arm жив")
	if arm == null:
		return
	# Два кадра — rig._process успевает выставить spring_arm до замера.
	await process_frame
	await process_frame
	var arm0: Vector3 = arm.global_transform.origin

	# Синтетическая мышь: N событий с шагом в кадр (реальный путь apply_mouse_motion).
	for i in N_EVENTS:
		pi.apply_mouse_motion(Vector2(DX, DY))
		await process_frame
	# 30+ тиков сети на доставку ввода и симуляцию (30 Гц ≈ 1 с).
	for i in range(75):
		await process_frame

	# 1) накопитель yaw: точная арифметика ФИКС 1.1.
	var yaw_now: float = float(pi.get("input_yaw"))
	_ck(absf(wrapf(yaw_now - expected, -PI, PI)) < 0.001,
			"input_yaw = %.3f (ожидалось %.3f)" % [yaw_now, expected])
	# 2) камера: pitch И yaw.
	var pitch_now: float = float(rig.get("cam_pitch"))
	var pitch_exp := _expected_pitch(pitch0, sens)
	_ck(absf(pitch_now - pitch_exp) < 0.001,
			"cam_pitch повернулся: %.3f (ожидалось %.3f)" % [pitch_now, pitch_exp])
	var arm_now: Vector3 = arm.global_transform.origin
	_ck((arm_now - arm0).length() > 0.05,
			"spring_arm ушёл по yaw (Δ %.3f м)" % (arm_now - arm0).length())
	# 3) тело следует за proxy.yaw (предсказание клиента).
	_ck(absf(wrapf(me.rotation.y - expected, -PI, PI)) < YAW_TOL,
			"тело клиента следует за yaw (rotation.y=%.3f)" % me.rotation.y)

## ── Аргументы ──────────────────────────────────────────────────────────────

func _arg(name: String, default_value: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == name and i + 1 < args.size():
			return String(args[i + 1])
		if String(args[i]).begins_with(name + "="):
			return String(args[i]).substr(name.length() + 1)
	return default_value
