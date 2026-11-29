extends SceneTree
## Гейты багов 4-5 юзера (28.11.26, план «28.11.26 Баги 4-5 — HP-цифры и
## сетевой прицел.md»). ОКОННЫЙ прогон (без --headless): CombatFeedback и
## DamageNumbers на headless молчат (_ready-гард / spawn_at-гард).
##   godot -s res://Generators/probe_aim_hp_win.gd
##
## Фаза A (баг 5, оффлайн-регресс): камера наклонена -45°, каст fireball
##   через use_skill (оффлайн-ветка) → снаряд летит по ЛУЧУ КАМЕРЫ.
## Фаза B (баг 4): цифры урона над жертвой: _number_pos = якорь+1.6 (ровно),
##   сигнал damaged → Label3D появляется, высота над жертвой < 2.2 (до фикса
##   было 2.0-3.3 м — «на прицеле, намного выше»).
## Фаза C (баг 5, хост): хост COOP_PVE → use_skill (серверная ветка, которая
##   раньше слала оценку ОТ ТЕЛА) → снаряд летит по лучу КАМЕРЫ, vel.y < 0.
## Поиск снаряда — по мете cast_caster (ставится КАЖДЫЙ каст, SpawnProjectile-
## Effect): дифф по снапшоту узлов слеп к ПУЛУ — release не фриит узел, acquire
## переиспользует instance_id, и он уже есть в снапшоте (урок гейта 28.11.26).
## EXIT 0 = все проверки PASS.

const PORT := 17871
const CAST_WAIT := 6.0
const PITCH := -0.785  # -45°: направленный вниз луч — отличим от тела (горизонт)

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

func _rig(player: Node) -> Node:
	for c in player.get_children():
		var s = c.get_script()
		if s != null and String(s.resource_path).ends_with("PlayerCameraRig.gd"):
			return c
	return null

func _pitch_down(player: Node) -> Node:
	# cam_pitch — СКАЛЯР-ССОТ рига: step()/_process каждый кадр применяют его
	# к SpringArm, прямой поворот узла перетёрся бы.
	var rig = _rig(player)
	if rig != null:
		rig.set("cam_pitch", PITCH)
		await process_frame  # _process применит pitch к SpringArm/Camera
	return rig

func _cam_fwd(player: Node) -> Vector3:
	var cam = player.get_node_or_null("SpringArm3D/Camera3D")
	return -cam.global_transform.basis.z if cam != null else Vector3.ZERO

## Снаряд по мете владельца (ставится каждый каст; переживает пул).
func _find_projectile(owner_node: Node, scene: Node) -> Node:
	for container in [scene, root]:
		if container == null or not is_instance_valid(container):
			continue
		for c in container.get_children():
			if c.has_method("set_direction") and c.get_meta("cast_caster", null) == owner_node:
				return c
	return null

## Любой снаряд с set_direction (диагностика, когда свой не нашёлся).
func _find_any_projectile(scene: Node) -> Node:
	for container in [scene, root]:
		if container == null or not is_instance_valid(container):
			continue
		for c in container.get_children():
			if c.has_method("set_direction"):
				return c
	return null

func _cast_and_check_traj(player: Node, scene: Node, tag: String) -> void:
	player.set("unlocked_skills", {"fireball": true})
	var sc = _caster_comp(player)
	if sc != null and sc.has_signal("cast_rejected"):
		sc.connect("cast_rejected", func(t: String) -> void:
			print("  DIAG  %s cast_rejected: %s" % [tag, t]))
	var ok: bool = player.call("use_skill", "fireball")
	_ck(ok, "%s: use_skill(fireball) прошёл" % tag)
	var proj = null
	var any_proj = null
	var t0 := Time.get_ticks_msec()
	# Ожидание в РЕАЛЬНЫХ мс: в окне сотни fps, счётчик кадров был бы ~1 с.
	while proj == null and Time.get_ticks_msec() - t0 < CAST_WAIT * 1000.0:
		await process_frame
		proj = _find_projectile(player, scene)
		if proj == null and any_proj == null:
			any_proj = _find_any_projectile(scene)
	_ck(proj != null, "%s: снаряд заспавнен" % tag)
	if proj == null:
		if any_proj != null:
			print("  DIAG  %s: снаряд есть, но мета cast_caster=%s ≠ %s" %
					[tag, str(any_proj.get_meta("cast_caster", null)), str(player)])
		else:
			print("  DIAG  %s: ни одного узла с set_direction под сценой/корнем" % tag)
		return
	for i in 2:
		await physics_frame
	var vel: Vector3 = proj.get("velocity")
	var fwd: Vector3 = _cam_fwd(player)
	var dn: float = 0.0
	if vel.length() > 0.001 and fwd.length() > 0.001:
		dn = vel.normalized().dot(fwd.normalized())
	print("  DIAG  %s: vel=%s | камера fwd=%s | dot=%.3f" % [tag, vel, fwd, dn])
	_ck(dn > 0.9, "%s: направление = луч КАМЕРЫ (dot %.2f > 0.9)" % [tag, dn])
	_ck(vel.y < -0.3, "%s: летит ВНИЗ как камера (vel.y %.1f)" % [tag, vel.y])

func _run() -> void:
	print("=== ГЕЙТ: сетевой прицел (луч камеры) + цифры над жертвой ===")
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	await process_frame
	var arena = load("res://Scenes/MainArena.tscn").instantiate()
	root.add_child(arena)
	current_scene = arena  # в -s current_scene == null → DamageNumbers.spawn_at молчит
	for i in 30:
		await physics_frame

	# ── Фаза A: оффлайн прицел (регресс: оффлайн-ветка была чистой) ────────
	var player = arena.get_node_or_null("Player")
	_ck(player != null, "офлайн: встроенный Player найден")
	if player == null:
		quit(1)
		return
	var rig = await _pitch_down(player)
	_ck(rig != null, "офлайн: PlayerCameraRig найден (pitch -45° задан)")
	await _cast_and_check_traj(player, arena, "офлайн")

	# ── Фаза B: цифры урона над жертвой (баг 4) ─────────────────────────────
	var dummy = null
	for n in get_nodes_in_group("aim_targets"):
		var s = n.get_script()
		if s != null and String(s.resource_path).ends_with("Logic/HealthComponent.gd"):
			dummy = n
			break
	_ck(dummy != null, "жертва (legacy HealthComponent) найдена в арене")
	if dummy == null:
		quit(1)
		return
	var feedback = dummy.get_node_or_null("CombatFeedback")
	_ck(feedback != null, "CombatFeedback у жертвы на месте")
	if feedback == null:
		quit(1)
		return
	# 1) МЕХАНИЗМ: точка цифр = якорь + 1.6 (ровно, без джиттера DamageNumbers).
	var want: Vector3 = dummy.global_position + Vector3(0, 1.6, 0)
	var got: Vector3 = feedback.call("_number_pos")
	print("  DIAG  _number_pos=%s | якорь=%s | want=%s" % [got, dummy.global_position, want])
	_ck(got.distance_to(want) < 0.01, "точка цифр = якорь + 1.6 м (было 2.2+hit_pos)")
	# 2) ПОВЕДЕНИЕ: сигнал damaged → Label3D появляется над жертвой (окно!).
	var core = feedback.get("health")
	var lateral: Vector3 = dummy.global_position + Vector3(3.0, 0.5, 0)
	if core != null and core.has_signal("damaged"):
		core.emit_signal("damaged", 5, null, lateral)
	for i in 3:
		await process_frame
	var label = null
	for c in arena.get_children():
		if c is Label3D:
			label = c
			break
	_ck(label != null, "цифра урона появилась (Label3D в сцене)")
	if label != null:
		var lp: Vector3 = label.global_position
		var y_off: float = lp.y - dummy.global_position.y
		var xz: float = Vector2(lp.x - dummy.global_position.x,
				lp.z - dummy.global_position.z).length()
		print("  DIAG  label=%s | y-off=%.2f | XZ-отклонение=%.2f (hit_pos был бы XZ=3.0)"
				% [lp, y_off, xz])
		_ck(y_off < 2.2, "цифра не выше головы жертвы (y-off %.2f < 2.2; до фикса 2.15-2.45)" % y_off)
		_ck(xz < 1.0, "цифра НАД жертвой, не в точке бокового хита (XZ %.2f < 1.0)" % xz)

	# ── Фаза C: хост — снаряд по лучу камеры (ГЛАВНЫЙ гейт бага 5) ─────────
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
	for i in 30:
		await physics_frame
	var host_rig = await _pitch_down(hp)
	_ck(host_rig != null, "хост: риг камеры найден (pitch -45° задан)")
	await _cast_and_check_traj(hp, arena, "хост")

	print("AIM+HP GATE: " + ("ALL PASS" if fails == 0 else "FAIL %d" % fails))
	nm.leave()
	await process_frame
	quit(0 if fails == 0 else 1)
