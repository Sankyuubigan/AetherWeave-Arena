extends SceneTree
## t_0179 (перезапуск): скелетный путь рэгдолла на РЕАЛЬНОМ скине.
## Прошлый фикс тестировал только игрушечную куклу ragdoll_dummy.tscn —
## на реальном скине владелец видел «потрошение на атомы»: _build_physical_bones
## строил физ-тела на ВСЕ кости (пальцы/twist/микро), солвер взрывался в 1-й кадр.
##
## Сценарий: инстанс player_skin_knight_male.tscn (65 костей, UE-имена) под телом,
## анимация Run играет, RagdollComponent.activate(60, направление) — смерть.
## Покадровый гейт 0..2.5 с (каждый physics frame):
##   - нет NaN в позициях костей;
##   - расстояние соседних соединённых костей <= 1.35 * rest_len в ЛЮБОЙ кадр;
##   - bbox всего трупа <= 2.5 м в любой кадр;
##   - после 2.0 с max скорость кости < 0.5 м/с;
##   - settled: таз у земли, тело не клубок (diag >= 1.0), ничего под полом.
## Плюс замер масштаба Skeleton3D скинов knight_male и Ch24_nonPBR (дефолт player.tscn).

const SKIN_PATH := "res://Scenes/Skins/player_skin_knight_male.tscn"
const SKIN2_PATH := "res://Scenes/Skins/player_skin_Ch24_nonPBR.tscn"
const ANIM_LIB_PATH := "res://Graphics/Animations/shared_animations.res"
const RAGDOLL_SCRIPT := "res://Graphics/RagdollComponent.gd"
const FRAMES := 150 ## 2.5 с при 60 fps
const SETTLE_FRAME := 120 ## 2.0 с

var _fails := 0

func _check(ok: bool, label: String) -> void:
	print(("PASS: " if ok else "FAIL: ") + label)
	if not ok:
		_fails += 1

func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node
	for c in node.get_children():
		var f := _find_skeleton(c)
		if f != null:
			return f
	return null

## Глобальные rest-позы: get_bone_rest локальна к родителю (как в _build_physical_bones).
func _global_rest(skel: Skeleton3D) -> Array[Transform3D]:
	var out: Array[Transform3D] = []
	out.resize(skel.get_bone_count())
	for i in skel.get_bone_count():
		var parent := skel.get_bone_parent(i)
		if parent < 0:
			out[i] = skel.get_bone_rest(i)
		else:
			out[i] = out[parent] * skel.get_bone_rest(i)
	return out

func _probe_scale(path: String) -> void:
	var packed := load(path) as PackedScene
	if packed == null:
		print("SCALE-PROBE %s: сцена не загрузилась" % path)
		return
	var inst := packed.instantiate()
	root.add_child(inst)
	await physics_frame
	var skel := _find_skeleton(inst)
	if skel != null:
		var s := skel.global_transform.basis.get_scale()
		print("SCALE-PROBE %s: scale=%s bones=%d first_bones=%s" % [
			path, str(s), skel.get_bone_count(),
			str([skel.get_bone_name(0), skel.get_bone_name(1), skel.get_bone_name(2)])])
	else:
		print("SCALE-PROBE %s: Skeleton3D не найден" % path)
	root.remove_child(inst)
	inst.free()

## Мировая позиция origin кости по её физ-телу: pb.global_position — центр
## капсулы, а origin кости в локальном пространстве PB равен
## body_offset^-1 * 0 (движок принудительно ставит туда же joint_offset.origin
## в _fix_joint_offset). Сустав держит именно эту точку.
func _bone_origin_world(pb: PhysicalBone3D) -> Vector3:
	return pb.global_transform * pb.body_offset.affine_inverse().origin

func _initialize() -> void:
	await _probe_scale(SKIN2_PATH)

	var world := Node3D.new()
	world.name = "World"
	root.add_child(world)

	# Пол: мировая плоскость y=0, слой 1 (кости: layer 0 / mask 1).
	var floor_body := StaticBody3D.new()
	floor_body.collision_layer = 1
	floor_body.collision_mask = 0
	var floor_shape := CollisionShape3D.new()
	floor_shape.shape = WorldBoundaryShape3D.new()
	floor_body.add_child(floor_shape)
	world.add_child(floor_body)

	# Тело сущности + реальный скин + анимация бега (как в игре до смерти).
	var body := Node3D.new()
	body.name = "Victim"
	body.position = Vector3(0.0, 0.25, 0.0)
	world.add_child(body)
	var skin := (load(SKIN_PATH) as PackedScene).instantiate()
	body.add_child(skin)
	var skel := _find_skeleton(body)
	_check(skel != null, "гейт 0: Skeleton3D реального скина найден")
	if skel == null:
		quit(1)
		return
	var skel_scale := skel.global_transform.basis.get_scale()
	print("SCALE knight_male: %s bones=%d" % [str(skel_scale), skel.get_bone_count()])

	var ap := AnimationPlayer.new()
	ap.name = "AnimationPlayer"
	body.add_child(ap)
	var lib := load(ANIM_LIB_PATH) as AnimationLibrary
	if lib != null:
		ap.add_animation_library("", lib)
		var anim_name: String = "Run" if lib.has_animation("Run") else String(lib.get_animation_list()[0])
		ap.play(anim_name)
		print("ANIM: играет '%s' (всего анимаций в либе: %d)" % [anim_name, lib.get_animation_list().size()])
	else:
		print("ANIM: shared_animations.res не загрузилась — смерть из rest-позы")

	# RagdollComponent — как вешает PlayerBuilder._ensure_ragdoll.
	var rag := Node.new()
	rag.set_script(load(RAGDOLL_SCRIPT))
	rag.name = "Ragdoll"
	body.add_child(rag)

	# Персонаж в движении: ждём 20 physics frames анимации.
	for i in 20:
		await physics_frame

	var ok := bool(rag.call("activate", 60, Vector3(0.3, 0.35, -1.0)))
	_check(ok, "гейт 0: activate() пошёл скелетным путём (не кукла)")

	# Собираем физ-кости симулятора.
	var sim: PhysicalBoneSimulator3D = null
	for n in body.find_children("*", "PhysicalBoneSimulator3D", true, false):
		var s := n as PhysicalBoneSimulator3D
		var has := false
		for c in s.get_children():
			if c is PhysicalBone3D:
				has = true
		if has:
			sim = s
			break
	_check(sim != null, "гейт 0: симулятор с костями построен")
	if sim == null:
		quit(1)
		return

	var pbs: Array[PhysicalBone3D] = []
	var pb_by_bone := {}
	for c in sim.get_children():
		if c is PhysicalBone3D:
			var pb := c as PhysicalBone3D
			pbs.append(pb)
			pb_by_bone[pb.bone_name] = pb
	print("PB-COUNT: %d костей получили физ-тела: %s" % [pbs.size(), str(pb_by_bone.keys())])

	# Пары соседних соединённых костей и их rest-длины.
	var grest := _global_rest(skel)
	var pairs: Array = [] ## [pb_child, pb_parent, rest_len, "parent->child"]
	for pb in pbs:
		var b := skel.find_bone(pb.bone_name)
		if b < 0:
			continue
		var p := skel.get_bone_parent(b)
		if p < 0 or not pb_by_bone.has(skel.get_bone_name(p)):
			continue
		var rest_len := (grest[b].origin - grest[p].origin).length()
		if rest_len > 0.001:
			pairs.append([pb, pb_by_bone[skel.get_bone_name(p)], rest_len,
				"%s->%s" % [skel.get_bone_name(p), skel.get_bone_name(b)]])
	print("PAIRS: соединённых пар %d" % pairs.size())

	var worst_ratio := 0.0
	var worst_pair := ""
	var worst_frame := -1
	var worst_center_ratio := 0.0
	var worst_center_pair := ""
	var worst_bbox := 0.0
	var nan_seen := false
	var max_speed_late := 0.0
	var final_diag := 0.0
	var final_min_y := 999.0

	for frame in FRAMES:
		await physics_frame
		var lo := Vector3(INF, INF, INF)
		var hi := Vector3(-INF, -INF, -INF)
		for pb in pbs:
			var pos := pb.global_position
			if not pos.is_finite():
				nan_seen = true
				continue
			lo = lo.min(pos)
			hi = hi.max(pos)
			if frame >= SETTLE_FRAME:
				max_speed_late = maxf(max_speed_late, pb.linear_velocity.length())
		if lo.x > hi.x:
			continue
		var diag := (hi - lo).length()
		if diag > worst_bbox:
			worst_bbox = diag
		for pr in pairs:
			var child_pb := pr[0] as PhysicalBone3D
			var parent_pb := pr[1] as PhysicalBone3D
			# Гейт 2 мерит origin костей (точки, которые держит сустав), а НЕ центры
			# капсул: pb.global_position смещён от origin кости на половину высоты
			# капсулы. Для коротких костей (таз->бедро, rest ~0.1 м) центры разнесены
			# на ~0.3 м даже в покое — прежний ratio 3.15 был артефактом метрики,
			# а не растяжением сустава (диагностика t_0179 по pb_master.cpp).
			var d := _bone_origin_world(child_pb).distance_to(_bone_origin_world(parent_pb))
			var ratio := d / float(pr[2])
			if ratio > worst_ratio:
				worst_ratio = ratio
				worst_pair = str(pr[3])
				worst_frame = frame
			var dc := child_pb.global_position.distance_to(parent_pb.global_position)
			var ratio_c := dc / float(pr[2])
			if ratio_c > worst_center_ratio:
				worst_center_ratio = ratio_c
				worst_center_pair = str(pr[3])
		if frame == FRAMES - 1:
			final_diag = diag
			final_min_y = lo.y

	# Диагностика пар на финальном кадре: rest, origin-дистанция и её ratio,
	# центр-дистанция (для прозрачности), тип сустава ребёнка.
	for pr in pairs:
		var child_pb := pr[0] as PhysicalBone3D
		var parent_pb := pr[1] as PhysicalBone3D
		var od := _bone_origin_world(child_pb).distance_to(_bone_origin_world(parent_pb))
		var cd := child_pb.global_position.distance_to(parent_pb.global_position)
		print("PAIR %s: rest=%.3f origin=%.3f ratio=%.2f center=%.3f joint=%d" % [
			str(pr[3]), float(pr[2]), od, od / float(pr[2]), cd, child_pb.joint_type])
	print("CENTER-RATIO (диагностика, не гейт): worst=%.2f @%s" % [worst_center_ratio, worst_center_pair])

	_check(not nan_seen, "гейт 1: нет NaN в позициях костей за 2.5 с")
	_check(worst_ratio <= 1.35,
		"гейт 2: max расстояние origin соседних костей <= 1.35*rest (худшее %.2f на кадре %d, пара %s)"
		% [worst_ratio, worst_frame, worst_pair])
	_check(worst_bbox <= 2.5,
		"гейт 3: bbox трупа <= 2.5 м в любой кадр (худшее %.2f м)" % worst_bbox)
	_check(max_speed_late < 0.5,
		"гейт 4: после 2.0 с max скорость кости < 0.5 м/с (%.3f)" % max_speed_late)

	# Settled-поза: таз у земли, тело вытянуто (не клубок), ничего под полом.
	var pelvis_pb := pb_by_bone.get("pelvis", pb_by_bone.get("mixamorig_Hips")) as PhysicalBone3D
	var pelvis_y: float = pelvis_pb.global_position.y if pelvis_pb != null else 999.0
	_check(pelvis_y < 0.5 and final_diag >= 1.0 and final_min_y > -0.15,
		"гейт 5 (settled): таз y=%.2f (<0.5), diag=%.2f (>=1.0, не клубок), min_y=%.2f (> -0.15)"
		% [pelvis_y, final_diag, final_min_y])

	print("ИТОГ test_ragdoll_skin: %s (fails=%d, pb=%d, worst_ratio=%.2f @%s f%d, worst_bbox=%.2f, late_speed=%.3f)"
		% ["PASS" if _fails == 0 else "FAIL", _fails, pbs.size(), worst_ratio, worst_pair, worst_frame, worst_bbox, max_speed_late])
	quit(0 if _fails == 0 else 1)
