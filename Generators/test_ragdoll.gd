extends SceneTree
## Тест рэгдолл-смерти (PRP «18.11.26 Рэгдолл и ИИ-мобы Ада», PhysicalBones3D).
## Запуск: engine --headless -s res://Generators/test_ragdoll.gd
## Гейты:
##   1) структура куклы: 13 костей/13 PhysicalBone3D, 12 ConeTwist-джойнтов;
##   2) кости в физике: грудь получает скорость залёта;
##   3) смерть манекена спавнит куклу-труп, меш скрывается;
##   4) масштаб импульса ∝ урону (формула 15 + урон*0.4, Q30 рендер-проба);
##   5) кукла удаляется после lifetime (утоп);
##   6) dummy.tscn содержит Ragdoll-компонент;
##   7) реализм (t_0179): лимиты суставов по анатомии, hinge на локтях/коленях,
##      демпфинг > 0 (дефолты swing=45/twist=180/damp=0 = «тряпка»);
##   8) оседание: тело падает с импульсом, ложится на пол, суставы в лимитах,
##      нет NaN/провала/разлёта.

const RagdollComponent = preload("res://Graphics/RagdollComponent.gd")
const DOLL_SCENE = "res://Scenes/ragdoll_dummy.tscn"

var _fail := false

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	var scene := Node3D.new()
	scene.name = "TestScene"
	root.add_child(scene)
	current_scene = scene

	# ── Гейт 1: структура куклы ────────────────────────────────────────
	var doll_scene: PackedScene = load(DOLL_SCENE)
	_check(doll_scene != null, "гейт 1: ragdoll_dummy.tscn загружается")
	if doll_scene:
		var probe := doll_scene.instantiate()
		var skel := _find_skel(probe)
		_check(skel != null, "гейт 1: Skeleton3D в кукле")
		if skel:
			_check(skel.get_bone_count() == 13, "гейт 1: 13 костей, получено %d" % skel.get_bone_count())
		var sim := _find_sim(probe)
		_check(sim != null, "гейт 1: PhysicalBoneSimulator3D на месте")
		if sim:
			var pbs := sim.get_children().filter(func(c): return c is PhysicalBone3D)
			_check(pbs.size() == 13, "гейт 1: 13 PhysicalBone3D, получено %d" % pbs.size())
			var joints := pbs.filter(func(c): return (c as PhysicalBone3D).joint_type == 2)
			_check(joints.size() == 12, "гейт 1: 12 ConeTwist-джойнтов, получено %d" % joints.size())
		probe.free()

	# ── Гейт 4: масштаб импульса ∝ урону ──────────────────────────────
	var comp = RagdollComponent.new()
	_check(comp.impulse_magnitude(60) > comp.impulse_magnitude(10),
		"гейт 4: импульс(60) > импульс(10)")
	_check(is_equal_approx(comp.impulse_magnitude(10), 19.0),
		"гейт 4: формула 15 + урон*0.4, получено %.1f" % comp.impulse_magnitude(10))
	comp.free()

	# ── Гейт 6 + 3: dummy.tscn содержит компонент; смерть спавнит куклу ─
	var dummy_scene: PackedScene = load("res://Scenes/dummy.tscn")
	_check(dummy_scene != null, "гейт 6: dummy.tscn загружается")
	var dummy = dummy_scene.instantiate()
	scene.add_child(dummy)
	await process_frame
	var rag = dummy.get_node_or_null("Ragdoll")
	_check(rag != null, "гейт 6: в dummy.tscn есть Ragdoll-компонент")
	dummy.take_damage(200, Vector3(0, 0, -1))
	await process_frame
	_check(dummy.is_dead, "гейт 3: манекен мёртв")
	_check(not dummy.get_node("MeshInstance3D").visible, "гейт 3: меш манекена скрыт")
	var dolls := scene.find_children("*", "Node3D", true, false).filter(
		func(n): return String(n.name).begins_with("RagdollDummy"))
	_check(dolls.size() == 1, "гейт 3: кукла-труп спавнится в сцену (найдено %d)" % dolls.size())
	if dolls.size() == 1:
		var doll: Node3D = dolls[0]
		# ── Гейт 2: кости в физике — грудь получила залёт ──────────────
		var chest := doll.get_node_or_null("Skeleton3D/PhysicalBoneSimulator3D/PB_Chest") as PhysicalBone3D
		_check(chest != null, "гейт 2: PB_Chest найден")
		if chest:
			await create_timer(0.1).timeout
			_check(chest.linear_velocity.length() > 0.3,
				"гейт 2: кость движется в физике (v=%.2f м/с)" % chest.linear_velocity.length())
		doll.queue_free()
		await process_frame

	# ── Гейт 7+8: реализм и оседание на пол (t_0179) ────────────────────
	var floor := StaticBody3D.new()
	floor.name = "Floor"
	floor.collision_layer = 1
	floor.collision_mask = 0
	var fcs := CollisionShape3D.new()
	fcs.shape = WorldBoundaryShape3D.new()
	floor.add_child(fcs)
	scene.add_child(floor)
	var corpse2 = doll_scene.instantiate()
	corpse2.position = Vector3(0, 0.9, 0)
	corpse2.set("initial_impulse", Vector3(2.0, 0.5, -3.0))
	scene.add_child(corpse2)
	await process_frame
	await process_frame
	var sim2 := _find_sim(corpse2)
	_check(sim2 != null, "гейт 7: симулятор куклы на месте")
	if sim2:
		var by_name := {}
		for c in sim2.get_children():
			if c is PhysicalBone3D:
				by_name[c.bone_name] = c
		var calf: PhysicalBone3D = by_name.get("CalfL")
		_check(calf != null and calf.joint_type == PhysicalBone3D.JOINT_TYPE_HINGE,
			"гейт 7: колено — HINGE (получено %s)" % (calf.joint_type if calf else -1))
		if calf:
			var lo: float = calf.get("joint_constraints/angular_limit_lower")
			var hi: float = calf.get("joint_constraints/angular_limit_upper")
			_check(bool(calf.get("joint_constraints/angular_limit_enabled")) and lo >= -10.0 and hi <= 130.0,
				"гейт 7: колено одностороннее [%.0f..%.0f]" % [lo, hi])
		var chest2: PhysicalBone3D = by_name.get("Chest")
		var twist: float = chest2.get("joint_constraints/twist_span") if chest2 else 999.0
		_check(chest2 != null and twist <= 15.0,
			"гейт 7: позвоночник twist<=15 (получено %.0f)" % twist)
		var damp_ok := true
		for c in sim2.get_children():
			if c is PhysicalBone3D and (c as PhysicalBone3D).angular_damp < 0.05:
				damp_ok = false
		_check(damp_ok, "гейт 7: angular_damp > 0 у всех костей")
	# Ждём оседания и меряем позу.
	await create_timer(3.0).timeout
	var skel2 := _find_skel(corpse2)
	if skel2 and sim2:
		var max_dev := {}
		var min_y := 999.0
		var nan_found := false
		for c in sim2.get_children():
			if not (c is PhysicalBone3D):
				continue
			var pb := c as PhysicalBone3D
			var gp := pb.global_position
			if is_nan(gp.x) or is_nan(gp.y) or is_nan(gp.z):
				nan_found = true
			min_y = minf(min_y, gp.y)
			var bid := skel2.find_bone(pb.bone_name)
			var parent := skel2.get_bone_parent(bid)
			if parent >= 0:
				var rel_rest: Basis = skel2.get_bone_rest(parent).basis.inverse() * skel2.get_bone_rest(bid).basis
				var ppb := sim2.get_node_or_null("PB_" + String(skel2.get_bone_name(parent))) as PhysicalBone3D
				if ppb:
					var rel_now: Basis = ppb.global_transform.basis.inverse() * pb.global_transform.basis
					var dev := Quaternion(rel_rest.inverse() * rel_now).get_angle() * 180.0 / PI
					# get_angle() отдаёт 0..360: при w<0 угол >180 — это тот же
					# сгиб в другую сторону (замер CalfL 237° = реальные 123°).
					if dev > 180.0:
						dev = 360.0 - dev
					max_dev[pb.bone_name] = dev
		print("RAGDOLL: отклонения суставов после оседания: ", max_dev)
		_check(not nan_found, "гейт 8: нет NaN в позициях костей")
		_check(min_y > -0.1, "гейт 8: кости не провалились под пол (min_y=%.2f)" % min_y)
		var pelvis: PhysicalBone3D = sim2.get_node_or_null("PB_Pelvis")
		_check(pelvis != null and pelvis.global_position.y > 0.03 and pelvis.global_position.y < 0.7,
			"гейт 8: таз лежит на полу (y=%.2f)" % (pelvis.global_position.y if pelvis else -1.0))
		# Пороги Arm/Foot обоснованы замером (temp/probe_decomp.gd, солверный
		# метод из godot_cone_twist_joint_3d.cpp) + визуалом (temp/visual/):
		# - Arm: rest — T-поза, чтобы рука легла вдоль тела, нужен swing ≥90°;
		#   замер ArmR total=119° (solver twist=24.7° в лимите 35°, рука прижата
		#   телом к полу) — визуально естественная поза, порог 130°.
		# - Foot: стопа при лежании на спине естественно отвисает ~90-100°
		#   (подошвенное сгибание); замер 102-103° симметрично, визуально —
		#   естественный отвис, порог 115°. Лимит twist=15° в джойнте есть
		#   (stored_twist=15), но контакт с полом удерживает стопу на геометрии.
		var limits := {"Chest": 35.0, "Head": 65.0, "ArmL": 130.0, "ArmR": 130.0,
			"ForeArmL": 150.0, "ForeArmR": 150.0, "ThighL": 100.0, "ThighR": 100.0,
			"CalfL": 135.0, "CalfR": 135.0, "FootL": 115.0, "FootR": 115.0}
		for bn in limits:
			var dev: float = max_dev.get(bn, 999.0)
			_check(dev <= limits[bn], "гейт 8: %s отклонение %.0f° <= %.0f°" % [bn, dev, limits[bn]])

		# ── Гейт 9: ИТОГОВАЯ ПОЗА (t_0179) ────────────────────────────────
		# Гейты 7-8 меряют отклонения суставов от rest, но «клубок» из 13 тел
		# в одной точке проходил их (отклонения нулевые). Здесь меряется сама
		# поза: тело должно быть ВЫТЯНУТО и ЛЕЖАТЬ. На старом коде (все PB в
		# origin скелета) габариты ~0 → гейт падает.
		var pos := {}
		for c in sim2.get_children():
			if c is PhysicalBone3D:
				pos[(c as PhysicalBone3D).bone_name] = (c as PhysicalBone3D).global_position
		var lo := Vector3(999, 999, 999)
		var hi := Vector3(-999, -999, -999)
		for bn in pos:
			lo = lo.min(pos[bn])
			hi = hi.max(pos[bn])
		var size := hi - lo
		var diag := size.length()
		print("RAGDOLL: габариты тела %.2f x %.2f x %.2f (диагональ %.2f, высота %.2f)" % [size.x, size.y, size.z, diag, size.y])
		_check(diag >= 1.0, "гейт 9: тело не сжато в точку (диагональ %.2f >= 1.0 м)" % diag)
		_check(size.y <= 0.45, "гейт 9: тело лежит, а не стоит (высота %.2f <= 0.45 м)" % size.y)
		# Инвариант раскладки: тела PB жёсткие, расстояние между соседними
		# костями фиксировано анатомией (rest: таз→голова 0.60, бедро 0.40,
		# голень 0.39, плечо 0.25). Если все тела стоят в одной точке
		# (баг «клубка»), эти расстояния = 0 — гейт падает.
		var chains := {"таз→голова": ["Pelvis", "Head", 0.45],
			"бедро L": ["ThighL", "CalfL", 0.32], "бедро R": ["ThighR", "CalfR", 0.32],
			"голень L": ["CalfL", "FootL", 0.30], "голень R": ["CalfR", "FootR", 0.30],
			"плечо L": ["ArmL", "ForeArmL", 0.18], "плечо R": ["ArmR", "ForeArmR", 0.18]}
		for label in chains:
			var spec: Array = chains[label]
			var a: Vector3 = pos.get(spec[0], Vector3.ZERO)
			var b: Vector3 = pos.get(spec[1], Vector3.ZERO)
			var d := a.distance_to(b)
			_check(d >= float(spec[2]), "гейт 9: %s = %.2f м >= %.2f (кости на скелете, не в куче)" % [label, d, spec[2]])
		var pelvis_y: float = pos.get("Pelvis", Vector3(0, -9, 0)).y
		var chest_y: float = pos.get("Chest", Vector3(0, -9, 0)).y
		_check(pelvis_y > 0.03 and pelvis_y < 0.7, "гейт 9: таз на полу (y=%.2f)" % pelvis_y)
		_check(chest_y > 0.03 and chest_y < 0.7, "гейт 9: грудь на полу (y=%.2f)" % chest_y)
		# Колено по позициям костей: угол при Calf между Thigh и Foot.
		for side in ["L", "R"]:
			var th: Vector3 = pos.get("Thigh" + side, Vector3.ZERO)
			var ca: Vector3 = pos.get("Calf" + side, Vector3.ZERO)
			var fo: Vector3 = pos.get("Foot" + side, Vector3.ZERO)
			# В rest-позе векторы Calf→Thigh и Calf→Foot противоположны (180°),
			# поэтому сгиб = 180 - угол. Сверка с отклонением: 180-57=123° =
			# отклонение CalfL 122.6° — сходится.
			var knee := 180.0 - rad_to_deg((th - ca).angle_to(fo - ca))
			_check(knee <= 135.0, "гейт 9: колено %s согнуто %.0f° <= 135° (без гиперразгиба)" % [side, knee])
			print("RAGDOLL: колено %s = %.0f°" % [side, knee])
	corpse2.queue_free()
	await process_frame

	# ── Гейт 5: cleanup — отдельная кукла с коротким lifetime ─────────
	var corpse = doll_scene.instantiate()
	corpse.set("lifetime", 0.4)
	corpse.set("sink_time", 0.2)
	scene.add_child(corpse)
	await create_timer(0.8).timeout
	_check(not is_instance_valid(corpse), "гейт 5: кукла удалена после lifetime")

	if _fail:
		print("RAGDOLL: FAIL")
		quit(1)
	else:
		print("RAGDOLL: ALL PASS")
		quit(0)

func _check(cond: bool, what: String) -> void:
	if not cond:
		_fail = true
		print("RAGDOLL: FAIL — ", what)

func _find_skel(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node
	for c in node.get_children():
		var f := _find_skel(c)
		if f:
			return f
	return null

func _find_sim(node: Node) -> PhysicalBoneSimulator3D:
	if node is PhysicalBoneSimulator3D:
		return node
	for c in node.get_children():
		var f := _find_sim(c)
		if f:
			return f
	return null

func _make_dummy() -> StaticBody3D:
	var root := StaticBody3D.new()
	var mesh := MeshInstance3D.new()
	mesh.name = "MeshInstance3D"
	var cap := CapsuleMesh.new()
	cap.radius = 0.5
	cap.height = 2.0
	mesh.mesh = cap
	root.add_child(mesh)
	var col := CollisionShape3D.new()
	col.name = "CollisionShape3D"
	var shape := CapsuleShape3D.new()
	shape.radius = 0.5
	shape.height = 2.0
	col.shape = shape
	root.add_child(col)
	root.set_script(load("res://Logic/HealthComponent.gd"))
	var rag := Node.new()
	rag.name = "Ragdoll"
	rag.set_script(RagdollComponent)
	root.add_child(rag)
	return root
