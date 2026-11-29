extends SceneTree
## Баг юзера 28.11.26 «хост → создать → всё лагает, персонаж медленный»:
## headless-прогон дал 1.0x стоимости кадра — рендер не участвовал. Этот
## пробник идёт ОКОННЫМ (запуск БЕЗ --headless): vsync выключен, честный
## рендер; меряем (а) средний/макс кадр мс и (б) РЕАЛЬНУЮ скорость бега
## по W через Input.parse_input_event (не proxy.move_dir — его перебивает
## _capture_input, артефакт пробника 28.11.26).
##   godot -s res://Generators/probe_host_cost_win.gd
## Гейты: скорость хоста 0.85–1.15 от офлайна; кадр хоста < офлайн×1.5+4.
## EXIT 0 = все PASS.

const PORT := 17864
const RUN_FRAMES := 90  # 1.5 с бега на 60 Гц физики
var fails := 0

func _ck(cond: bool, label: String) -> void:
	if cond:
		print("  PASS  %s" % label)
	else:
		fails += 1
		print("  FAIL  %s" % label)

func _init() -> void:
	call_deferred("_run")

func _key(code: Key, down: bool) -> void:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.physical_keycode = code
	ev.pressed = down
	Input.parse_input_event(ev)

## [0] avg мс, [1] max мс — по process-кадрам (рендер включён).
func _frame_cost(frames: int) -> Array:
	var total := 0.0
	var mx := 0.0
	for i in frames:
		var t0 := Time.get_ticks_usec()
		await process_frame
		var dt := float(Time.get_ticks_usec() - t0) / 1000.0
		total += dt
		mx = maxf(mx, dt)
	return [total / float(frames), mx]

## Скорость бега по зажатому W (м/с, горизонталь). Возвращает [скорость,
## 0.0] + печатает диагностику: тики/с, sim-вызовы/с, proxy.move_dir,
## velocity, фокус GUI, factor. verbose=true → сэмплы Z каждый физкадр.
func _run_speed(player: Node3D, verbose: bool = false) -> Array:
	var p0: Vector3 = player.global_position
	var zs: PackedFloat64Array = PackedFloat64Array()
	var ntime = root.get_node_or_null("NetworkTime")
	var tick0: int = int(ntime.get("tick")) if ntime != null else -1
	var sim0: int = int(player.get("dbg_sim_rollback"))
	var focus0 = player.get_viewport().gui_get_focus_owner()
	_key(KEY_W, true)
	var mid_proxy = null
	var mid_vel = Vector3.ZERO
	for i in RUN_FRAMES:
		await physics_frame
		zs.append(player.global_position.z)
		if i == RUN_FRAMES / 2:
			mid_proxy = player.get_node_or_null("NetInputProxy")
	_key(KEY_W, false)
	var tick1: int = int(ntime.get("tick")) if ntime != null else -1
	var sim1: int = int(player.get("dbg_sim_rollback"))
	var focus1 = player.get_viewport().gui_get_focus_owner()
	var dt := float(RUN_FRAMES) / 60.0
	var sp := player.global_position.distance_to(p0) / dt
	var end_proxy = player.get_node_or_null("NetInputProxy")
	var line := "  DIAG  скорость=%.2f м/с | тики/с=%.1f | sim/с=%.1f | factor=%.1f" % [
			sp,
			(float(tick1 - tick0) / dt) if tick0 >= 0 else -1.0,
			(float(sim1 - sim0) / dt),
			float(player.call("_net_physics_factor"))]
	line += " | local_control=%s | run_speed=%s" % [
			str(player.get("local_control")), str(player.get("run_speed"))]
	line += " | mid: move_dir=%s vel=%s | end: move_dir=%s vel=%s | фокус=%s/%s" % [
			str(mid_proxy.get("move_dir")) if mid_proxy != null else "нет-proxy",
			str(mid_vel),
			str(end_proxy.get("move_dir")) if end_proxy != null else "нет-proxy",
			str(player.get("velocity")),
			str(focus0), str(focus1)]
	print(line)
	if verbose:
		var s := ""
		for i in mini(RUN_FRAMES, 30):
			s += "%.2f " % zs[i]
		print("  DIAG  Z-сэмплы (каждый физкадр, первые 30): ", s)
		var s2 := ""
		for i in range(RUN_FRAMES - 30, RUN_FRAMES):
			s2 += "%.2f " % zs[i]
		print("  DIAG  Z-сэмплы (последние 30): ", s2)
	return [sp, 0.0]

func _run() -> void:
	print("=== БАГ 2: оконный прогон — кадр мс + скорость бега ===")
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	await process_frame
	var arena = load("res://Scenes/MainArena.tscn").instantiate()
	root.add_child(arena)
	for i in 30:
		await physics_frame
	var player = arena.get_node_or_null("Player")
	_ck(player != null, "офлайн: Player найден")
	if player == null:
		quit(1)
		return
	# База на ЧИСТОЙ полосе: встроенный Player стоит на (0,1,0), а на
	# (0,1,-5) — Dummy StaticBody: бег по -Z упирался в препятствие, офлайн
	# база 2.67 м/с была «разгон + столкновение» (velocity в DIAG = 0),
	# не чистая скорость (диагноз 28.11.26). (12,0,0) — чистая полоса,
	# как у хоста (спавн (4,1,0), офлайн-репро probe_cast_origin).
	player.global_position += Vector3(12.0, 0.0, 0.0)
	for i in 30:
		await physics_frame
	# Прогрев рендера/шейдеров до замеров.
	for i in 60:
		await process_frame
	var off_cost := await _frame_cost(150)
	var off_diag := await _run_speed(player)
	var sp_off: float = off_diag[0]
	print("  INFO  офлайн: кадр avg=%.1f мс max=%.1f мс  скорость=%.2f м/с" %
			[off_cost[0], off_cost[1], sp_off])

	# === хост ===
	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	_ck(nm != null and spawner != null, "автолоады на месте")
	if nm == null or spawner == null:
		quit(1)
		return
	var err: int = nm.host_game(PORT, 4)  # 4 = COOP_PVE (MatchTypes)
	_ck(err == OK, "хост: host_game err=%d" % err)
	var w := 0.0
	while spawner.get_local_player() == null and w < 15.0:
		await process_frame
		w += 1.0 / 60.0
	var hp = spawner.get_local_player()
	_ck(hp != null, "хост: свой игрок заспавнен")
	if hp == null:
		quit(1)
		return
	for i in 60:
		await physics_frame
	# Прогрев сетевого тик-лупа до замеров.
	for i in 60:
		await process_frame
	var host_cost := await _frame_cost(150)
	var host_diag := await _run_speed(hp, true)
	var sp_host: float = host_diag[0]
	print("  INFO  хост: кадр avg=%.1f мс max=%.1f мс  скорость=%.2f м/с" %
			[host_cost[0], host_cost[1], sp_host])

	var ratio := sp_host / maxf(sp_off, 0.01)
	print("  INFO  скорость хост/офлайн = %.2fx; кадр хост/офлайн = %.2fx" %
			[ratio, host_cost[0] / maxf(off_cost[0], 0.01)])
	_ck(ratio > 0.85 and ratio < 1.15,
			"скорость хоста не проседает (%.2fx — «медленный перс» = FAIL)" % ratio)
	_ck(host_cost[0] < off_cost[0] * 1.5 + 4.0,
			"кадр хоста в разумных пределах (avg %.1f vs %.1f мс)" % [host_cost[0], off_cost[0]])

	print("WINDOW COST GATE: " + ("ALL PASS" if fails == 0 else "FAIL %d" % fails))
	nm.leave()
	await process_frame
	quit(0 if fails == 0 else 1)
