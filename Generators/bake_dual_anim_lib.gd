extends SceneTree
## Бейк merged-библиотек анимаций: Mixamo-треки + UE-треки в одном клипе.
## Треки на несуществующие кости молчат → каждый скелет берёт свои.
## Вход: shared_animations.res (Mixamo), ual_casts_test.res (Mixamo).
## Выход: Graphics/AnimationsLocal/locomotion_dual.res, casts_dual.res.
## Запуск: -s res://Generators/bake_dual_anim_lib.gd

const RETARGET := preload("res://Generators/anim_retarget_lib.gd")
const SRC_LOCO := "res://Graphics/Animations/shared_animations.res"
const SRC_CASTS := "res://Graphics/Animations/ual_casts_test.res"
const OUT_DIR := "res://Graphics/AnimationsLocal/"
const OUT_LOCO := OUT_DIR + "locomotion_dual.res"
const OUT_CASTS := OUT_DIR + "casts_dual.res"
const CH24 := "res://Scenes/Skins/player_skin_Ch24_nonPBR.tscn"
const UE_SKIN := "res://Scenes/Skins/player_skin_knight_male.tscn"

## Mixamo → UE (22 пары). Ключ — нормализованное имя FBX-кости, значение — кость скина.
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

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	var src_skel := _skel_from(CH24)
	var ue_skel := _skel_from(UE_SKIN)
	if src_skel == null or ue_skel == null:
		print("BAKE FAIL: нет скелета (src=%s ue=%s)" % [src_skel != null, ue_skel != null])
		quit(1)
		return
	print("BAKE: src bones=%d ue bones=%d" % [src_skel.get_bone_count(), ue_skel.get_bone_count()])
	_bake(SRC_LOCO, OUT_LOCO, src_skel, ue_skel)
	_bake(SRC_CASTS, OUT_CASTS, src_skel, ue_skel)
	quit(0)

func _bake(src_path: String, out_path: String, src_skel: Skeleton3D, ue_skel: Skeleton3D) -> void:
	var lib: AnimationLibrary = load(src_path)
	if lib == null:
		print("BAKE FAIL: не загрузилась ", src_path)
		return
	var out := AnimationLibrary.new()
	var names := lib.get_animation_list()
	var ok := 0
	var fail := 0
	for nm in names:
		var orig: Animation = lib.get_animation(nm)
		if orig == null:
			continue
		var merged: Animation = orig.duplicate(true)
		var rt := RETARGET.retarget(orig, src_skel, ue_skel, "BAKE[%s]" % nm, NAME_MAP)
		if rt != null:
			_merge(merged, rt)
			ok += 1
		else:
			fail += 1
		out.add_animation(nm, merged)
	var err := ResourceSaver.save(out, out_path)
	print("BAKE %s -> %s: клипов %d (retarget ok=%d fail=%d) err=%d" % [
		src_path.get_file(), out_path.get_file(), names.size(), ok, fail, err])

## Копирует все треки из src в dst (dst уже содержит оригинальные треки).
func _merge(dst: Animation, src: Animation) -> void:
	for i in src.get_track_count():
		var t := src.track_get_type(i)
		var ni := dst.add_track(t)
		dst.track_set_path(ni, src.track_get_path(i))
		dst.track_set_interpolation_type(ni, src.track_get_interpolation_type(i))
		for k in src.track_get_key_count(i):
			dst.track_insert_key(ni, src.track_get_key_time(i, k), src.track_get_key_value(i, k))

func _skel_from(path: String) -> Skeleton3D:
	var ps: PackedScene = load(path)
	if ps == null:
		print("BAKE FAIL: не загрузилась сцена ", path)
		return null
	var inst: Node = ps.instantiate()
	root.add_child(inst)
	var arr := inst.find_children("*", "Skeleton3D", true, false)
	return arr[0] if arr.size() > 0 else null
