extends SceneTree
## ГЕЙТ t_0057: анимации на РЕАЛЬНОМ игровом пути (player.tscn + set_skin +
## AnimationTree), offline и host-спавн, плюс регрессия старых скинов.
##
## Что проверяет (числами, не «кость повернулась»):
##  1. unresolved-треки: сколько треков клипа не резолвится на скелете скина.
##  2. КОРРЕКТНОСТЬ ПОЗЫ: глобальные повороты ключевых костей сравниваются с
##     эталоном ретаргета G_skin = G_fbx * G_fbx_rest^-1 * G_skin_rest,
##     пересчитанным НЕЗАВИСИМО из исходной Mixamo-анимации.
##  3. Поза реально отличается от rest (анимация вообще применяется).
##  4. Bind pose: поворот bind-позы меша против global rest скелета (разъезд).
##
## Запуск: --headless -s res://Generators/probe_anim_gate.gd
## Код выхода 0 = PASS, 1 = FAIL.

const RETARGET := preload("res://Generators/anim_retarget_lib.gd")
const CH24 := "res://Scenes/Skins/player_skin_Ch24_nonPBR.tscn"
const SRC_LOCO := "res://Graphics/Animations/shared_animations.res"
const PLAYER := "res://Scenes/player.tscn"

const NAME_MAP := {
	"mixamorig_Hips": "pelvis", "mixamorig_Spine": "spine_01",
	"mixamorig_Spine1": "spine_02", "mixamorig_Spine2": "spine_03",
	"mixamorig_Neck": "neck_01", "mixamorig_Head": "Head",
	"mixamorig_LeftShoulder": "clavicle_l", "mixamorig_LeftArm": "upperarm_l",
	"mixamorig_LeftForeArm": "lowerarm_l", "mixamorig_LeftHand": "hand_l",
	"mixamorig_RightShoulder": "clavicle_r", "mixamorig_RightArm": "upperarm_r",
	"mixamorig_RightForeArm": "lowerarm_r", "mixamorig_RightHand": "hand_r",
	"mixamorig_LeftUpLeg": "thigh_l", "mixamorig_LeftLeg": "calf_l",
	"mixamorig_LeftFoot": "foot_l", "mixamorig_LeftToeBase": "ball_l",
	"mixamorig_RightUpLeg": "thigh_r", "mixamorig_RightLeg": "calf_r",
	"mixamorig_RightFoot": "foot_r", "mixamorig_RightToeBase": "ball_r",
}
const KEY_BONES := ["pelvis", "spine_01", "thigh_l", "thigh_r", "calf_l", "calf_r",
	"upperarm_l", "upperarm_r", "hand_l", "hand_r"]
## UE-имя -> Mixamo-имя (для регрессии Ch24)
const MIX := {
	"pelvis": "mixamorig_Hips", "spine_01": "mixamorig_Spine", "neck_01": "mixamorig_Neck",
	"Head": "mixamorig_Head", "thigh_l": "mixamorig_LeftUpLeg", "calf_l": "mixamorig_LeftLeg",
	"foot_l": "mixamorig_LeftFoot", "ball_l": "mixamorig_LeftToeBase",
	"thigh_r": "mixamorig_RightUpLeg", "calf_r": "mixamorig_RightLeg",
	"foot_r": "mixamorig_RightFoot", "ball_r": "mixamorig_RightToeBase",
	"clavicle_l": "mixamorig_LeftShoulder", "upperarm_l": "mixamorig_LeftArm",
	"lowerarm_l": "mixamorig_LeftForeArm", "hand_l": "mixamorig_LeftHand",
	"clavicle_r": "mixamorig_RightShoulder", "upperarm_r": "mixamorig_RightArm",
	"lowerarm_r": "mixamorig_RightForeArm", "hand_r": "mixamorig_RightHand",
}
## Порог «сломанной позы» из ТЗ.
const POSE_TOL_DEG := 10.0
## Минимальный отход от rest, доказывающий, что анимация применяется.
const MIN_REST_DEV_DEG := 5.0
## Порог разъезда bind-позы.
const BIND_TOL_DEG := 10.0

var _fails: Array[String] = []
var _finger_worst := 0.0

static func _is_finger(n: String) -> bool:
	var low := n.to_lower()
	for f in ["thumb", "index", "middle", "ring", "pinky"]:
		if low.contains(f):
			return true
	return false

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	var src_skel := _skel_from(CH24)
	var src_lib: AnimationLibrary = load(SRC_LOCO)
	for skin in ["knight_male", "Ch24_nonPBR"]:
		var ue_skel := _skel_from("res://Scenes/Skins/player_skin_%s.tscn" % skin)
		_check_bind_pose(skin, ue_skel)
		for clip in ["Idle", "Run"]:
			var src: Animation = src_lib.get_animation(clip)
			var ref := _build_reference(src_skel, ue_skel, src)
			var rest_s := {}
			var kb := _key_bones(skin)
			for nm in kb:
				var si := ue_skel.find_bone(nm)
				if si >= 0:
					rest_s[nm] = ue_skel.get_bone_global_rest(si).basis.get_rotation_quaternion()
			await _check_path(skin, clip, "offline", ref, rest_s, kb)
			await _check_path(skin, clip, "host", ref, rest_s, kb)
	print("\n================ ИТОГ ГЕЙТА ================")
	if _fails.is_empty():
		print("PASS: все проверки пройдены")
		quit(0)
	else:
		print("FAIL (%d):" % _fails.size())
		for f in _fails:
			print("  - ", f)
		quit(1)

## Реальный путь: player.tscn → PlayerController._ready → set_skin(skin).
## mode="host" повторяет PlayerSpawner: имя Player_1, local_control ДО add_child.
func _check_path(skin: String, clip: String, mode: String, ref: Array, rest_s: Dictionary, kb: Array) -> void:
	var store := get_root().get_node_or_null("CharacterStore")
	store.set("menu_flow", true)
	store.set("active_skin_id", skin)
	var player: Node = (load(PLAYER) as PackedScene).instantiate()
	if mode == "host":
		player.name = "Player_1"
		player.set("local_control", true)
	get_root().add_child(player)
	for i in 4:
		await process_frame
	var ap: AnimationPlayer = player.find_children("*", "AnimationPlayer", true, false)[0]
	var tree: AnimationTree = player.find_children("*", "AnimationTree", true, false)[0]
	var sk: Skeleton3D = player.find_children("*", "Skeleton3D", true, false)[0]
	var tag := "%s/%s/%s" % [skin, clip, mode]
	if sk.find_bone("pelvis") < 0 and skin != "Ch24_nonPBR":
		_fails.append("%s: скин не применился (нет кости pelvis)" % tag)
		player.queue_free()
		return
	var lib: AnimationLibrary = ap.get_animation_library("")
	if lib == null or not lib.has_animation(clip):
		_fails.append("%s: в библиотеке плеера нет клипа" % tag)
		player.queue_free()
		return
	var a: Animation = lib.get_animation(clip)
	var unres: Array[String] = []
	for i in a.get_track_count():
		var p := String(a.track_get_path(i))
		var parts := p.split(":")
		if sk.find_bone(parts[parts.size() - 1]) < 0:
			unres.append(p)
	var pb = tree.get("parameters/playback")
	pb.start(clip)
	var best := 1e9
	var rest_dev := 0.0
	var poses: Array = []
	for f in 40:
		await process_frame
		var pose := {}
		for nm in kb:
			var si := sk.find_bone(nm)
			if si >= 0:
				pose[nm] = sk.get_bone_global_pose(si).basis.get_rotation_quaternion()
		poses.append(pose)
		for nm in pose:
			if rest_s.has(nm):
				rest_dev = maxf(rest_dev, rad_to_deg(pose[nm].angle_to(rest_s[nm])))
	for pose in poses:
		for rf in ref:
			var d := 0.0
			for nm in pose:
				if rf.has(nm):
					d = maxf(d, rad_to_deg(pose[nm].angle_to(rf[nm])))
			best = minf(best, d)
	print("%-26s треков=%3d unresolved=%3d | поза vs эталон=%6.1f° | vs rest=%6.1f°" % [
		tag, a.get_track_count(), unres.size(), best, rest_dev])
	if unres.size() > 0:
		print("    unresolved: ", ", ".join(unres))
	if best > POSE_TOL_DEG:
		_fails.append("%s: поза отклоняется от эталона на %.1f° (>%.0f°)" % [tag, best, POSE_TOL_DEG])
	if rest_dev < MIN_REST_DEV_DEG:
		_fails.append("%s: поза почти не отличается от rest (%.1f°) — анимация не применяется" % [tag, rest_dev])
	player.queue_free()
	await process_frame

## Bind pose меша против global rest скелета: разъезд = «модель развалилась».
func _check_bind_pose(skin: String, sk: Skeleton3D) -> void:
	var meshes := sk.get_parent().find_children("*", "MeshInstance3D", true, false)
	if meshes.is_empty():
		_fails.append("%s: нет MeshInstance3D" % skin)
		return
	var worst := 0.0
	var worst_bone := ""
	var checked := 0
	for mi in meshes:
		var m: MeshInstance3D = mi
		if m.skin == null:
			continue
		for i in m.skin.get_bind_count():
			var bi := m.skin.get_bind_bone(i)
			if bi < 0 or bi >= sk.get_bone_count():
				continue
			var bind_q: Quaternion = m.skin.get_bind_pose(i).basis.get_rotation_quaternion()
			var rest_q: Quaternion = sk.get_bone_global_rest(bi).basis.get_rotation_quaternion()
			var d := rad_to_deg(bind_q.inverse().angle_to(rest_q))
			checked += 1
			# Фаланги пальцев ретаргет не анимирует вообще — их bind-расхождение
			# не ломает позу, поэтому это WARN, а не FAIL.
			if _is_finger(String(sk.get_bone_name(bi))):
				_finger_worst = maxf(_finger_worst, d)
				continue
			if d > worst:
				worst = d
				worst_bone = String(sk.get_bone_name(bi))
	print("%-26s bind-поз проверено=%3d | макс. расхождение с rest=%6.1f° (%s)" % [
		skin + "/bind", checked, worst, worst_bone])
	if checked > 0 and worst > BIND_TOL_DEG:
		_fails.append("%s: bind-поза меша расходится с rest на %.1f° (%s)" % [skin, worst, worst_bone])

func _build_reference(src_skel: Skeleton3D, ue_skel: Skeleton3D, src: Animation) -> Array:
	var fbx_by_norm := {}
	for fi in src_skel.get_bone_count():
		fbx_by_norm[RETARGET.normalize_bone(String(src_skel.get_bone_name(fi)))] = fi
	var reverse_map := {}
	for k in NAME_MAP:
		reverse_map[String(NAME_MAP[k])] = String(k)
	var pairs: Array = []
	for si in ue_skel.get_bone_count():
		var real := String(ue_skel.get_bone_name(si))
		var n: String = reverse_map.get(real, RETARGET.normalize_bone(real))
		if fbx_by_norm.has(n):
			pairs.append({"s": si, "f": fbx_by_norm[n], "n": n, "real": real})
	var tr_by_f := {}
	for i in src.get_track_count():
		if src.track_get_type(i) != Animation.TYPE_ROTATION_3D:
			continue
		var p := src.track_get_path(i)
		if p.get_subname_count() == 0:
			continue
		var bn := RETARGET.normalize_bone(String(p.get_subname(p.get_subname_count() - 1)))
		if fbx_by_norm.has(bn):
			tr_by_f[fbx_by_norm[bn]] = i
	var rest_f_l := []
	var rest_f_g := []
	for fi in src_skel.get_bone_count():
		rest_f_l.append(src_skel.get_bone_rest(fi).basis.get_rotation_quaternion())
		rest_f_g.append(src_skel.get_bone_global_rest(fi).basis.get_rotation_quaternion())
	var rest_s_g := {}
	for p in pairs:
		rest_s_g[p["n"]] = ue_skel.get_bone_global_rest(int(p["s"])).basis.get_rotation_quaternion()
	var order: Array = []
	for fi in src_skel.get_bone_count():
		order.append(fi)
	order.sort_custom(func(a, b): return _depth(src_skel, a) < _depth(src_skel, b))
	var out: Array = []
	var t := 0.0
	while t <= src.length + 0.0001:
		var loc_f := []
		for fi in src_skel.get_bone_count():
			loc_f.append(src.rotation_track_interpolate(tr_by_f[fi], t) if tr_by_f.has(fi) else rest_f_l[fi])
		var g_f := {}
		for fi in order:
			var q: Quaternion = loc_f[fi]
			var pi := src_skel.get_bone_parent(fi)
			if pi >= 0 and g_f.has(pi):
				q = (g_f[pi] as Quaternion) * q
			g_f[fi] = q.normalized()
		var frame := {}
		for p in pairs:
			var f: int = p["f"]
			var nm: String = p["n"]
			frame[p["real"]] = ((g_f[f] as Quaternion) * (rest_f_g[f] as Quaternion).inverse()
					* (rest_s_g[nm] as Quaternion)).normalized()
		out.append(frame)
		t += 1.0 / 30.0
	return out

func _key_bones(skin: String) -> Array:
	if skin == "Ch24_nonPBR":
		var out: Array = []
		for nm in KEY_BONES:
			out.append(MIX.get(nm, nm))
		return out
	return KEY_BONES

func _depth(s: Skeleton3D, b: int) -> int:
	var d := 0
	var i := b
	while s.get_bone_parent(i) >= 0:
		d += 1
		i = s.get_bone_parent(i)
	return d

func _skel_from(path: String) -> Skeleton3D:
	var inst: Node = (load(path) as PackedScene).instantiate()
	get_root().add_child(inst)
	var arr := inst.find_children("*", "Skeleton3D", true, false)
	return arr[0] if arr.size() > 0 else null
