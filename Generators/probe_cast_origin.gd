extends SceneTree
## Репро багов юзера (28.11.26, план «28.11.26 Баги хоста — спавн-касты, лаги,
## телепорт.md»): (1) скиллы летят с точки спавна при ходьбе; (2) хост → лаги;
## (3) телепорт резко откатывает назад. Один процесс:
##   фаза A (оффлайн): спавн → отход 12 м → fireball → origin снаряда;
##   фаза B (хост COOP_PVE): отход → persistence позиции (снапбэк?) →
##     server_cast → origin; warp_to → снапбэк?; avg кадр мс до/после.
##   godot --headless -s res://Generators/probe_cast_origin.gd
## EXIT 0 = все проверки PASS.

const PORT := 17862
const CAST_WAIT := 5.0
const SETTLE_FRAMES := 30
var fails := 0

func _ck(cond: bool, label: String) -> void:
	if cond:
		print("  PASS  %s" % label)
	else:
		fails += 1
		print("  FAIL  %s" % label)

func _init() -> void:
	call_deferred("_run")

func _caster_comp(player: Node) -> Node:
	for c in player.get_children():
		var s = c.get_script()
		if s != null and String(s.resource_path).ends_with("SpellCasterComponent.gd"):
			return c
	return null

## Первый новый узел с set_direction в current_scene (снаряд из пула).
var arena: Node = null
var owner_node: Node = null

func _find_projectile(known: Dictionary) -> Node:
	# Оффлайн-каст падает под arena, хост-каст — под root (в -s-прогоне
	# current_scene == null и спавнер кладёт игроков в корень) — сканируем оба.
	for container in _scan_containers():
		for c in container.get_children():
			if known.has(c.get_instance_id()):
				continue
			if c.has_method("set_direction") and c.get_meta("cast_caster", null) == owner_node:
				return c
	return null

func _scan_containers() -> Array:
	var out: Array = []
	if arena != null and is_instance_valid(arena):
		out.append(arena)
	out.append(root)
	return out

func _snapshot(known: Dictionary) -> void:
	known.clear()
	for container in _scan_containers():
		for c in container.get_children():
			known[c.get_instance_id()] = true

func _avg_frame_ms(frames: int) -> float:
	var t0 := Time.get_ticks_msec()
	for i in frames:
		await process_frame
	var dt := float(Time.get_ticks_msec() - t0) / float(frames)
	return dt

func _run() -> void:
	print("=== РЕПРО: origin кастов оффлайн/хост + телепорт + кадр мс ===")
	await process_frame
	var ms_offline := await _avg_frame_ms(120)

	# === ФАЗА A: оффлайн ===
	arena = load("res://Scenes/MainArena.tscn").instantiate()
	root.add_child(arena)
	for i in 15:
		await physics_frame
	var player = arena.get_node_or_null("Player")
	_ck(player != null, "офлайн: встроенный Player найден")
	if player == null:
		quit(1)
		return
	var spawn_pos: Vector3 = player.global_position
	player.global_position += Vector3(12.0, 0.0, 0.0)
	for i in SETTLE_FRAMES:
		await physics_frame
	var walked: Vector3 = player.global_position
	_ck(walked.distance_to(spawn_pos) > 8.0,
			"офлайн: отход засчитан (%.1f м от спавна)" % walked.distance_to(spawn_pos))

	var sc = _caster_comp(player)
	_ck(sc != null, "офлайн: SpellCasterComponent найден")
	if sc == null:
		quit(1)
		return
	var known := {}
	owner_node = player
	_snapshot(known)
	sc.connect("cast_rejected", func(t: String) -> void: print("  INFO  офлайн cast_rejected: ", t))
	sc.cast_skill("fireball")
	var proj = null
	var w := 0.0
	while proj == null and w < CAST_WAIT:
		await process_frame
		w += 1.0 / 60.0
		proj = _find_projectile(known)
	_ck(proj != null, "офлайн: fireball заспавнен")
	# ДИАГНОСТИКА origin: скелеты игрока + прямой вызов Effect.hand_pos
	var EffectS = load("res://Logic/Skills/Effect.gd")
	print("  DIAG player.global_position=", player.global_position,
			"  hand_pos=", EffectS.hand_pos(player, "Right"))
	var picked = EffectS.find_skeleton(player)
	if picked:
		var pchain := ""
		var pa: Node = picked
		while pa:
			pchain += "<" + pa.get_class() + ":" + String(pa.name)
			pa = pa.get_parent()
		print("  DIAG picked in_tree=", picked.is_inside_tree(), " chain=", pchain)
	var stack = [player]
	while not stack.is_empty():
		var n = stack.pop_back()
		if n is Skeleton3D:
			var par: Node = n.get_parent()
			var kids := ""
			if par:
				for k in par.get_children():
					kids += k.get_class() + ":" + String(k.name) + "(id=" \
							+ str(k.get_instance_id()) + ") "
			print("  DIAG skel id=", n.get_instance_id(),
					" in_tree=", n.is_inside_tree(),
					" parent=", (par.get_class() + ":" + String(par.name)) if par else "null",
					" kids=[", kids, "]")
		for ch in n.get_children():
			stack.append(ch)
	if proj != null:
		var o: Vector3 = proj.global_position
		_ck(o.distance_to(walked) < 4.0,
				"офлайн: origin у игрока (Δ=%.1f м; до спавна %.1f м)" %
				[o.distance_to(walked), o.distance_to(spawn_pos)])
		proj.queue_free()

	# (2) офлайн-телепорт: свип обязан довезти и удержать (регресс оффлайна
	# после перехода позиции свипа на _drive_position; снапбэка в оффлайне
	# нет — проверяем доставку и удержание конечной точки).
	var tp_pre: Vector3 = player.global_position
	sc.cast_skill("teleport")
	var tp_arrive := Vector3.ZERO
	w = 0.0
	while w < 2.5:
		await physics_frame
		w += 1.0 / 60.0
		if player.global_position.distance_to(tp_pre) > 5.0:
			for i in 45:
				await physics_frame  # конец свипа (0.45+0.15=0.6 с) + запас
			tp_arrive = player.global_position
			break
	_ck(tp_arrive != Vector3.ZERO, "офлайн: телепорт довозит (>5 м)")
	if tp_arrive != Vector3.ZERO:
		for i in SETTLE_FRAMES:
			await physics_frame
		var tp_hold: Vector3 = player.global_position
		_ck(tp_hold.distance_to(tp_arrive) < 1.0,
				"офлайн: позиция свипа держится (Δ=%.2f м)" % tp_hold.distance_to(tp_arrive))

	# === ФАЗА B: хост ===
	var nm = root.get_node_or_null("NetworkManager")
	var nc = root.get_node_or_null("NetCombat")
	var spawner = root.get_node_or_null("PlayerSpawner")
	if nm == null or nc == null or spawner == null:
		print("FAIL: нет автолоадов")
		quit(1)
		return
	var ms_arena_offline := await _avg_frame_ms(120)
	var err: int = nm.host_game(PORT, 4)  # 4 = COOP_PVE (MatchTypes)
	_ck(err == OK, "хост: host_game err=%d" % err)
	w = 0.0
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
	var hspawn: Vector3 = hp.global_position

	# (0) живость сетевой симуляции: warp_to — networked-путь (_warp_pending
	# применяется на свежем тике). Прямой set позиции вне тика перебивается
	# rollback-ом (доказано — механизм бага 3), proxy-ввод перебивается
	# _capture_input (артефакт пробника) — артефактные проверки убраны.
	var warp_target: Vector3 = hspawn + Vector3(12.0, 0.0, 0.0)
	hp.warp_to(warp_target)
	for i in SETTLE_FRAMES:
		await physics_frame
	var hwalked: Vector3 = hp.global_position
	_ck(hwalked.distance_to(hspawn) > 8.0,
			"хост: warp_to двигает тело (%.1f м)" % hwalked.distance_to(hspawn))

	# (1) origin каста хоста. unlocked ставим как реальный флоу: профиль в
	# пробнике не грузится, fresh player.tscn даёт unlocked_skills все false
	# → честный reject «not_unlocked» (гейт В3 жив — это тоже проверка).
	var unlocked: Dictionary = hp.get("unlocked_skills")
	if unlocked != null:
		unlocked["fireball"] = true
	var hc = _caster_comp(hp)
	_ck(hc != null, "хост: SpellCasterComponent найден")
	var known2 := {}
	owner_node = hp
	_snapshot(known2)
	if hc != null:
		var aim: Vector3 = hp.global_position + Vector3(0, 1.2, 0) \
				- hp.global_transform.basis.z * 2.0
		var ok: bool = nc.server_cast(hp, "fireball", aim, -hp.global_transform.basis.z)
		print("  INFO  server_cast=", ok,
				" unlocked.fireball=", bool(hp.get("unlocked_skills").get("fireball", false)))
	var proj2 = null
	w = 0.0
	while proj2 == null and w < CAST_WAIT:
		await process_frame
		w += 1.0 / 60.0
		proj2 = _find_projectile(known2)
	_ck(proj2 != null, "хост: fireball заспавнен (server_cast)")
	if proj2 != null:
		var o2: Vector3 = proj2.global_position
		_ck(o2.distance_to(hwalked) < 4.0,
				"хост: origin у игрока (Δ=%.1f м; до спавна %.1f м)" %
				[o2.distance_to(hwalked), o2.distance_to(hspawn)])
		proj2.queue_free()

	# (2) warp_to на свежем тике → снапбэк?
	var warp_target2: Vector3 = hwalked + Vector3(20.0, 0.0, 20.0)
	if hp.has_method("warp_to"):
		hp.warp_to(warp_target2)
		for i in 60:
			await physics_frame
		var after: Vector3 = hp.global_position
		_ck(after.distance_to(warp_target2) < 3.0,
				"хост: warp_to держится (Δ=%.1f м, снапбэк = FAIL)" %
				after.distance_to(warp_target2))

	# (3) телепорт хоста (баг юзера: «телепорт резко откатывает назад»):
	# свип пишет позицию через warp-буфер на свежем тике — обязан довезти
	# и УДЕРЖАТЬ; снапбэк = FAIL.
	var unlocked3: Dictionary = hp.get("unlocked_skills")
	if unlocked3 != null:
		unlocked3["teleport"] = true
	var tp_pre2: Vector3 = hp.global_position
	var tp_dir: Vector3 = -hp.global_transform.basis.z
	var tp_aim: Vector3 = tp_pre2 + Vector3(0, 1.2, 0) + tp_dir * 10.0
	var ok_tp: bool = nc.server_cast(hp, "teleport", tp_aim, tp_dir)
	print("  INFO  server_cast(teleport)=", ok_tp,
			" unlocked.teleport=", bool(hp.get("unlocked_skills").get("teleport", false)))
	var tp_arrive2 := Vector3.ZERO
	w = 0.0
	while w < 3.0:
		await physics_frame
		w += 1.0 / 60.0
		if hp.global_position.distance_to(tp_pre2) > 5.0:
			for i in 45:
				await physics_frame
			tp_arrive2 = hp.global_position
			break
	_ck(tp_arrive2 != Vector3.ZERO, "хост: телепорт довозит (>5 м)")
	if tp_arrive2 != Vector3.ZERO:
		for i in 60:
			await physics_frame
		var tp_hold2: Vector3 = hp.global_position
		_ck(tp_hold2.distance_to(tp_arrive2) < 1.5,
				"хост: позиция после телепорта держится (Δ=%.2f м, снапбэк = FAIL)" %
				tp_hold2.distance_to(tp_arrive2))

	# (4) стоимость кадра: арена оффлайн vs хост
	var ms_host := await _avg_frame_ms(120)
	print("  INFO  кадр мс: арена-оффлайн=%.1f  хост=%.1f  (рост %.1fx)" %
			[ms_arena_offline, ms_host, (ms_host / max(ms_arena_offline, 0.01))])
	_ck(ms_host < ms_arena_offline * 2.0 + 8.0,
			"хост: стоимость кадра в разумных пределах")

	print("РЕПРО ГЕЙТ: " + ("ALL PASS" if fails == 0 else "FAIL %d" % fails))
	nm.leave()
	await process_frame
	quit(0 if fails == 0 else 1)
