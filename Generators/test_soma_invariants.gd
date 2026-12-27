extends SceneTree
## Регресс-тест нейро-кастов (v2, 17.11.26 — после фикса конъюгации в ретаргете):
## 1) все клипы из NAMES на месте в shared_animations.res; каждый TASKS-клип
##    ретаргета покрыт (NAMES или SKIP_INVARIANTS — молчаливых пропусков нет);
## 2) ПОЗА СКИНА = ПОЗА ИСТОЧНИКА: FK-позиции кистей из треков совпадают с RAW
##    SOMA в кадрах 0/середина/конец (≤0.25 м) — главный гейт качества
##    (v1 проверял «t=0=rest», чем ЗАКРЕПЛЯЛ Т-позу-вспышку на старте каста);
## 3) hips t=0 = rest-локал (по построению: root0−root0=0) — регресс левитации;
## 4) бёдра в середине клипа не левитируют (|y − rest_y| ≤ 0.15).
## Запуск: --headless -s res://Generators/test_soma_invariants.gd

const NAMES := ["Cast_Enter", "Cast_Loop", "Cast_Shoot", "Cast_Shoot_L",
	"Cast_Exit", "Throw", "Cast_Push", "Cast_Push_L", "Run_Start"]
const RAW_DIR := {  # имя в библиотеке → каталог neuro_soma
	"Cast_Enter": "cast_enter", "Cast_Loop": "cast_loop", "Cast_Shoot": "cast_shoot",
	"Cast_Shoot_L": "cast_shoot_b", "Cast_Exit": "cast_exit", "Throw": "cast_push",
	"Cast_Push": "cast_push", "Cast_Push_L": "cast_push_l", "Run_Start": "run_start",
}
const LIB_PATH := "res://Graphics/Animations/shared_animations.res"
const SOMA_BASE := "res://Graphics/Animations/neuro_soma"
const TOL_HAND := 0.25   # м, расхождение кисти SKIN vs RAW
const TOL_HIPS := 0.15   # м, левитация бёдер
## Клипы из TASKS retarget_soma_anims.gd, которые НЕ входят в регресс-набор v2
## (пилоты/клипы вне набора — явно и с причиной, а не молчаливым пропуском).
const SKIP_INVARIANTS := {
	"Walk_Test": "пилот MotionBricks (BVH), игрой не используется",
	"Run_Test": "пилот MotionBricks (BVH), игрой не используется",
	"Run_Stop": "добавлен позже набора v2 (раунд 23д), в регресс-набор не входит",
}
const RETARGET_SCRIPT := "res://Generators/retarget_soma_anims.gd"
const SOMA = preload("res://Generators/soma_skeleton.gd")

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	# Покрытие: каждый клип TASKS ретаргета обязан быть в NAMES либо в
	# SKIP_INVARIANTS — иначе новый клип выпадет из регресса молча.
	var fails := 0
	var retarget = load(RETARGET_SCRIPT)
	if retarget == null:
		print("SOMA-INV FAIL: не загрузился ", RETARGET_SCRIPT)
		quit(1)
		return
	var tasks: Dictionary = retarget.get_script_constant_map().get("TASKS", {})
	if tasks.is_empty():
		print("SOMA-INV FAIL: в ", RETARGET_SCRIPT, " нет TASKS")
		quit(1)
		return
	for clip in tasks:
		if not (clip in NAMES) and not SKIP_INVARIANTS.has(clip):
			print("SOMA-INV FAIL: TASKS-клип %s не покрыт (NAMES или SKIP_INVARIANTS)" % clip)
			fails += 1
	var player = load("res://Scenes/player.tscn").instantiate()
	var skel = _find_skeleton(player)
	if skel == null:
		print("SOMA-INV FAIL: нет Skeleton3D в player.tscn")
		quit(1)
		return
	var rest_local: Dictionary = {}
	var parent_name: Dictionary = {}
	for i in skel.get_bone_count():
		var bn: String = skel.get_bone_name(i).replace("mixamorig1_", "mixamorig_")
		rest_local[bn] = skel.get_bone_rest(i)
		var pi: int = skel.get_bone_parent(i)
		parent_name[bn] = skel.get_bone_name(pi).replace("mixamorig1_", "mixamorig_") if pi >= 0 else ""
	player.free()

	var lib = load(LIB_PATH)
	if lib == null or not (lib is AnimationLibrary):
		print("SOMA-INV FAIL: нет библиотеки")
		quit(1)
		return

	for n in NAMES:
		if not lib.has_animation(n):
			print("SOMA-INV FAIL: нет клипа ", n)
			fails += 1
			continue
		var a: Animation = lib.get_animation(n)
		var rf := FileAccess.open("%s/%s/root_positions.f32" % [SOMA_BASE, RAW_DIR[n]], FileAccess.READ)
		var ff := FileAccess.open("%s/%s/local_rotations_xyzw.f32" % [SOMA_BASE, RAW_DIR[n]], FileAccess.READ)
		if rf == null or ff == null:
			print("SOMA-INV FAIL %s: нет raw .f32" % n)
			fails += 1
			continue
		var roots: PackedFloat32Array = rf.get_buffer(rf.get_length()).to_float32_array()
		var rots: PackedFloat32Array = ff.get_buffer(ff.get_length()).to_float32_array()
		rf.close()
		ff.close()
		var frames := rots.size() / (SOMA.NAMES.size() * 4)

		# Гейт 1: поза скина = поза источника (кисти, 3 контрольных кадра).
		var worst_d := 0.0
		var worst_at := ""
		for frac in [0.0, 0.5, 0.99]:
			var k := mini(int(frames * frac), frames - 1)
			# Хвост Cast_Loop — кроссфейд шва на позу кадра 0 (фикс 43°): там
			# эталон = кадр 0, а не unfaded raw (иначе ложный провал).
			var ref_frame := 0 if (n == "Cast_Loop" and frac > 0.9) else k
			var g: Dictionary = {}
			SOMA.fk(roots, rots, ref_frame, g)
			var t: float = minf(k / 30.0, a.length - 0.001)
			var gs: Dictionary = {}
			_skin_fk(a, rest_local, parent_name, t, gs)
			for side in ["LeftHand", "RightHand"]:
				var target: String = "mixamorig_" + side
				if not gs.has(target):
					continue
				# Q23 (20.11.26): сравнение в КОРНЕ-ОТНОСИТЕЛЬНОМ пространстве.
				# Переходные клипы локомоции (Run_Start) путешествуют вперёд
				# (~5 м) — RAW-глобал кисти уезжает, скин-FK (только ротации,
				# позиции из rest) стоит на месте; для кастов-на-месте разница
				# была нулевой, поэтому баг не всплывал. Инвариант позы не должен
				# штрафовать перенос корня — вычитаем бёдра с обеих сторон.
				var d: float = (g[side].origin - g["Hips"].origin) \
						.distance_to(gs[target].origin - gs["mixamorig_Hips"].origin)
				if d > worst_d:
					worst_d = d
					worst_at = "t%.2f %s" % [t, side]
		# Гейт 2: hips t=0 = rest-локал; Гейт 3: нет левитации в середине.
		var hips_ok := true
		var hips_y_mid := 0.0
		var rest_hips_y: float = rest_local["mixamorig_Hips"].origin.y
		for t_i in a.get_track_count():
			if a.track_get_type(t_i) != Animation.TYPE_POSITION_3D:
				continue
			var bone := str(a.track_get_path(t_i)).get_slice(":", 1)
			if bone != "mixamorig_Hips":
				continue
			var p0: Vector3 = a.position_track_interpolate(t_i, 0.0)
			hips_y_mid = a.position_track_interpolate(t_i, a.length * 0.5).y
			if p0.distance_to(rest_local["mixamorig_Hips"].origin) > 0.01:
				print("SOMA-INV FAIL %s: hips t=0 %s != rest %s" % [n, p0, rest_local["mixamorig_Hips"].origin])
				hips_ok = false
			if absf(hips_y_mid - rest_hips_y) > TOL_HIPS:
				print("SOMA-INV FAIL %s: бёдра левитируют: y=%.2f при rest %.2f" % [n, hips_y_mid, rest_hips_y])
				hips_ok = false
		if worst_d > TOL_HAND or not hips_ok:
			fails += 1
			print("SOMA-INV FAIL %s: кисти SKIN≠RAW (макс %.2f м в %s)" % [n, worst_d, worst_at])
		else:
			print("SOMA-INV OK %s: кисти SKIN≈RAW (макс %.2f м), бёдра mid y=%.2f (rest %.2f)" % [n, worst_d, hips_y_mid, rest_hips_y])

	if fails > 0:
		print("SOMA-INV: %d провалов" % fails)
		quit(1)
		return
	print("SOMA-INV: ALL PASS")
	quit(0)

## FK скина в момент t: локальные кватернионы из треков анимации (фолбэк rest).
func _skin_fk(anim: Animation, rest_local: Dictionary, parent_name: Dictionary, t: float, g: Dictionary) -> void:
	var locals: Dictionary = {}
	for bn in rest_local:
		locals[bn] = rest_local[bn]
	for t_i in anim.get_track_count():
		if anim.track_get_type(t_i) != Animation.TYPE_ROTATION_3D:
			continue
		var bn := str(anim.track_get_path(t_i)).get_slice(":", 1)
		if locals.has(bn):
			var q: Quaternion = anim.rotation_track_interpolate(t_i, t)
			locals[bn].basis = Basis(q)
	for bn in locals:  # порядок словаря = порядок костей скелета (родитель раньше)
		var pn: String = parent_name[bn]
		g[bn] = g[pn] * locals[bn] if pn != "" and g.has(pn) else locals[bn]

static func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node
	for c in node.get_children():
		var r = _find_skeleton(c)
		if r:
			return r
	return null
