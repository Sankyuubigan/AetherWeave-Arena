extends SkeletonModifier3D
class_name SkeletonLeanModifier
## Процедурные наклоны корпуса поверх анимации (вердикт спеца 23.11.26).
##   lean — наклон вперёд/назад: Spine/Spine1 по 50% вокруг модельного X
##          (+ = вперёд);
##   bank — крен в повороте вокруг модельного Z (+ = влево, в сторону
##          поворота);
##   dip  — микро-присед: сдвиг Hips вниз, метры.
## Величины ведёт PlayerAnimationComponent (пружины в _update_proc_deltas).
## SkeletonModifier3D применяется ПОСЛЕ всей анимации — поверх AnimationTree
## и CastPlayer, порядок гарантирован пайплайном модификаторов.
## Аддитив в модельном осях: ось переводится в пространство родителя кости
## (конъюгация через global-поворот родителя) — не зависит от rest-ориентации
## Mixamo-костей.

var anim_comp: Node = null  # PlayerAnimationComponent (пружины)

var _spine_i := -1
var _spine1_i := -1
var _hips_i := -1
var _skel_ref: Skeleton3D = null  # скелет, на котором индексы актуальны

## Имена костей в двух ригах: Mixamo (Ch24/Ch45) и UE (knight/noble/wizard).
const SPINE_NAMES := ["mixamorig_Spine", "spine_01"]
const SPINE1_NAMES := ["mixamorig_Spine1", "spine_02"]
const HIPS_NAMES := ["mixamorig_Hips", "pelvis"]

## Индексы костей резолвятся ЛЕНИВО и заново при смене скелета.
## Причина (t_0057): PlayerBuilder.set_skin переносит модификатор на другой
## скелет, _ready() при этом НЕ вызывается повторно — закэшированные индексы
## старого рига указывали на чужие кости (сдвиг на 1: pelvis/spine_01/root
## вместо spine_01/spine_02/pelvis) и наклон корпуса уродовал позу UE-скина.
func _resolve(skel: Skeleton3D) -> void:
	if skel == _skel_ref:
		return
	_skel_ref = skel
	_spine_i = _first_bone(skel, SPINE_NAMES)
	_spine1_i = _first_bone(skel, SPINE1_NAMES)
	_hips_i = _first_bone(skel, HIPS_NAMES)

static func _first_bone(skel: Skeleton3D, names: Array) -> int:
	for n in names:
		var i := skel.find_bone(n)
		if i >= 0:
			return i
	return -1

func _process_modification_with_delta(_delta: float) -> void:
	if anim_comp == null:
		return
	var skel := get_skeleton()
	if skel == null:
		return
	_resolve(skel)
	var lean: float = anim_comp.lean_amount
	var bank: float = anim_comp.bank_amount
	var dip: float = anim_comp.dip_amount
	if absf(lean) < 0.0005 and absf(bank) < 0.0005 and dip < 0.0005:
		return
	# lean/bank: половина на Spine, половина на Spine1 (50/50, спец).
	for bone_i in [_spine_i, _spine1_i]:
		if bone_i < 0:
			continue
		var q: Quaternion = skel.get_bone_pose_rotation(bone_i)
		# Родитель Spine — Hips: его модельный поворот переводит аддитив
		# в его локаль (Godot: A*B = «сначала B»).
		var pg := _parent_global_rot(skel, bone_i)
		if absf(lean) >= 0.0005:
			q = pg.inverse() * Quaternion(Vector3(1, 0, 0), lean * 0.5) * pg * q
		if absf(bank) >= 0.0005:
			# +bank = крен влево → вокруг Z берём отрицательный угол
			# (положительный валит верх к -X).
			q = pg.inverse() * Quaternion(Vector3(0, 0, 1), -bank * 0.5) * pg * q
		skel.set_bone_pose_rotation(bone_i, q)
	if _hips_i >= 0 and dip >= 0.0005:
		var p := skel.get_bone_pose_position(_hips_i)
		p.y -= dip
		skel.set_bone_pose_position(_hips_i, p)

func _parent_global_rot(skel: Skeleton3D, bone_i: int) -> Quaternion:
	var par := skel.get_bone_parent(bone_i)
	if par < 0:
		return Quaternion.IDENTITY
	return skel.get_bone_global_pose(par).basis.get_rotation_quaternion()
