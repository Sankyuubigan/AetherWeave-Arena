extends SceneTree
## Гейт анимаций скина: локомоция + касты реально двигают кости скелета.
##
## Зачем: merged-библиотеки (locomotion_dual.res / casts_dual.res) содержат
## треки ДВУХ ригов — Mixamo (`mixamorig_*`) и UE (`pelvis`, `thigh_l`, ...).
## Несовпавший трек молча игнорируется, поэтому «клип есть» ≠ «клип играет».
## Этот зонд ловит именно такой случай: берёт скин, проигрывает клипы и меряет
## максимальный угол поворота костей за клип.
##
## Запуск:
##   -s res://Generators/probe_skin_anim.gd -- <skin_id> [clip]
##   skin_id — id из Data/skins.json (по умолчанию knight_male).
##   Кости определяются по скелету: если есть `thigh_l` — UE-риг, иначе Mixamo.
## Код выхода 0 = PASS, 2 = FAIL (кость не двигается), 1 = ресурс не найден.

const DUAL_LOCO := "res://Graphics/AnimationsLocal/locomotion_dual.res"
const DUAL_CASTS := "res://Graphics/AnimationsLocal/casts_dual.res"
const SKIN_SCENE := "res://Scenes/Skins/player_skin_%s.tscn"

const UE_BONES := ["thigh_l", "hand_l", "spine_01"]
const MIXAMO_BONES := ["mixamorig_LeftUpLeg", "mixamorig_LeftHand", "mixamorig_Spine1"]
const CAST_CLIPS := ["Cast_Enter", "Cast_Loop", "Cast_Exit"]

var _skin_id := "knight_male"
var _loco_clip := "Run"

func _init() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		_skin_id = args[0]
	if args.size() > 1:
		_loco_clip = args[1]
	call_deferred("_run")

func _run() -> void:
	var skin_path := SKIN_SCENE % _skin_id
	if not ResourceLoader.exists(skin_path):
		print("FAIL: нет сцены скина ", skin_path)
		quit(1)
		return
	var wrapper := Node3D.new()
	wrapper.name = "ProbeRoot"
	get_root().add_child(wrapper)
	var model: Node = (load(skin_path) as PackedScene).instantiate()
	model.name = "PlayerModel"
	wrapper.add_child(model)
	var skels := model.find_children("*", "Skeleton3D", true, false)
	if skels.is_empty():
		print("FAIL: в скине нет Skeleton3D")
		quit(1)
		return
	var sk: Skeleton3D = skels[0]
	var bones: Array = UE_BONES if sk.find_bone("thigh_l") >= 0 else MIXAMO_BONES
	print("скин %s: кости=%d риг=%s" % [
		_skin_id, sk.get_bone_count(), "UE" if bones == UE_BONES else "Mixamo"])

	var ap := AnimationPlayer.new()
	ap.name = "ProbePlayer"
	wrapper.add_child(ap)
	ap.root_node = NodePath("../PlayerModel")

	var bad := 0
	bad += await _check(ap, sk, DUAL_LOCO, [_loco_clip], bones)
	bad += await _check(ap, sk, DUAL_CASTS, CAST_CLIPS, bones)
	print("PROBE %s: %s (bad=%d)" % [_skin_id, "PASS" if bad == 0 else "FAIL", bad])
	quit(0 if bad == 0 else 2)

## Проигрывает клипы из библиотеки и возвращает число провалов.
func _check(ap: AnimationPlayer, sk: Skeleton3D, lib_path: String,
		clips: Array, bones: Array) -> int:
	if not ResourceLoader.exists(lib_path):
		print("  FAIL: нет библиотеки ", lib_path)
		return 1
	var lib = load(lib_path)
	if lib == null or not (lib is AnimationLibrary):
		print("  FAIL: ", lib_path, " не AnimationLibrary")
		return 1
	if ap.has_animation_library(""):
		ap.remove_animation_library("")
	ap.add_animation_library("", lib)
	var bad := 0
	for clip in clips:
		var anim: Animation = lib.get_animation(clip)
		if anim == null:
			print("  FAIL: нет клипа ", clip, " в ", lib_path.get_file())
			bad += 1
			continue
		ap.play(clip)
		var first := {}
		var mx := {}
		for b in bones:
			first[b] = sk.get_bone_pose_rotation(sk.find_bone(b))
			mx[b] = 0.0
		for step in 16:
			for f in 4:
				await process_frame
			for b in bones:
				var q: Quaternion = sk.get_bone_pose_rotation(sk.find_bone(b))
				mx[b] = maxf(mx[b], rad_to_deg(2.0 * acos(clampf(absf(q.dot(first[b])), 0.0, 1.0))))
		var line := ""
		var moved := false
		for b in bones:
			line += "%s=%.1f° " % [b, mx[b]]
			if mx[b] > 1.0:
				moved = true
		print("  %-11s %s-> %s" % [clip, line, "OK" if moved else "FAIL"])
		if not moved:
			bad += 1
	return bad
