extends SkeletonModifier3D
class_name HandPoseModifier3D
const HPL = preload("res://Graphics/HandPoseLibrary.gd")
## Позы пальцев поверх анимации (вердикт спеца 23.11.26).
## Аддитивный сгиб вокруг локальной оси каждой фаланги (seg1→curl.x,
## seg2→curl.y, seg3→curl.z). Вес/preset ведёт PlayerAnimationComponent
## (SkillDB.hand_pose): вес 0 = клип с родными пальцами (Mixamo) — не трогаем;
## вес 1 = нейро/UAL-клип без пальцев — накладываем пресет.
## SkeletonModifier3D применяется ПОСЛЕ всей анимации.

var anim_comp: Node = null   # PlayerAnimationComponent (вес/preset)
var weight: float = 0.0      # 0 = не трогать, 1 = пресет
var preset: String = "RELAXED"
## "" = обе кисти; "Left"/"Right" = только эта (напр. хват оружия одной рукой).
var side_filter: String = ""

var _bones: Array = []       # [ [idx, seg, finger, side], ... ] на 30 фаланг
var _skel_ref: Skeleton3D = null

## Индексы фаланг резолвятся ЛЕНИВО и заново при смене скелета.
## Причина (t_0057): PlayerBuilder.set_skin переносит модификатор на другой
## скелет, _ready() повторно НЕ вызывается — закэшированные индексы старого
## рига били бы по чужим костям. Плюс поддержка UE-имён фаланг.
func _resolve(skel: Skeleton3D) -> void:
	if skel == _skel_ref:
		return
	_skel_ref = skel
	_bones.clear()
	for side in ["Left", "Right"]:
		for finger in HPL.FINGERS:
			for seg in [1, 2, 3]:
				var idx := skel.find_bone(HPL.bone_name(side, finger, seg))
				if idx < 0:
					idx = skel.find_bone(_ue_bone_name(side, finger, seg))
				if idx >= 0:
					_bones.append([idx, seg, finger, side])

## UE-риг: thumb_01_l / index_01_l / middle_01_l / ring_01_l / pinky_01_l
static func _ue_bone_name(side: String, finger: String, seg: int) -> String:
	return "%s_%02d_%s" % [finger.to_lower(), seg, "l" if side == "Left" else "r"]

func _process_modification_with_delta(_delta: float) -> void:
	var skel := get_skeleton()
	if skel == null:
		return
	_resolve(skel)
	if weight <= 0.001 or _bones.is_empty():
		return
	for b in _bones:
		if side_filter != "" and b[3] != side_filter:
			continue
		var idx: int = b[0]
		var seg: int = b[1]
		var finger: String = b[2]
		var curl := HPL.curl_for(preset, finger)  # Vector3 deg
		var deg: float = curl.x if seg == 1 else (curl.y if seg == 2 else curl.z)
		var q: Quaternion = skel.get_bone_pose_rotation(idx)
		q = q * Quaternion(Vector3(1, 0, 0), deg_to_rad(deg) * weight)
		skel.set_bone_pose_rotation(idx, q.normalized())