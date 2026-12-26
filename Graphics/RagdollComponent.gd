extends Node
## Рэгдолл-смерть через PhysicalBones3D (заказ юзера 18.11.26: «отключаем
## анимации вообще, включаем физику костей, персонаж падает как мешок картошки,
## реалистично отлетая от удара»; чем больше смертельный урон — тем сильнее
## кинетический удар). Компонент — ребёнок сущности, вешается генератором сцены.
##
## Два пути activate():
##  1. У сущности есть Skeleton3D + PhysicalBoneSimulator3D с костями — оживляем
##     их (глушим AnimationPlayer/AnimationTree, стартуем симуляцию, импульс).
##  2. Капсульный манекен (скелета нет) — спавним куклу-труп ragdoll_dummy.tscn
##     в current_scene (не ребёнком сущности: MovingDummy движется, труп остаётся).

const IMPULSE_BASE := 15.0        # Н·с — база кинетического удара
const IMPULSE_PER_DAMAGE := 0.4   # Н·с за единицу урона (∝ смертельный урон)
# (рендер-проба 19.11.26: 40+3×дамаг при массе костей ~2.5 кг = 75 м/с —
# труп улетал на 7+ м от места смерти, «исчезал»; 15+0.4x = дуга 2–4 м)
const IMPULSE_CAP := 60.0         # потолок урона в формуле (гигантский AoE не улетает на Луну)
const UP_BIAS := 0.45             # подъёмная доля импульса — дуга, не в пол
const MAX_BONE_IMPULSE := 6.0     # Н·с — потолок импульса на одну кость (t_0078)
const MAX_BONE_DV := 5.0          # м/с — потолок прироста скорости кости (t_0179)

# Таблица реализма (лимиты суставов/массы/демпфинг) — единая с куклой-трупом.
const RagdollCorpseScript = preload("res://Graphics/RagdollCorpse.gd")

## WHITELIST рэгдолла (t_0179 перезапуск): физ-тела ТОЛЬКО для 15 основных
## костей. Пальцы/twist/ball/микрокости физики НЕ получают — на реальном скине
## (65 костей) получалось 52 пересекающиеся капсулы, солвер взрывался в первый
## кадр: «внутренности колбасит, потрошится на атомы» (жалоба владельца).
## Ключ — канонический слот, значения — нормализованные имена двух ригов:
## UE (pelvis/spine_03/Head/...) и mixamo (Hips/Spine2/Head/...).
const RAGDOLL_SLOTS := {
	"pelvis": ["pelvis", "hips"],
	"chest": ["spine_03", "spine3", "spine2", "chest", "spine_02", "spine1"],
	"head": ["head"],
	"clavicle_l": ["clavicle_l", "leftshoulder", "shoulder_l"],
	"clavicle_r": ["clavicle_r", "rightshoulder", "shoulder_r"],
	"upperarm_l": ["upperarm_l", "leftarm", "arm_l"],
	"upperarm_r": ["upperarm_r", "rightarm", "arm_r"],
	"lowerarm_l": ["lowerarm_l", "leftforearm", "forearm_l"],
	"lowerarm_r": ["lowerarm_r", "rightforearm", "forearm_r"],
	"thigh_l": ["thigh_l", "leftupleg", "upleg_l"],
	"thigh_r": ["thigh_r", "rightupleg", "upleg_r"],
	"calf_l": ["calf_l", "leftleg", "leg_l"],
	"calf_r": ["calf_r", "rightleg", "leg_r"],
	"foot_l": ["foot_l", "leftfoot"],
	"foot_r": ["foot_r", "rightfoot"],
}
## Радиус капсулы по слоту (м) — анатомический, НЕ «доля длины»: при доле
## голова/стопы получали радиус 1–2 см и проваливались сквозь пол.
const SLOT_RADIUS := {
	"pelvis": 0.10, "chest": 0.11, "head": 0.09,
	"clavicle_l": 0.05, "clavicle_r": 0.05,
	"upperarm_l": 0.055, "upperarm_r": 0.055,
	"lowerarm_l": 0.045, "lowerarm_r": 0.045,
	"thigh_l": 0.075, "thigh_r": 0.075,
	"calf_l": 0.06, "calf_r": 0.06,
	"foot_l": 0.04, "foot_r": 0.04,
}
## Масса по слоту (кг): таз/грудь тяжелее конечностей — тело ложится, а не
## встаёт на голову. Сумма ~56 кг.
const SLOT_MASS := {
	"pelvis": 9.0, "chest": 9.0, "head": 4.5,
	"clavicle_l": 2.0, "clavicle_r": 2.0,
	"upperarm_l": 2.5, "upperarm_r": 2.5,
	"lowerarm_l": 1.8, "lowerarm_r": 1.8,
	"thigh_l": 7.0, "thigh_r": 7.0,
	"calf_l": 3.5, "calf_r": 3.5,
	"foot_l": 1.2, "foot_r": 1.2,
}
const MIN_BONE_LEN := 0.06   # короче — микрокость, физики не даём
const LEAF_CAPSULE_LEN := 0.16  # лист без детей (голова): длина капсулы

@export var doll_scene: PackedScene = preload("res://Scenes/ragdoll_dummy.tscn")
## Цвет куклы-трупа = цвет сущности (у манекенов красный, у ада — body_color).
@export var tint := Color(1.0, 0.0, 0.0)

## amount — смертельный урон, hit_dir — направление удара (снаряда/взрыва/удара).
## Возвращает true, если сработал СКЕЛЕТНЫЙ путь (реальный скин падает физикой).
## false — скелета нет, спавнится капсульная кукла (визуал сущности надо скрыть).
func activate(amount: int, hit_dir: Vector3) -> bool:
	var body := get_parent() as Node3D
	if body == null:
		return false
	var sim := _ensure_simulator(body)
	# Пустой симулятор (без PhysicalBone3D) — путь в никуда: визуал скрыт, а
	# кукла не спавнится, сущность «просто исчезает» (фидбэк юзера 19.11.26).
	if sim != null and _sim_has_bones(sim):
		_activate_physical_bones(body, sim, amount, hit_dir)
		return true
	_spawn_doll(body, amount, hit_dir)
	return false

## Модуль импульса от смертельного урона: больше урон — сильнее отброс.
func impulse_magnitude(amount: int) -> float:
	return IMPULSE_BASE + clampf(float(amount), 1.0, IMPULSE_CAP) * IMPULSE_PER_DAMAGE

## Вектор залёта: направление удара с подъёмной долей (кукла летит по дуге).
func launch_impulse(amount: int, hit_dir: Vector3) -> Vector3:
	var dir := hit_dir
	if dir.length_squared() < 0.001:
		dir = Vector3.UP
	var lifted := Vector3(dir.x, absf(dir.y) * 0.5 + UP_BIAS, dir.z)
	return lifted.normalized() * impulse_magnitude(amount)

## Только симулятор с реальными PhysicalBone3D-детьми годится для скелетного
## пути (см. activate — пустой симулятор съедал смерть).
func _sim_has_bones(sim: PhysicalBoneSimulator3D) -> bool:
	for c in sim.get_children():
		if c is PhysicalBone3D:
			return true
	return false

## Скелетный путь (будущие мобы со скинами): анимации выкл, физика костей вкл.
func _activate_physical_bones(body: Node3D, sim: PhysicalBoneSimulator3D, amount: int, hit_dir: Vector3) -> void:
	for ap in body.find_children("*", "AnimationPlayer", true, false):
		ap.stop()
	for at in body.find_children("*", "AnimationTree", true, false):
		at.active = false
	# Реализм ДО старта: лимиты суставов (Cone по анатомии), демпфинг, массы.
	# Раньше здесь был PIN без лимитов, масса 1 у всех костей и damp=0 —
	# тело складывалось «тряпкой» (t_0179).
	var pbs: Array[PhysicalBone3D] = []
	var total_mass := 0.0
	var pb_bones := {}
	for c in sim.get_children():
		if c is PhysicalBone3D:
			pb_bones[(c as PhysicalBone3D).bone_name] = true
	var skel := _find_skeleton(body)
	if skel != null:
		var s := skel.global_transform.basis.get_scale()
		if absf(s.x - 1.0) > 0.001 or absf(s.y - 1.0) > 0.001 or absf(s.z - 1.0) > 0.001:
			push_warning("[Ragdoll] масштаб Skeleton3D != 1.0: %s — капсулы/массы в локальном масштабе" % str(s))
	for c in sim.get_children():
		if c is PhysicalBone3D:
			var pb := c as PhysicalBone3D
			# Корень = нет предка-кости с физ-телом: сустав ему не нужен (п.2).
			var is_root := true
			if skel != null:
				var b := skel.find_bone(pb.bone_name)
				var p := skel.get_bone_parent(b) if b >= 0 else -1
				while p >= 0:
					if pb_bones.has(skel.get_bone_name(p)):
						is_root = false
						break
					p = skel.get_bone_parent(p)
			RagdollCorpseScript.apply_realism(pb, pb.bone_name, pb.has_meta("hinge_axis_body"), is_root)
			pbs.append(pb)
			total_mass += pb.mass
	sim.physical_bones_start_simulation()
	sim.reset_physics_interpolation()
	# Импульс распределяется ПРОПОРЦИОНАЛЬНО массе (одинаковая скорость всего
	# тела — суставы не рвутся), с потолком Δv на кость. Раньше один и тот же
	# вектор давался каждой кости: лёгкие кисти улетали на 6 м/с, таз еле
	# двигался — конечности складывались/выворачивались (t_0179, t_0078).
	var imp := launch_impulse(amount, hit_dir)
	if total_mass > 0.0 and imp.length_squared() > 0.0:
		var dir := imp.normalized()
		var j := imp.length()
		for pb in pbs:
			var bone_j := minf(j * pb.mass / total_mass, pb.mass * MAX_BONE_DV)
			pb.apply_central_impulse(dir * bone_j)

## Путь манекенов: кукла-труп в current_scene на месте смерти.
func _spawn_doll(body: Node3D, amount: int, hit_dir: Vector3) -> void:
	var tree := get_tree()
	if doll_scene == null or tree == null or tree.current_scene == null:
		return
	var doll := doll_scene.instantiate()
	doll.set("initial_impulse", launch_impulse(amount, hit_dir))
	# ПОЗИЦИЯ ДО add_child (грабля как у SoftBody3D, фидбэк юзера 19.11.26
	# «трупы просто исчезают»): в _ready кости уходят в физику — динамические
	# PhysicalBone3D живут в глобальном пространстве и НЕ следуют за корнем
	# после старта симуляции. Спавн в origin + перенос «на место смерти»
	# после add_child оставлял кости лежать у (0,0,0) карты.
	var scene_root := tree.current_scene as Node3D
	if scene_root:
		doll.position = scene_root.global_transform.affine_inverse() \
				* _ground_position(body)
	tree.current_scene.add_child(doll)
	doll.reset_physics_interpolation()
	doll.set_tint(tint)

## Земля под сущностью: манекен = капсула, origin в центре → низ = origin − h/2
## (учитывая offset коллайдера: у адских ближников капсула поднята на 0.9).
func _ground_position(body: Node3D) -> Vector3:
	var cols := body.find_children("*", "CollisionShape3D", true, false)
	if not cols.is_empty():
		var cs := cols[0] as CollisionShape3D
		if cs.shape is CapsuleShape3D:
			var cap := cs.shape as CapsuleShape3D
			return body.global_position + Vector3(0.0, cs.position.y - cap.height * 0.5, 0.0)
	return body.global_position

## Убрать следы смерти перед воскрешением (серверный респавн 29.11.26):
## убрать все куклы-трупы и вернуть скелет из физики в анимацию.
func clear() -> void:
	var body := get_parent() as Node3D
	if body != null:
		# Трупы спавнятся в current_scene без привязки к владельцу, поэтому
		# убираем ВСЕ (респавн — событие редкое, чужие трупы тоже пора убрать).
		var tree := get_tree()
		if tree != null and tree.current_scene != null:
			for d in tree.current_scene.find_children("*", "RigidBody3D", true, false):
				if d.name.begins_with("Ragdoll"):
					d.queue_free()
		# Восстанавливаем ТОЛЬКО симуляцию костей. AnimationPlayer у игрока
		# управляется внешним AnimationTree: ap.play() без имени запускал
		# пустую анимацию «» и сыпал ERROR: Animation not found (поймано гейтом).
		#
		# t_0078 (корень «после респавна игрока уносит на 40 м»):
		# physical_bones_stop_simulation() НЕ убирает PhysicalBone3D из дерева —
		# кости остаются RigidBody3D с включённой коллизией (layer/mask=1,
		# body_mode=KINEMATIC, см. physical_bone_3d.cpp _stop_physics_simulation).
		# Капсула воскрешённого игрока стоит ровно в этих костях → recovery
		# внутри move_and_slide выталкивал тело каждый тик (~36 м/с, замер
		# temp/probe_respawn_bones.gd: дрейф 10.9 м за 0.3 с, после удаления
		# костей — 0.0). Поэтому физ-кости снимаем с дерева целиком: рэгдолл —
		# временное состояние, после воскрешения скелет снова чистый.
		for sim in _all_simulators(body):
			if not _sim_has_bones(sim):
				continue
			sim.physical_bones_stop_simulation()
			for c in sim.get_children():
				if c is PhysicalBone3D:
					_detach_physical_bone(c)
			# Симулятор строит activate() заново (RagdollSimulator), поэтому
			# пустой узел не держим — иначе каждый респавн копил бы по узлу.
			sim.queue_free()
		for at in body.find_children("*", "AnimationTree", true, false):
			at.active = true

## Снять физ-кость с дерева. Коллизию гасим СРАЗУ: queue_free отложен до
## конца кадра, а капсула сущности уже стоит в этих костях — иначе
## move_and_slide recovery успевает толкнуть тело (t_0078).
func _detach_physical_bone(pb: PhysicalBone3D) -> void:
	pb.collision_layer = 0
	pb.collision_mask = 0
	for cs in pb.find_children("*", "CollisionShape3D", true, false):
		(cs as CollisionShape3D).disabled = true
	pb.queue_free()

## Симулятор с РЕАЛЬНЫМИ костями. Godot 4.8 сам вешает на каждый Skeleton3D
## ПУСТОЙ compat-симулятор (skeleton_3d.cpp: setup_simulator) — из-за него
## старый _find_simulator всегда возвращал пустышку, и любая смерть падала в
## капсульного манекена (жалоба юзера 05.12.26: «маленькая болванка вместо
## реального скина фактического размера»). Поэтому сначала ищем симулятор
## С костями, и только если такого нет — строим его сами.
func _ensure_simulator(body: Node3D) -> PhysicalBoneSimulator3D:
	var sim := _find_simulator(body)
	if sim != null and _sim_has_bones(sim):
		return sim
	var skel := _find_skeleton(body)
	if skel == null:
		return sim
	return _build_physical_bones(skel)

func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node
	for c in node.get_children():
		var f := _find_skeleton(c)
		if f != null:
			return f
	return null

## Нормализация имени кости: снимаем префиксы ригов (mixamo/UE/экспортёры).
static func _norm_bone_name(raw: String) -> String:
	var n := raw.to_lower()
	for p in ["mixamorig1_", "mixamorig_", "physicalbone_", "pb_"]:
		if n.begins_with(p):
			n = n.substr(p.length())
	return n

## Слот → bone_id по приоритету имён (первое совпадение в списке слота).
static func _slot_bone_ids(skel: Skeleton3D) -> Dictionary:
	var out := {}
	for slot in RAGDOLL_SLOTS:
		for want in RAGDOLL_SLOTS[slot]:
			var found := -1
			for i in skel.get_bone_count():
				if _norm_bone_name(skel.get_bone_name(i)) == want:
					found = i
					break
			if found >= 0:
				out[slot] = found
				break
	return out

## Ближайший потомок кости (BFS по дереву); only_whitelist — только из набора.
static func _nearest_descendant(skel: Skeleton3D, bone_id: int, whitelist: Dictionary) -> int:
	var queue: Array[int] = []
	for c in skel.get_bone_children(bone_id):
		queue.append(c)
	while not queue.is_empty():
		var b: int = queue.pop_front()
		if whitelist.is_empty() or whitelist.has(b):
			return b
		for c in skel.get_bone_children(b):
			queue.append(c)
	return -1

## Построить физический скелет из rest-позы. WHITELIST (t_0179 перезапуск):
## физ-тела только для 15 основных костей (RAGDOLL_SLOTS). Капсула кости идёт
## от её origin до origin ближайшего whitelist-потомка (пропущенные spine_01/02,
## neck не оставляют дыр в торсе); лист без потомков — короткая капсула.
## Корневая кость (нет whitelist-предка) получает joint_type=NONE в apply_realism.
func _build_physical_bones(skel: Skeleton3D) -> PhysicalBoneSimulator3D:
	var sim := PhysicalBoneSimulator3D.new()
	sim.name = "RagdollSimulator"
	skel.add_child(sim)
	var count := skel.get_bone_count()
	var relative_rest: Array[Transform3D] = []
	relative_rest.resize(count)
	for bone_id in count:
		var parent := skel.get_bone_parent(bone_id)
		if parent < 0:
			relative_rest[bone_id] = skel.get_bone_rest(bone_id)
		else:
			relative_rest[bone_id] = relative_rest[parent] * skel.get_bone_rest(bone_id)
	var slots := _slot_bone_ids(skel)
	var whitelist := {}
	for slot in slots:
		whitelist[slots[slot]] = slot
	var built: Array[String] = []
	for slot in slots:
		var bone_id: int = slots[slot]
		var pb := _create_physical_bone(skel, bone_id, slot, relative_rest, whitelist)
		if pb == null:
			continue
		pb.bone_name = skel.get_bone_name(bone_id)
		sim.add_child(pb)
		# HINGE-ось для колена/локтя/голеностопа (t_0179): считается по REST-позе
		# скелета и живёт в body-пространстве кости, поэтому не зависит от позы
		# смерти, в которой создаётся сустав. Нет meta — сустав останется CONE.
		var hinge_axis := _hinge_axis_for(skel, bone_id, slot, relative_rest, pb)
		if hinge_axis != Vector3.ZERO:
			pb.set_meta("hinge_axis_body", hinge_axis)
		built.append("%s(%s)" % [skel.get_bone_name(bone_id), slot])
		# JointType/лимиты/масса выставляются в _activate_physical_bones
		# (apply_realism) — здесь только геометрия кости.
	# PhysicalBone3D на ENTER_TREE сам стартует симуляцию (pb.cpp) — суставы
	# могли создаться до того, как все кости построены/настроены. Останавливаем:
	# настоящий старт — в _activate_physical_bones после apply_realism.
	sim.physical_bones_stop_simulation()
	print("[Ragdoll] физ-тела: %d костей из %d в скелете: %s" % [built.size(), count, str(built)])
	return sim

## «Вперёд» персонажа из геометрии стопы (стопа→носок) в пространстве скелета.
## Не зависит от поворота Skeleton3D (у UE-скинов он не identity).
static func _forward_from_feet(skel: Skeleton3D, relative_rest: Array[Transform3D]) -> Vector3:
	for i in skel.get_bone_count():
		var n := _norm_bone_name(skel.get_bone_name(i))
		if not (n.contains("ball") or n.contains("toe")):
			continue
		var p := skel.get_bone_parent(i)
		if p < 0:
			continue
		var d := relative_rest[i].origin - relative_rest[p].origin
		if d.length() > 0.01:
			return d.normalized()
	return Vector3(0, 0, -1)

## Анатомическая ось HINGE по REST-позе скина (t_0179). Расчёт оси и знака —
## общий с куклой (RagdollCorpse.hinge_axis_for), здесь только перевод в
## body-пространство кости (мир = skel * pose * body_offset * v).
static func _hinge_axis_for(skel: Skeleton3D, bone_id: int, slot: String,
		relative_rest: Array[Transform3D], pb: PhysicalBone3D) -> Vector3:
	var cat := RagdollCorpseScript.category_for(slot)
	if cat == "spine" and slot == "pelvis":
		return Vector3.ZERO
	var parent := skel.get_bone_parent(bone_id)
	if parent < 0:
		return Vector3.ZERO
	var dir1 := relative_rest[bone_id].origin - relative_rest[parent].origin
	var fwd := _forward_from_feet(skel, relative_rest)
	var axis := RagdollCorpseScript.hinge_axis_for(cat, dir1, fwd)
	if axis == Vector3.ZERO:
		return Vector3.ZERO
	var to_body := (relative_rest[bone_id].basis * pb.body_offset.basis).inverse()
	return (to_body * axis).normalized()

func _create_physical_bone(skel: Skeleton3D, bone_id: int, slot: String,
		relative_rest: Array[Transform3D], whitelist: Dictionary) -> PhysicalBone3D:
	# Направление и длина капсулы: до ближайшего whitelist-потомка, иначе до
	# любого потомка, иначе (лист) — вдоль собственного rest-смещения кости.
	var dir_local := Vector3.ZERO
	var length := 0.0
	var next_id := _nearest_descendant(skel, bone_id, whitelist)
	if next_id < 0:
		next_id = _nearest_descendant(skel, bone_id, {})
	if next_id >= 0:
		var off := relative_rest[bone_id].basis.inverse() * (
			relative_rest[next_id].origin - relative_rest[bone_id].origin)
		if off.length() >= MIN_BONE_LEN:
			dir_local = off
			length = off.length()
	if length <= 0.0:
		var own := skel.get_bone_rest(bone_id).origin
		dir_local = own.normalized() if own.length() > 0.001 else Vector3(0, 1, 0)
		length = LEAF_CAPSULE_LEN
	# Стопа: капсула на всю длину до носка идёт вперёд-ВНИЗ (ось стопы в rest
	# наклонена ~36° к горизонту) — в стоячей позе её низ уже ниже пола,
	# при падении носок втыкается в пол и контакт+сустав взрывают тело
	# (проба temp/probe_explosion.gd: F21 скорость стопы 34 м/с, bbox 20 м).
	# Укорачиваем до 65% длины: якорь сустава не зависит от длины капсулы.
	if slot == "foot_l" or slot == "foot_r":
		length *= 0.65
	var radius: float = SLOT_RADIUS.get(slot, 0.06)
	var height := maxf(length, 2.0 * radius + 0.02)
	var half_height := height * 0.5
	var capsule := CapsuleShape3D.new()
	capsule.height = height
	capsule.radius = radius
	var cs := CollisionShape3D.new()
	cs.name = "CollisionShape3D"
	cs.shape = capsule
	# Капсула растёт по локальной Y → разворачиваем её в −Z кости (к ребёнку).
	cs.transform = Transform3D(
		Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0)), Vector3.ZERO)
	var up := Vector3(0, 1, 0)
	if absf(up.cross(dir_local).length()) < 0.001:
		up = Vector3(0, 0, 1)
	var body_t := Transform3D()
	body_t.basis = Basis.looking_at(dir_local, up)
	body_t.origin = body_t.basis * Vector3(0, 0, -half_height)
	var joint_t := Transform3D()
	joint_t.origin = Vector3(0, 0, half_height)
	var pb := PhysicalBone3D.new()
	pb.name = "PhysicalBone_" + skel.get_bone_name(bone_id)
	pb.mass = SLOT_MASS.get(slot, 2.0)
	pb.collision_layer = 0
	pb.collision_mask = 1
	pb.add_child(cs)
	pb.body_offset = body_t
	pb.joint_offset = joint_t
	return pb

func _find_simulator(node: Node) -> PhysicalBoneSimulator3D:
	var first: PhysicalBoneSimulator3D = null
	for n in _all_simulators(node):
		if _sim_has_bones(n):
			return n
		if first == null:
			first = n
	return first

func _all_simulators(node: Node) -> Array:
	var out: Array = []
	if node is PhysicalBoneSimulator3D:
		out.append(node)
	for c in node.get_children():
		out.append_array(_all_simulators(c))
	return out
