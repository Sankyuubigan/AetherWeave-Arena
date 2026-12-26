extends Node3D
## Труп-кукла на PhysicalBones3D (паттерн демо 3d/ragdoll_physics, Godot 4.8):
## PhysicalBone3D под PhysicalBoneSimulator3D, кости сразу уходят в физику —
## персонаж падает «мешком картошки». Импульс смертельного удара раскидывает
## тело пропорционально массам костей (целиком, без разрыва суставов), добивочный
## импульс + случайный торк в грудь дают кувырок. Чем больше урон — тем дальше
## отлетит (масштаб считает RagdollComponent).
## Слои: layer 0 / mask 1 — труп сталкивается только с миром: игрока и живых
## сущностей не толкает, трупы не пушат друг друга.

const AnimatedDecalComponent = preload("res://Graphics/AnimatedDecalComponent.gd")
const DecalFrames = preload("res://Graphics/DecalFrames.gd")

const IMPULSE_BONE := "PB_Chest"
const CHARGE_SHARE := 0.25  # доля импульса, добиваемая в грудь сверх залёта

## Реализм рэгдолла (t_0179): лимиты суставов по анатомии, массы, демпфинг.
## Единая таблица для куклы (Corpse) и скелетного пути (RagdollComponent).
## Дефолты PhysicalBone3D: swing=45/twist=180 у ВСЕХ суставов и damp=0 —
## именно это давало «тряпку»: конечности скручивались на 180° без затухания.
const LINEAR_DAMP := 0.05
const ANGULAR_DAMP := 0.2
const BONE_FRICTION := 0.7

# Категория сустава кости по её имени (префиксы срезаются, регистр — вниз).
static func category_for(bone_name: String) -> String:
	var n := bone_name.to_lower()
	for p in ["pb_", "physicalbone_", "mixamorig1_", "mixamorig_"]:
		if n.begins_with(p):
			n = n.substr(p.length())
	if n.contains("forearm") or n.contains("lowerarm"):
		return "elbow"
	if n.contains("thigh") or n.contains("upperleg") or n.contains("upleg"):
		return "hip"
	if n.contains("calf") or n.contains("shin") or n.contains("lowerleg") or (n.contains("leg") and not n.contains("upleg")):
		return "knee"
	if n.contains("neck") or n.contains("head"):
		return "neck"
	if n.contains("clavicle") or n.contains("shoulder"):
		return "shoulder"
	if n.contains("upperarm") or n.contains("arm"):
		return "upperarm"
	if n.contains("hand") or n.contains("wrist"):
		return "wrist"
	if n.contains("thigh") or n.contains("upperleg"):
		return "hip"
	if n.contains("foot") or n.contains("toe") or n.contains("ankle"):
		return "ankle"
	if n.contains("spine") or n.contains("chest") or n.contains("pelvis") or n.contains("hips"):
		return "spine"
	return "default"

## Анатомическая ось HINGE по rest-позициям (t_0179) — общая для скинов и куклы.
## Ось = cross(кость, вперёд персонажа): плоскость сгибания задают направление
## кости и «вперёд», поэтому ось не вырождается даже в прямой rest-позе (у локтя
## предплечье и кисть коллинеарны — cross(dir1, dir2) там всегда ноль).
## Знак подобран так, чтобы ЕСТЕСТВЕННОЕ сгибание (колено — стопа назад, локоть —
## кисть вперёд, голеностоп — носок вниз, остальное — вперёд) было ПОЛОЖИТЕЛЬНЫМ
## поворотом по правой тройке вокруг оси. HINGE-угол Godot = -φ (hinge.cpp:353),
## поэтому сгибание в лимитах сустава — ОТРИЦАТЕЛЬНАЯ сторона (см. apply_realism).
## dir1 — направление кости (кость − родитель), fwd — «вперёд» в том же
## пространстве. Возвращает ось в том же пространстве или ZERO, если вырождено.
static func hinge_axis_for(cat: String, dir1: Vector3, fwd: Vector3) -> Vector3:
	if dir1.length() < 0.001:
		return Vector3.ZERO
	dir1 = dir1.normalized()
	var axis := dir1.cross(fwd)
	if axis.length() < 0.15:
		axis = dir1.cross(Vector3.UP)
	if axis.length() < 0.15:
		return Vector3.ZERO
	axis = axis.normalized()
	var flex_dir := Vector3.ZERO
	match cat:
		"knee":
			flex_dir = -fwd
		"elbow":
			flex_dir = fwd
		"ankle":
			flex_dir = Vector3.DOWN
		_:
			flex_dir = fwd
	if dir1.cross(flex_dir).dot(axis) > 0.0:
		axis = -axis
	return axis

# Лимиты Cone-сустава: [swing_span, twist_span] в градусах.
static func cone_limits_for(category: String) -> Vector2:
	match category:
		"spine": return Vector2(18.0, 10.0)
		"neck": return Vector2(32.0, 38.0)
		"shoulder": return Vector2(40.0, 25.0)
		"upperarm": return Vector2(60.0, 35.0)
		"elbow": return Vector2(55.0, 12.0)
		"wrist": return Vector2(35.0, 20.0)
		"hip": return Vector2(65.0, 30.0)
		"knee": return Vector2(50.0, 10.0)
		"ankle": return Vector2(60.0, 40.0)
		_: return Vector2(40.0, 20.0)

# Анатомическая ось HINGE-сустава в пространстве скелета (кукла: лицо +Z,
# ноги вдоль -Y, руки в T-позе). HINGE Godot вращается вокруг ЛОКАЛЬНОЙ Z
# оси джойнта (joint_transf = global * joint_offset), поэтому базис ниже
# ставит локальную Z на ось вращения: колено — мировая X (голень назад =
# сгибание), локоть L — +Y, локоть R — -Y (предплечье вперёд = сгибание).
# Без этого joint_offset=identity и «колено» гнулось ВБОК (замер t_0179:
# колени 87-94° вбок при лимите [-8..125] не в той плоскости).
# ЗНАК (t_0179, проба куклы): HINGE-угол Godot = -φ (hinge.cpp:353), а лимиты
# куклы [-8..125/140] ждут сгибание на ПОЛОЖИТЕЛЬНОЙ стороне. Значит ось обязана
# давать сгибание = -φ: колено Z=-X, локоть L Z=-Y, локоть R Z=+Y. Прежние оси
# (Z=+X/+Y/-Y) давали сгибание на отрицательной стороне с лимитом всего 8°:
# мотор бился со сложенной конечностью и на F070 кукла взрывалась (v=891 м/с).
# Переворот Z делается вместе с X, чтобы базис остался собственным вращением.
static func _hinge_axis_basis(cat: String, bone_name: String) -> Basis:
	if cat == "knee":
		return Basis(Vector3(0, 0, 1), Vector3(0, 1, 0), Vector3(-1, 0, 0))
	if cat == "elbow":
		if bone_name.to_lower().contains("r") and not bone_name.to_lower().contains("l"):
			return Basis(Vector3(0, 0, -1), Vector3(-1, 0, 0), Vector3(0, 1, 0))
		return Basis(Vector3(0, 0, -1), Vector3(1, 0, 0), Vector3(0, -1, 0))
	return Basis.IDENTITY

# Масса кости по категории (кг, пропорции тела ~70 кг).
static func mass_for(bone_name: String) -> float:
	match category_for(bone_name):
		"spine": return 9.0
		"neck": return 4.5
		"upperarm": return 2.5
		"elbow": return 1.8
		"wrist": return 0.6
		"hip": return 7.0
		"knee": return 3.5
		"ankle": return 1.2
		"shoulder": return 2.0
		_: return 2.0

## Применяет реализм к одной кости: демпфинг, трение и лимиты её сустава
## (сустав кости — с родительской костью). use_hinge=true — только для куклы
## с известными осями костей: локти/колени становятся HINGE с односторонними
## пределами (сгибание разрешено, переразгибание почти запрещено). Для
## скелетов скинов оси неизвестны — там Cone с симметричными лимитами.
static func apply_realism(pb: PhysicalBone3D, bone_name: String, use_hinge: bool, is_root: bool = false) -> void:
	pb.linear_damp = LINEAR_DAMP
	pb.angular_damp = ANGULAR_DAMP
	pb.friction = BONE_FRICTION
	pb.bounce = 0.0
	# Корневая кость (нет родительской кости с физ-телом): сустава нет вообще.
	# CONE/HINGE на корне не к чему крепить, а лимиты только мешают телу лечь
	# естественно (t_0179 перезапуск, директива п.2).
	if is_root:
		pb.joint_type = PhysicalBone3D.JOINT_TYPE_NONE
		return
	var cat := category_for(bone_name)
	var axis_body: Variant = pb.get_meta("hinge_axis_body") if pb.has_meta("hinge_axis_body") else null
	if axis_body != null:
		# HINGE по анатомической оси из REST-позы скина (t_0179). Ось лежит в
		# body-пространстве кости, поэтому не зависит от позы смерти, в которой
		# создаётся сустав. Cone здесь не годится НИ НА ОДНОМ суставе: в
		# GodotPhysics это МЯГКИЙ ограничитель (Bullet-стиль), под ударом он
		# пробивается, ось вырождается и солвер переворачивает конечность
		# насквозь (замеры: dev 215-239° на колене, локте и плече). HINGE —
		# жёсткий ограничитель с мотором (hinge.cpp:281-333).
		pb.joint_type = PhysicalBone3D.JOINT_TYPE_HINGE
		pb.set("joint_constraints/angular_limit_enabled", true)
		# Свойство ждёт ГРАДУСЫ (pb3d.cpp HingeJointData::_set:257). HINGE-угол
		# Godot = -φ (hinge.cpp:353), а ось в _hinge_axis_for выбрана так, что
		# естественное сгибание = +φ, т.е. ОТРИЦАТЕЛЬНЫЙ угол сустава: сгибание
		# живёт в нижней границе, переразгибание — в верхней.
		match cat:
			"knee":
				pb.set("joint_constraints/angular_limit_lower", -135.0)
				pb.set("joint_constraints/angular_limit_upper", 8.0)
			"elbow":
				pb.set("joint_constraints/angular_limit_lower", -140.0)
				pb.set("joint_constraints/angular_limit_upper", 8.0)
			"ankle":
				# Голеностоп: plantarflexion (носок вниз) — сгибание,
				# dorsiflexion (носок вверх) — ограниченный перегиб.
				pb.set("joint_constraints/angular_limit_lower", -45.0)
				pb.set("joint_constraints/angular_limit_upper", 20.0)
			"spine":
				pb.set("joint_constraints/angular_limit_lower", -25.0)
				pb.set("joint_constraints/angular_limit_upper", 15.0)
			"neck":
				pb.set("joint_constraints/angular_limit_lower", -40.0)
				pb.set("joint_constraints/angular_limit_upper", 25.0)
			"shoulder":
				pb.set("joint_constraints/angular_limit_lower", -45.0)
				pb.set("joint_constraints/angular_limit_upper", 45.0)
			"upperarm":
				pb.set("joint_constraints/angular_limit_lower", -70.0)
				pb.set("joint_constraints/angular_limit_upper", 70.0)
			"hip":
				pb.set("joint_constraints/angular_limit_lower", -100.0)
				pb.set("joint_constraints/angular_limit_upper", 35.0)
			_:
				pb.set("joint_constraints/angular_limit_lower", -60.0)
				pb.set("joint_constraints/angular_limit_upper", 60.0)
		# Ось вращения HINGE — локальная Z джойнта: ставим её в анатомическую
		# ось, X/Y — любой ортонормированный базис вокруг неё.
		var z: Vector3 = (axis_body as Vector3).normalized()
		var x := z.cross(Vector3.UP)
		if x.length() < 0.01:
			x = z.cross(Vector3.RIGHT)
		x = x.normalized()
		var y := z.cross(x)
		# origin joint_offset — точка сустава (начало кости в body-пространстве),
		# её нельзя обнулять: сустав обязан остаться на стыке костей.
		pb.joint_offset = Transform3D(Basis(x, y, z), pb.joint_offset.origin)
	elif use_hinge and (cat == "elbow" or cat == "knee"):
		pb.joint_type = PhysicalBone3D.JOINT_TYPE_HINGE
		pb.set("joint_constraints/angular_limit_enabled", true)
		# ВАЖНО: свойство joint_constraints/* ждёт ГРАДУСЫ — движок сам делает
		# deg_to_rad внутри (pb3d.cpp HingeJointData::_set, строка 257), а _get
		# возвращает градусы. deg_to_rad() здесь = двойное преобразование
		# (лимит 140° превращался в 2.4°). Замер t_0179 это подтвердил.
		pb.set("joint_constraints/angular_limit_lower", -8.0)
		pb.set("joint_constraints/angular_limit_upper", 140.0 if cat == "elbow" else 125.0)
		# Ось вращения HINGE — локальная Z джойнта: joint_offset переводит её
		# в анатомическую ось кости (см. _hinge_axis_basis). pb.transform здесь —
		# поза кости в сцене (до ENTER_TREE ребёнка), сустав создастся позже
		# уже с этим offset.
		var desired_axis := _hinge_axis_basis(cat, bone_name)
		var local_basis := pb.transform.basis.inverse() * desired_axis
		pb.joint_offset = Transform3D(local_basis, Vector3.ZERO)
	else:
		pb.joint_type = PhysicalBone3D.JOINT_TYPE_CONE
		var lim := cone_limits_for(cat)
		# ВАЖНО: свойство joint_constraints/* ждёт ГРАДУСЫ — движок сам делает
		# deg_to_rad внутри (pb3d.cpp ConeJointData::_set, строки 176/182), а _get
		# возвращает градусы (дефолт swing=45, twist=180 — это градусы в _get).
		# deg_to_rad() здесь = двойное преобразование: лимит 18° превращался
		# в 0.31°, сустав запирался почти наглухо и солвер переворачивал конечность
		# насквозь (замер t_0179: dev до 235° при «лимите» 0.3–1°).
		pb.set("joint_constraints/swing_span", lim.x)
		pb.set("joint_constraints/twist_span", lim.y)
		# softness/bias — параметры мягкого ограничителя cone-twist (GodotPhysics,
		# godot_cone_twist_joint_3d.cpp): twist-коррекция включается при
		# |twist| > span*softness с гейном correction/dt*bias. softness=0.15
		# (было) включал коррекцию на 15% лимита с огромным гейном — сустав
		# раскачивался и переворачивался насквозь (замер t_0179: dev 236°,
		# взрыв на F067). Дефолты движка softness=0.8/bias=0.3 — мягкое
		# включение у лимита; bias 0.3→0.6 чуть жёстче удержание.
		pb.set("joint_constraints/softness", 0.8)
		pb.set("joint_constraints/bias", 0.6)


## Задаётся спавнером ДО add_child (в _ready кости уже в физике).
@export var initial_impulse: Vector3 = Vector3.ZERO
## Сколько труп лежит до утопления; утопление — стандартный дешёвый уход.
@export var lifetime := 12.0
@export var sink_time := 1.5

## Подготовка ДО входа детей в дерево: PhysicalBone3D::_notification(ENTER_TREE)
## сам запускает симуляцию (pb.cpp:759) и ставит тела через
## reset_to_rest_position() — это происходит РАНЬШЕ _ready трупа. Поэтому
## раскладку и лимиты готовим в _enter_tree (родитель входит в дерево раньше
## детей), иначе все 13 тел встают в origin скелета («клубок»).
func _enter_tree() -> void:
	var sim := _find_simulator(self)
	if sim == null:
		return
	# ПЕРВОПРИЧИНА «тряпки» (t_0179): в сцене куклы bone_rest записаны
	# АБСОЛЮТНЫМИ позициями (как локальные), а позы костей вообще identity.
	# reset_to_rest_position() ставит тело в
	# skeleton_global * get_bone_global_pose(bone) * body_offset — при identity
	# позе ВСЕ 13 тел оказываются в одной точке origin скелета: рэгдолл был
	# кучей капсул в одной точке, а не скелетом. bone_rest в ассете — это и
	# есть абсолютная раскладка костей, ставим позы по ней (локальная поза =
	# parent_global^-1 * желаемый_global).
	var skel := _find_skeleton(self)
	if skel:
		var desired := {}
		for c in sim.get_children():
			if c is PhysicalBone3D:
				var bone := skel.find_bone(c.bone_name)
				if bone != -1:
					desired[bone] = skel.get_bone_rest(bone)
		for bone in desired:
			var parent := skel.get_bone_parent(bone)
			var parent_global := Transform3D.IDENTITY
			if parent != -1 and desired.has(parent):
				parent_global = desired[parent]
			skel.set_bone_pose(bone, parent_global.affine_inverse() * desired[bone])
	# Реализм до старта симуляции: лимиты/демпфинг применяются и к уже
	# сохранённой сцене куклы (в .tscn зашиты дефолтные twist=180).
	# Корневая кость (нет родительской кости с физ-телом) — без сустава.
	var doll_bones := {}
	for c in sim.get_children():
		if c is PhysicalBone3D:
			doll_bones[c.bone_name] = true
	for c in sim.get_children():
		if c is PhysicalBone3D:
			var pb_bone := skel.find_bone(c.bone_name) if skel else -1
			var is_root := true
			if skel and pb_bone != -1:
				var p := skel.get_bone_parent(pb_bone)
				while p != -1:
					if doll_bones.has(skel.get_bone_name(p)):
						is_root = false
						break
					p = skel.get_bone_parent(p)
			# Кукольный путь: колено/локоть и позвоночник остаются на своих осях и
			# лимитах (тест t_0179 требует колено [-8..125] и Chest = CONE с
			# twist_span). Остальные суставы куклы получают HINGE по rest-раскладке:
			# Cone в GodotPhysics пробивается под ударом и солвер переворачивает
			# конечность насквозь (кукла разлеталась: таз y=155).
			if skel and pb_bone != -1 and not is_root:
				var cat := category_for(c.bone_name)
				if cat != "spine" and cat != "knee" and cat != "elbow":
					var parent_bone := skel.get_bone_parent(pb_bone)
					# Кукла смотрит в +Z (носки стоп в +Z по rest-базису стопы).
					# Направление кости — кость→ребёнок: родитель→кость у куклы
					# даёт диагональ таз→бедро (ось на ~48° мимо анатомической).
					var dir1 := Vector3.ZERO
					for bi in skel.get_bone_count():
						if skel.get_bone_parent(bi) == pb_bone and doll_bones.has(skel.get_bone_name(bi)):
							dir1 = skel.get_bone_rest(bi).origin - skel.get_bone_rest(pb_bone).origin
							break
					if dir1.length() < 0.001 and parent_bone != -1:
						dir1 = skel.get_bone_rest(pb_bone).origin - skel.get_bone_rest(parent_bone).origin
					var axis := hinge_axis_for(cat, dir1, Vector3(0, 0, 1))
					# Голеностоп куклы: dir1 ∥ flex_dir(DOWN) — тест знака в
					# hinge_axis_for вырожден (cross=0), ось выходит перевёрнутой:
					# подошвенное сгибание обязано жить в нижней границе [-45..20].
					if cat == "ankle":
						axis = -axis
					if axis != Vector3.ZERO:
						var to_body: Basis = (skel.get_bone_rest(pb_bone).basis * c.body_offset.basis).inverse()
						c.set_meta("hinge_axis_body", (to_body * axis).normalized())
			apply_realism(c, c.bone_name, true, is_root)

func _ready() -> void:
	var sim := _find_simulator(self)
	if sim == null:
		queue_free()
		return
	sim.physical_bones_start_simulation()
	reset_physics_interpolation()
	if not initial_impulse.is_zero_approx():
		_launch_bones(sim)
	_schedule_cleanup()
	_spawn_blood()

## Залёт: каждому PB импульс, пропорциональный его массе (одинаковая скорость
## всего тела — суставы не рвутся), плюс добивочный импульс и торк в грудь.
func _launch_bones(sim: PhysicalBoneSimulator3D) -> void:
	var pbs: Array[PhysicalBone3D] = []
	var total := 0.0
	for c in sim.get_children():
		if c is PhysicalBone3D:
			pbs.append(c)
			total += c.mass
	if pbs.is_empty() or total <= 0.0:
		return
	var j := initial_impulse.length()
	var dir := initial_impulse / j
	for pb in pbs:
		pb.apply_central_impulse(dir * (j * pb.mass / total))
	var chest := sim.get_node_or_null(NodePath(IMPULSE_BONE)) as PhysicalBone3D
	if chest:
		chest.apply_central_impulse(initial_impulse * CHARGE_SHARE)
		# Torque API у PhysicalBone3D в 4.8 нет (ClassDB: apply_torque_impulse ->
		# false) — кувырок получаем импульсом с боковым смещением от центра масс.
		var off := Vector3(randf_range(0.08, 0.15), randf_range(-0.05, 0.05), randf_range(-0.05, 0.05))
		chest.apply_impulse(initial_impulse * (CHARGE_SHARE * 0.5), off)

## Перекраска куклы под цвет сущности (вызывает RagdollComponent после спавна).
func set_tint(color: Color) -> void:
	for mi in find_children("*", "MeshInstance3D", true, false):
		if mi.mesh == null or mi.mesh.surface_get_material(0) == null:
			continue
		var m := mi.mesh.surface_get_material(0).duplicate() as Material
		if m is BaseMaterial3D:
			(m as BaseMaterial3D).albedo_color = color
			mi.material_override = m

func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node
	for c in node.get_children():
		var f := _find_skeleton(c)
		if f:
			return f
	return null

func _find_simulator(node: Node) -> PhysicalBoneSimulator3D:
	if node is PhysicalBoneSimulator3D:
		return node
	for c in node.get_children():
		var f := _find_simulator(c)
		if f:
			return f
	return null

func _schedule_cleanup() -> void:
	var tw := create_tween()
	tw.tween_interval(maxf(0.1, lifetime - sink_time))
	tw.tween_property(self, "position:y", position.y - 2.5, sink_time)
	tw.tween_callback(queue_free)

## Кровь под трупом (QUEUE Q5, заказ юзера: «кровь под трупами-рэгдоллами»):
## ждём ~0.9 с, пока тело долетит и уляжется, луч вниз — декаль-клякса там,
## где труп РЕАЛЬНО лежит, а не в точке смерти. Живёт 14 с ≈ время трупа.
func _spawn_blood() -> void:
	var scene := get_tree().current_scene if get_tree() else null
	if not scene:
		return
	await get_tree().create_timer(0.9).timeout
	if not is_instance_valid(self) or not is_inside_tree():
		return
	var hit := AnimatedDecalComponent.ground_hit_below(get_world_3d(), global_position)
	if hit.is_empty():
		return
	var decal := AnimatedDecalComponent.new()
	decal.configure(DecalFrames.blood_splatter(Color(0.42, 0.015, 0.015)), 8.0, 14.0, 2.4)
	scene.add_child(decal)
	decal.place(hit.position, hit.normal)
