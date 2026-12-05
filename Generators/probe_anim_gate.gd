extends SceneTree
## ГЕЙТ t_0057 — анимации на РЕАЛЬНОМ игровом пути (player.tscn + set_skin +
## AnimationTree), offline и host-спавн, плюс регрессия старых скинов.
##
## ЭТАЛОН — НЕЗАВИСИМЫЙ: нативная Mixamo-библиотека (shared_animations.res) на
## риге Ch24 ВНУТРИ реального player.tscn (тот же GraphicsWrapper.rotation.y=PI,
## тот же AnimationPlayer.root_node, те же модификаторы). Это картинка, которую
## видит игрок на заведомо рабочем скине. Никакого ретаргета в эталоне нет —
## иначе гейт проверял бы сам себя.
##
## ТЕСТ — реальный путь: CharacterStore.begin_menu_flow + active_skin_id →
## player.tscn → PlayerController._ready → PlayerBuilder.set_skin →
## AnimationPlayer (dual-библиотека) → AnimationTree → Skeleton3D.
##
## МЕТРИКА — МИРОВЫЕ направления 16 сегментов скелета по времени клипа
## (поза, а не «кость повернулась»), плюс:
##   * unresolved-треки dual-библиотеки на скелете скина;
##   * отход позы от rest (доказывает, что анимация вообще применяется);
##   * bind-поза меша против global rest (скиннинг не разъехался).
##
## Запуск: --headless -s res://Generators/probe_anim_gate.gd
## Код выхода 0 = PASS, 1 = FAIL.

const SRC_LOCO := "res://Graphics/Animations/shared_animations.res"
const DUAL_LOCO := "res://Graphics/AnimationsLocal/locomotion_dual.res"
const PLAYER := "res://Scenes/player.tscn"
const REF_SKIN := "Ch24_nonPBR"
## Шагов на клип (мировые направления снимаются равномерно по длине клипа).
const STEPS := 16
## Порог «сломанной позы» из ТЗ: средняя ошибка направления по 16 сегментам.
const AVG_TOL_DEG := 20.0
## Грубый порог вывернутости: до фикса t_0057 худший сегмент давал 133.7°.
const WORST_TOL_DEG := 75.0
## Минимальный отход от rest — иначе анимация не применяется вообще.
const REST_MIN_DEG := 5.0
## Порог разъезда bind-позы меша и global rest скелета.
const BIND_TOL_DEG := 45.0

const SKINS := ["Ch24_nonPBR", "Ch45_nonPBR", "knight_male", "knight_female",
	"noble_male", "noble_female", "wizard_male", "wizard_female"]
const CLIPS := ["Idle", "Run"]
const MODES := ["offline", "host"]

## [кость A (UE), кость B (UE), кость A (Mixamo), кость B (Mixamo)]
const SEGMENTS := [
	["pelvis", "spine_01", "mixamorig_Hips", "mixamorig_Spine"],
	["spine_01", "spine_02", "mixamorig_Spine", "mixamorig_Spine1"],
	["spine_03", "neck_01", "mixamorig_Spine2", "mixamorig_Neck"],
	["neck_01", "Head", "mixamorig_Neck", "mixamorig_Head"],
	["clavicle_l", "upperarm_l", "mixamorig_LeftShoulder", "mixamorig_LeftArm"],
	["upperarm_l", "lowerarm_l", "mixamorig_LeftArm", "mixamorig_LeftForeArm"],
	["lowerarm_l", "hand_l", "mixamorig_LeftForeArm", "mixamorig_LeftHand"],
	["clavicle_r", "upperarm_r", "mixamorig_RightShoulder", "mixamorig_RightArm"],
	["upperarm_r", "lowerarm_r", "mixamorig_RightArm", "mixamorig_RightForeArm"],
	["lowerarm_r", "hand_r", "mixamorig_RightForeArm", "mixamorig_RightHand"],
	["thigh_l", "calf_l", "mixamorig_LeftUpLeg", "mixamorig_LeftLeg"],
	["calf_l", "foot_l", "mixamorig_LeftLeg", "mixamorig_LeftFoot"],
	["foot_l", "ball_l", "mixamorig_LeftFoot", "mixamorig_LeftToeBase"],
	["thigh_r", "calf_r", "mixamorig_RightUpLeg", "mixamorig_RightLeg"],
	["calf_r", "foot_r", "mixamorig_RightLeg", "mixamorig_RightFoot"],
	["foot_r", "ball_r", "mixamorig_RightFoot", "mixamorig_RightToeBase"],
]

var _refs := {}                    # clip -> Array[Array[Vector3]] (кадры эталона)
var _fails: Array[String] = []

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	print("=== ГЕЙТ t_0057 v3: мировая поза vs нативная Mixamo на Ch24 (реальный player.tscn) ===")
	await _build_reference()
	print("%-16s %-6s %-8s %8s %8s %6s %7s  %s" % [
		"скин", "клип", "режим", "средн", "худш", "unres", "vs rest", "вердикт"])
	for skin in SKINS:
		for clip in CLIPS:
			for mode in MODES:
				await _check_pose(skin, clip, mode)
	print("\n================ ИТОГ ГЕЙТА ================")
	if _fails.is_empty():
		print("PASS: все проверки пройдены")
		quit(0)
	else:
		print("FAIL (%d):" % _fails.size())
		for f in _fails:
			print("  - ", f)
		quit(1)

## ── ЭТАЛОН: Ch24 в реальном player.tscn, нативная библиотека, дерево выключено ──
func _build_reference() -> void:
	var ref_player := await _spawn(REF_SKIN, "offline")
	var ap: AnimationPlayer = _first(ref_player, "AnimationPlayer")
	var sk: Skeleton3D = _first(ref_player, "Skeleton3D")
	var tree: AnimationTree = _first(ref_player, "AnimationTree")
	tree.active = false
	ap.stop()
	ap.remove_animation_library("")
	ap.add_animation_library("", load(SRC_LOCO))
	print("эталон: скин=%s скелет.node=%s" % [REF_SKIN, sk.transform])
	for clip in CLIPS:
		var src: Animation = (load(SRC_LOCO) as AnimationLibrary).get_animation(clip)
		ap.play(clip)
		var frames: Array = []
		for i in STEPS:
			ap.seek(src.length * float(i) / float(STEPS), true)
			sk.force_update_all_bone_transforms()
			frames.append(_dirs(sk))
		_refs[clip] = frames
	ref_player.queue_free()
	await process_frame
	if _refs.is_empty():
		_fails.append("эталон не построен — сравнивать не с чем")

## ── ТЕСТ: один скин/клип/режим через реальный путь ──
func _check_pose(skin: String, clip: String, mode: String) -> void:
	var tag := "%s/%s/%s" % [skin, clip, mode]
	var player := await _spawn(skin, mode)
	if player == null:
		_fails.append("%s: игрок не заспавнился" % tag)
		return
	var tree: AnimationTree = _first(player, "AnimationTree")
	var sk: Skeleton3D = _first(player, "Skeleton3D")
	var lib: AnimationLibrary = _first(player, "AnimationPlayer").get_animation_library("")
	if tree == null or sk == null or lib == null:
		_fails.append("%s: нет AnimationTree/Skeleton3D/библиотеки — скин не применился" % tag)
		player.queue_free()
		await process_frame
		return
	if not _rig_ok(skin, sk):
		_fails.append("%s: скин не применился (в скелете нет костей пака)" % tag)
		player.queue_free()
		await process_frame
		return
	if mode == "offline":
		_check_bind_pose(skin, sk)
	var unres := _unresolved(lib, sk)
	var src: Animation = lib.get_animation(clip)
	if src == null:
		_fails.append("%s: в библиотеке нет клипа" % tag)
		player.queue_free()
		await process_frame
		return
	# Rest-позы ключевых костей (skeleton-space) — база для «анимация применяется».
	var rest := {}
	for si in sk.get_bone_count():
		rest[si] = sk.get_bone_global_rest(si).basis.get_rotation_quaternion()

	var pb = tree.get("parameters/playback")
	pb.start(clip)
	var acc := 0.0
	var worst := 0.0
	var worst_seg := ""
	var n := 0
	var rest_dev := 0.0
	for i in STEPS:
		tree.advance(src.length / float(STEPS))
		sk.force_update_all_bone_transforms()
		var d := _dirs(sk)
		var ref: Array = _refs[clip][i]
		for si in SEGMENTS.size():
			var ang := rad_to_deg((d[si] as Vector3).angle_to(ref[si] as Vector3))
			acc += ang
			n += 1
			if ang > worst:
				worst = ang
				worst_seg = "%s->%s" % [SEGMENTS[si][0], SEGMENTS[si][1]]
		for si in sk.get_bone_count():
			if rest.has(si):
				var dev := rad_to_deg(sk.get_bone_global_pose(si).basis.get_rotation_quaternion()
						.angle_to(rest[si]))
				rest_dev = maxf(rest_dev, dev)
	var avg := acc / maxf(float(n), 1.0)
	var mark := "OK"
	if avg > AVG_TOL_DEG:
		mark = "FAIL"
		_fails.append("%s: средняя ошибка позы %.1f° (>%.0f°)" % [tag, avg, AVG_TOL_DEG])
	elif worst > WORST_TOL_DEG:
		mark = "FAIL"
		_fails.append("%s: сегмент %s вывернут на %.1f° (>%.0f°)" % [tag, worst_seg, worst, WORST_TOL_DEG])
	elif rest_dev < REST_MIN_DEG:
		mark = "FAIL"
		_fails.append("%s: поза почти равна rest (%.1f°) — анимация не применяется" % [tag, rest_dev])
	print("%-16s %-6s %-8s %7.1f° %7.1f° %6d %6.1f°  %s" % [
		skin, clip, mode, avg, worst, unres, rest_dev, mark])
	if unres > 0:
		var names := []
		for b in _unresolved_names(lib, sk):
			names.append(b)
		print("    unresolved (%d): %s" % [names.size(), ", ".join(names)])
	player.queue_free()
	await process_frame

## Bind-поза мешей против global rest: разъезд = «модель развалилась»/кривой скиннинг.
## Меряется на УЖЕ заспавненном игроке с нужным скином (не на дефолтном Ch24).
func _check_bind_pose(skin: String, sk: Skeleton3D) -> void:
	var worst := 0.0
	var worst_bone := ""
	var checked := 0
	for mi in sk.get_parent().find_children("*", "MeshInstance3D", true, false):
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
			# Фаланги пальцев ретаргет не анимирует — их расхождение позу не ломает.
			if _is_finger(String(sk.get_bone_name(bi))):
				continue
			if d > worst:
				worst = d
				worst_bone = String(sk.get_bone_name(bi))
	print("  bind-поза %-14s проверено=%3d макс. расхождение с rest = %6.1f° (%s)" % [
		skin, checked, worst, worst_bone])
	if checked > 0 and worst > BIND_TOL_DEG:
		_fails.append("%s: bind-поза расходится с rest на %.1f° (%s)" % [skin, worst, worst_bone])

## Реальный путь спавна. host = PlayerSpawner: имя Player_<id>, local_control ДО
## add_child (иначе _ready успеет собрать игрока без флага).
func _spawn(skin: String, mode: String) -> Node:
	var store := get_root().get_node_or_null("CharacterStore")
	if store == null:
		_fails.append("нет автолоада CharacterStore — путь не воспроизводим")
		return null
	store.call("begin_menu_flow")
	store.set("active_skin_id", skin)
	var player: Node = (load(PLAYER) as PackedScene).instantiate()
	if mode == "host":
		player.name = "Player_1"
		player.set("local_control", true)
	get_root().add_child(player)
	for i in 4:
		await process_frame
	return player

## Все ли кости пака на месте (Ch24/Ch45 живут на Mixamo-именах).
func _rig_ok(skin: String, sk: Skeleton3D) -> bool:
	if skin.begins_with("Ch"):
		return sk.find_bone("mixamorig_Hips") >= 0
	return sk.find_bone("pelvis") >= 0 and sk.find_bone("clavicle_l") >= 0

func _unresolved(lib: AnimationLibrary, sk: Skeleton3D) -> int:
	return _unresolved_names(lib, sk).size()

func _unresolved_names(lib: AnimationLibrary, sk: Skeleton3D) -> Array:
	var bad := {}
	for clip in lib.get_animation_list():
		var a: Animation = lib.get_animation(clip)
		for i in a.get_track_count():
			var bone := String(a.track_get_path(i)).get_slice(":", 1)
			if bone.is_empty() or sk.find_bone(bone) >= 0:
				continue
			bad[bone] = true
	var out: Array = bad.keys()
	out.sort()
	return out

## Мировые направления 16 сегментов скелета (нормированные).
func _dirs(sk: Skeleton3D) -> Array:
	var out: Array = []
	for seg in SEGMENTS:
		var ia := sk.find_bone(seg[0])
		var ib := sk.find_bone(seg[1])
		if ia < 0:
			ia = sk.find_bone(seg[2])
		if ib < 0:
			ib = sk.find_bone(seg[3])
		if ia < 0 or ib < 0:
			out.append(Vector3.ZERO)
			continue
		var ga := sk.global_transform * sk.get_bone_global_pose(ia)
		var gb := sk.global_transform * sk.get_bone_global_pose(ib)
		var v := gb.origin - ga.origin
		out.append(v.normalized() if v.length() > 1e-6 else Vector3.ZERO)
	return out

func _is_finger(n: String) -> bool:
	var low := n.to_lower()
	for f in ["thumb", "index", "middle", "ring", "pinky"]:
		if low.contains(f):
			return true
	return false

func _first(n: Node, cls: String) -> Node:
	var arr := n.find_children("*", cls, true, false)
	return arr[0] if arr.size() > 0 else null
