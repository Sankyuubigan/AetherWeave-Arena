extends SceneTree
## Стволы для деревьев A / B / E (pine_tree_01_v4_cone_a, _v4_cone_b, _v2_foliage_b).
##
## КОРЕНЬ (доказан зондами Generators/probe_pine_trunk.gd, отчёт задачи t_0051):
##  1) В исходном фотоскане pine_tree_01_4k_baked.gltf стволы НЕ отсканированы:
##     поверхности trunk_a / trunk_b / trunk_c — узкие полоски (64 / 6 / 4 треугольника),
##     а bark начинается только с y≈4.66 м. Геометрии ствола ниже кроны в ассете физически нет,
##     поэтому никакая правка обрезки ствол не создаёт — его надо ДОСТРОИТЬ.
##  2) Generators/build_tree_prop.py trim_tree() считал радиус от МИРОВОГО НУЛЯ, а не от оси
##     дерева (исправлено в Q22-FIX).
##
## Что делает скрипт (детерминированно, источник — импортированный .scn, не предыдущий .res):
##  а) берёт узел pine_tree_01_b_LOD0_001 (все варианты A/B/E собраны из него);
##  б) ось/rmax/ymax — ровно как в build_tree_prop.py: ось = среднее всех вершин,
##     ymax = max y, rmax = max r по вершинам выше 0.2*ymax;
##  в) обрезает скан конус-конвертом 1:1 как trim_tree() (профиль (1-y/ymax)^1.3,
##     TOL 0.15, у оси r<0.35 — всегда остаётся, ниже y0 лимит min(prof,1.2));
##     для v2-варианта (E) обрезки НЕТ — он собирался с TREE_CONE=0;
##  г) ДОСТРАИВАЕТ ствол телом вращения по измеренному профилю радиуса полоски trunk_b
##     (16 сегментов, 10 колец, y=0..10.5 м) и ставит его ВМЕСТО вырожденной trunk_b;
##     материал — плоский коричневый, как у одобренного ствола ели C
##     (spruce_mtree_mesh_0.res: albedo 0.566/0.485/0.41, roughness 0.9).
##
## Режимы (по умолчанию — in-bounds, только owned_paths воркера):
##   (без флагов)  меши -> res://Scenes/Props/pine_tree_01/*_mesh_1.res,
##                 затем 3 prop-сцены -> res://Scenes/Props/pine_tree_01/<имя>.tscn
##                 (копии исходных prop-сцен с подменённым мешем скана).
##   --dry         ничего не пишет, печатает числа ДО/ПОСЛЕ по каждой поверхности.
##   --to-graphics ПЕРЕДАЧА ЛИДУ: перезаписывает 3 файла *_mesh_1.res в
##                 Graphics/Environment/Props/pine_tree_01/ — это junction на ГЛАВНЫЙ проект
##                 владельца, вне owned_paths воркера. Воркер этот режим не запускает.
##
## Запуск (headless; _console.exe виснет — использовать обычный exe):
##   cd /d D:\Programs\Godot\Godot_v4.8-beta3
##   Godot_v4.8-beta3_win64.exe --headless --path <корень проекта> -s res://Generators/build_pine_trunk_props.gd [-- --dry|--to-graphics]
## Повторный запуск безопасен (идемпотентен: источник — всегда .scn).

const SCN := "res://.godot/imported/pine_tree_01_4k_baked.gltf-13683c024f75b68e6ca2dbdee116181d.scn"
const TREE_NODE := "pine_tree_01_b_LOD0_001"

## Исходные prop-сцены (только чтение — junction на главный проект).
const SRC_PROP_DIR := "res://Graphics/Environment/Props/pine_tree_01"

## Варианты: имя prop-сцены, нужна ли конус-обрезка (как TREE_CONE при сборке), имя меша.
const VARIANTS := [
	{"name": "pine_tree_01_v4_cone_a", "trim": true, "mesh": "pine_tree_01_v4_cone_mesh_1.res"},
	{"name": "pine_tree_01_v4_cone_b", "trim": true, "mesh": "pine_tree_01_v4_cone_mesh_1.res"},
	{"name": "pine_tree_01_v2_foliage_b", "trim": false, "mesh": "pine_tree_01_v2_foliage_mesh_1.res"},
]

## Выход в owned_paths воркера (Scenes/**).
const OUT_DIR := "res://Scenes/Props/pine_tree_01"

# --- конус обрезки: 1:1 константы build_tree_prop.py ---
const CONE_Y0_FRAC := 0.08
const CONE_POWER := 1.3
const CONE_TOL := 0.15
const TRUNK_R := 0.35

# --- достройка ствола: кольца (y, радиус) по измеренному профилю полоски trunk_b ---
const TRUNK_Y := [0.0, 0.25, 0.6, 1.2, 2.0, 3.0, 4.5, 6.0, 8.0, 10.5]
const TRUNK_RAD := [0.34, 0.28, 0.26, 0.25, 0.24, 0.23, 0.22, 0.20, 0.17, 0.13]
const TRUNK_SEG := 16

func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var dry := args.has("--dry")
	var to_graphics := args.has("--to-graphics")

	var src := _load_source()
	if src == null:
		quit(1)
		return
	var mesh: ArrayMesh = src.mesh
	print("[GEN] источник: ", SCN, " узел=", TREE_NODE, " surfaces=", mesh.get_surface_count())
	_dump(mesh, "ДО")

	# ось/rmax/ymax — как в build_tree_prop.py (axis_xz + build_cone)
	var fit := _fit_cone(mesh)
	var ax: float = fit[0]
	var az: float = fit[1]
	var rmax: float = fit[2]
	var ymax: float = fit[3]
	print("[GEN] ось (среднее вершин)=(%.3f, %.3f) rmax=%.3f ymax=%.3f y0=%.3f" % [
		ax, az, rmax, ymax, ymax * CONE_Y0_FRAC])
	# ось СТВОЛА — круговая аппроксимация вершин полоски trunk_b (они лежат на
	# поверхности ствола). Среднее всех вершин смещено кроной на ~0.24 м, для
	# достройки ствола не годится (стык со скан-полоской разъехался бы).
	var tfit := _fit_trunk_axis(mesh)
	var tax: float = tfit[0]
	var taz: float = tfit[1]
	print("[GEN] ось ствола (круговая аппроксимация trunk_b)=(%.3f, %.3f) R=%.3f" % [
		tax, taz, tfit[2]])
	var wind := _winding_sign(mesh)
	print("[GEN] знак обхода по нормалям скана: ", wind)

	# собрать уникальные меши (A и B делят один)
	var built := {}
	for v: Dictionary in VARIANTS:
		var key: String = v["mesh"]
		if built.has(key):
			continue
		var m := _build_fixed_mesh(mesh, ax, az, rmax, ymax, wind, v["trim"], tax, taz)
		if m == null:
			quit(1)
			return
		built[key] = m
		print("[GEN] собран ", key, " (trim=", v["trim"], ")")

	if dry:
		print("[GEN] режим --dry: файлы НЕ сохраняются")
		quit(0)
		return

	if to_graphics:
		# ПЕРЕДАЧА ЛИДУ: запись в главный проект владельца (вне owned_paths воркера).
		for v: Dictionary in VARIANTS:
			var p: String = SRC_PROP_DIR + "/" + v["name"] + "_mesh_1.res"
			print("[GEN] save ", p, " err=", ResourceSaver.save(built[v["mesh"]], p))
		quit(0)
		return

	# --- in-bounds режим: меши и prop-сцены только в owned_paths (Scenes/**) ---
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	for key: String in built:
		var p: String = OUT_DIR + "/" + key
		var err := ResourceSaver.save(built[key], p)
		# ResourceSaver.save НЕ проставляет resource_path сам — без take_over_path
		# pack() вкомпывает меш в .tscn (получалось 281 КБ вместо 3 КБ).
		built[key].take_over_path(p)
		print("[GEN] save ", p, " err=", err, " resource_path=", built[key].resource_path)
		if err != OK:
			print("[GEN] ОШИБКА сохранения меша")
			quit(1)
			return

	for v: Dictionary in VARIANTS:
		var n: String = v["name"]
		var src_path: String = SRC_PROP_DIR + "/" + n + ".tscn"
		var ps: PackedScene = load(src_path)
		if ps == null:
			print("[GEN] ОШИБКА: не загрузилась сцена ", src_path)
			quit(1)
			return
		var inst: Node = ps.instantiate()
		var swapped := 0
		for mi: MeshInstance3D in _mesh_instances(inst):
			if mi.mesh != null and mi.mesh.resource_path.ends_with("_mesh_1.res"):
				mi.mesh = built[v["mesh"]]
				swapped += 1
		if swapped != 1:
			print("[GEN] ОШИБКА: в ", src_path, " подменено ", swapped, " мешей (ожидался 1)")
			inst.free()
			quit(1)
			return
		_set_owners(inst, inst)
		var packed := PackedScene.new()
		var perr := packed.pack(inst)
		if perr != OK:
			print("[GEN] ОШИБКА pack err=", perr, " для ", src_path)
			inst.free()
			quit(1)
			return
		var out_path: String = OUT_DIR + "/" + n + ".tscn"
		var serr := ResourceSaver.save(packed, out_path)
		print("[GEN] save ", out_path, " err=", serr)
		inst.free()
	quit(0)

## Загрузка исходного узла скана.
func _load_source() -> MeshInstance3D:
	var ps: PackedScene = load(SCN)
	if ps == null:
		print("[GEN] НЕ загрузился ", SCN)
		return null
	var inst: Node = ps.instantiate()
	root.add_child(inst)
	for c in inst.get_children():
		if c is MeshInstance3D and (c as MeshInstance3D).name == TREE_NODE:
			return c as MeshInstance3D
	print("[GEN] узел ", TREE_NODE, " не найден")
	return null

## Ось/rmax/ymax ровно как в build_tree_prop.py: axis_xz(pts) + build_cone(pts).
func _fit_cone(mesh: ArrayMesh) -> Array:
	var sx := 0.0
	var sz := 0.0
	var n := 0
	var ymax := -1e9
	for s in mesh.get_surface_count():
		var arr := mesh.surface_get_arrays(s)
		if arr.size() == 0 or arr[Mesh.ARRAY_VERTEX] == null:
			continue
		for v in arr[Mesh.ARRAY_VERTEX] as PackedVector3Array:
			sx += v.x
			sz += v.z
			n += 1
			ymax = maxf(ymax, v.y)
	var ax := sx / float(n)
	var az := sz / float(n)
	var rmax := 0.0
	for s in mesh.get_surface_count():
		var arr := mesh.surface_get_arrays(s)
		if arr.size() == 0 or arr[Mesh.ARRAY_VERTEX] == null:
			continue
		for v in arr[Mesh.ARRAY_VERTEX] as PackedVector3Array:
			if v.y < ymax * 0.2:
				continue
			rmax = maxf(rmax, sqrt(pow(v.x - ax, 2) + pow(v.z - az, 2)))
	return [ax, az, rmax, ymax]

## Сборка исправленного меша: (опц.) конус-обрезка скана + достроенный ствол вместо trunk_b.
## Ось ствола: алгебраическая аппроксимация окружности по вершинам полоски trunk_b
## (surface 1). Возвращает [cx, cz, R].
func _fit_trunk_axis(mesh: ArrayMesh) -> Array:
	var arr := mesh.surface_get_arrays(1)
	var vs := arr[Mesh.ARRAY_VERTEX] as PackedVector3Array
	var n := float(vs.size())
	var sx := 0.0
	var sz := 0.0
	var sxx := 0.0
	var szz := 0.0
	var sxz := 0.0
	var sx3 := 0.0
	var sz3 := 0.0
	var sxz2 := 0.0
	var sx2z := 0.0
	for v in vs:
		var x := v.x
		var z := v.z
		sx += x
		sz += z
		sxx += x * x
		szz += z * z
		sxz += x * z
		sx3 += x * x * x
		sz3 += z * z * z
		sxz2 += x * z * z
		sx2z += x * x * z
	var a11 := sxx
	var a12 := sxz
	var a13 := sx
	var a22 := szz
	var a23 := sz
	var a33 := n
	var b1 := -(sx3 + sxz2)
	var b2 := -(sz3 + sx2z)
	var b3 := -(sxx + szz)
	var det := a11 * (a22 * a33 - a23 * a23) - a12 * (a12 * a33 - a23 * a13) + a13 * (a12 * a23 - a22 * a13)
	var d1 := b1 * (a22 * a33 - a23 * a23) - a12 * (b2 * a33 - a23 * b3) + a13 * (b2 * a23 - a22 * b3)
	var d2 := a11 * (b2 * a33 - a23 * b3) - b1 * (a12 * a33 - a23 * a13) + a13 * (a12 * b3 - b2 * a13)
	var d3 := a11 * (a22 * b3 - b2 * a23) - a12 * (a12 * b3 - b2 * a13) + b1 * (a12 * a23 - a22 * a13)
	var D := d1 / det
	var E := d2 / det
	var F := d3 / det
	var cx := -D / 2.0
	var cz := -E / 2.0
	var r := sqrt(maxf(cx * cx + cz * cz - F, 0.0))
	return [cx, cz, r]

func _build_fixed_mesh(mesh: ArrayMesh, ax: float, az: float, rmax: float, ymax: float,
		wind: int, trim: bool, tax: float, taz: float) -> ArrayMesh:
	var out := ArrayMesh.new()
	var kept := 0
	for s in mesh.get_surface_count():
		var arr := mesh.surface_get_arrays(s)
		if arr.size() == 0 or arr[Mesh.ARRAY_VERTEX] == null:
			continue
		var mat := mesh.surface_get_material(s)
		var mname: String = mat.resource_name if mat else "s%d" % s
		if mname.contains("trunk"):
			var trunk := _build_trunk(tax, taz, wind)
			out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, trunk)
			out.surface_set_material(out.get_surface_count() - 1, _trunk_material())
			print("[GEN]   s%d %s -> ДОСТРОЕН ствол (%d трис)" % [
				s, mname, (trunk[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3])
			continue
		var keep: PackedInt32Array
		if trim:
			keep = _trim(arr, ax, az, rmax, ymax)
		else:
			keep = arr[Mesh.ARRAY_INDEX] as PackedInt32Array
		if keep.size() == 0:
			print("[GEN]   s%d %s -> пусто после обрезки, пропуск" % [s, mname])
			continue
		var new_arr := arr.duplicate()
		new_arr[Mesh.ARRAY_INDEX] = keep
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, new_arr)
		out.surface_set_material(out.get_surface_count() - 1, mat)
		kept += keep.size() / 3
	print("[GEN]   скана оставлено: ", kept, " трис, поверхностей: ", out.get_surface_count())
	_dump(out, "ПОСЛЕ")
	return out

## Конус-обрезка 1:1 как trim_tree() в build_tree_prop.py.
## Точки проверки: 3 вершины + 3 середины рёбер (длинный пролёт ветки с вершинами
## внутри конверта вылезал «треугольником коры»).
func _trim(arr: Array, ax: float, az: float, rmax: float, ymax: float) -> PackedInt32Array:
	var vs := arr[Mesh.ARRAY_VERTEX] as PackedVector3Array
	var idx := arr[Mesh.ARRAY_INDEX] as PackedInt32Array
	var y0 := ymax * CONE_Y0_FRAC
	var keep := PackedInt32Array()
	for t in idx.size() / 3:
		var i0 := idx[t * 3]
		var i1 := idx[t * 3 + 1]
		var i2 := idx[t * 3 + 2]
		var p0 := vs[i0]
		var p1 := vs[i1]
		var p2 := vs[i2]
		var check := [p0, p1, p2,
			(p0 + p1) * 0.5, (p1 + p2) * 0.5, (p2 + p0) * 0.5]
		var ok := true
		for p: Vector3 in check:
			var r := sqrt(pow(p.x - ax, 2) + pow(p.z - az, 2))
			if r < TRUNK_R:
				continue  # ствол у оси — всегда остаётся
			var prof: float = rmax * pow(1.0 - clampf(p.y / ymax, 0.0, 1.0), CONE_POWER)
			var limit: float = prof + CONE_TOL if p.y >= y0 else minf(prof, 1.2) + CONE_TOL
			if r > limit:
				ok = false
				break
		if ok:
			keep.append(i0)
			keep.append(i1)
			keep.append(i2)
	return keep

## Знак обхода: сравниваем cross(p1-p0, p2-p0) с сохранёнными нормалями скана.
## +1 — обход как в скане (нормали наружу), -1 — инвертировать.
func _winding_sign(mesh: ArrayMesh) -> int:
	var arr := mesh.surface_get_arrays(0)
	var vs := arr[Mesh.ARRAY_VERTEX] as PackedVector3Array
	var idx := arr[Mesh.ARRAY_INDEX] as PackedInt32Array
	var nrm = arr[Mesh.ARRAY_NORMAL]
	if nrm == null:
		return 0
	var ns := nrm as PackedVector3Array
	var acc := 0.0
	var lim: int = mini(idx.size() / 3, 200)
	for t in lim:
		var i0 := idx[t * 3]
		var i1 := idx[t * 3 + 1]
		var i2 := idx[t * 3 + 2]
		var cr := (vs[i1] - vs[i0]).cross(vs[i2] - vs[i0])
		acc += cr.dot(ns[i0] + ns[i1] + ns[i2])
	return 1 if acc >= 0.0 else -1

## Тело вращения ствола по профилю TRUNK_Y/TRUNK_RAD вокруг оси (cx,cz).
func _build_trunk(cx: float, cz: float, wind: int) -> Array:
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var idx := PackedInt32Array()
	var rings := TRUNK_Y.size()
	var top: float = TRUNK_Y[rings - 1]
	for ri in rings:
		var y: float = TRUNK_Y[ri]
		var r: float = TRUNK_RAD[ri]
		for si in TRUNK_SEG + 1:
			var a := TAU * float(si) / float(TRUNK_SEG)
			var nx := cos(a)
			var nz := sin(a)
			verts.append(Vector3(cx + nx * r, y, cz + nz * r))
			norms.append(Vector3(nx, 0.0, nz))
			uvs.append(Vector2(float(si) / float(TRUNK_SEG), y / top))
	for ri in rings - 1:
		for si in TRUNK_SEG:
			var a0 := ri * (TRUNK_SEG + 1) + si
			var a1 := a0 + 1
			var b0 := a0 + TRUNK_SEG + 1
			var b1 := b0 + 1
			if wind >= 0:
				idx.append(a0)
				idx.append(b0)
				idx.append(a1)
				idx.append(a1)
				idx.append(b0)
				idx.append(b1)
			else:
				idx.append(a0)
				idx.append(a1)
				idx.append(b0)
				idx.append(a1)
				idx.append(b1)
				idx.append(b0)
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = verts
	arr[Mesh.ARRAY_NORMAL] = norms
	arr[Mesh.ARRAY_TEX_UV] = uvs
	arr[Mesh.ARRAY_INDEX] = idx
	return arr

## Материал ствола: плоский коричневый, как у одобренного ствола ели C (spruce_mtree_mesh_0.res).
func _trunk_material() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.resource_name = "pine_tree_01_trunk"
	m.albedo_color = Color(0.5657, 0.4845, 0.41)
	m.roughness = 0.9
	m.metallic = 0.0
	return m

## Печать чисел по поверхностям (вершины, треугольники, диапазон y).
func _dump(mesh: ArrayMesh, tag: String) -> void:
	for s in mesh.get_surface_count():
		var arr := mesh.surface_get_arrays(s)
		if arr.size() == 0 or arr[Mesh.ARRAY_VERTEX] == null:
			continue
		var vs := arr[Mesh.ARRAY_VERTEX] as PackedVector3Array
		var idx := arr[Mesh.ARRAY_INDEX] as PackedInt32Array
		var mn := 1e9
		var mx := -1e9
		for v in vs:
			mn = minf(mn, v.y)
			mx = maxf(mx, v.y)
		var mat := mesh.surface_get_material(s)
		print("  [%s] s%d %s verts=%d tris=%d y=[%.2f..%.2f]" % [
			tag, s, mat.resource_name if mat else "null", vs.size(), idx.size() / 3, mn, mx])

## Все MeshInstance3D в поддереве (включая корень).
func _mesh_instances(n: Node) -> Array:
	var out := []
	if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
		out.append(n)
	for c in n.get_children():
		out.append_array(_mesh_instances(c))
	return out

## owner для всех потомков (иначе pack() не сериализует узлы).
func _set_owners(n: Node, o: Node) -> void:
	for c in n.get_children():
		c.owner = o
		_set_owners(c, o)
