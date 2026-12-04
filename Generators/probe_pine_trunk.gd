extends SceneTree
## Финальный численный зонд деревьев A/B/E на РЕАЛЬНОМ пути: инстансы из Scenes/MainArena.tscn
## (узел Q22TreeCompare, z=-45). Только чтение, ничего не пишет.
##
## Что печатает по каждому дереву:
##  - resource_path загруженного меша скана (должен быть *_mesh_1.res);
##  - по каждой поверхности: материал, вершины, треугольники, диапазон y в МИРОВЫХ координатах;
##  - покрытие ствола (поверхность с "trunk" в имени материала): y_min/y_max и число треугольников;
##  - высота пола рейкастом СБОКУ от дерева (x±5) и сравнение с основанием дерева;
##  - вердикт: TRUNK_OK (трис>100, y_min<=0.5, y_max>=4.6) и ON_GROUND (|base_y - floor_y|<=0.15).
##
## Запуск (headless, ничего не пишет):
##   cd /d D:\Programs\Godot\Godot_v4.8-beta3
##   Godot_v4.8-beta3_win64.exe --headless --path <корень проекта> -s res://Generators/probe_pine_trunk.gd

const ARENA := "res://Scenes/MainArena.tscn"
const GROUP := "Q22TreeCompare"
const Z := -45.0

func _init() -> void:
	var arena: Node = load(ARENA).instantiate()
	root.add_child(arena)
	await process_frame
	await physics_frame
	var space := root.get_world_3d().direct_space_state
	var grp: Node = arena.get_node_or_null(GROUP)
	if grp == null:
		print("[P] узел ", GROUP, " не найден")
		quit(1)
		return
	print("[P] === деревья из ", ARENA, " / ", GROUP, " ===")
	for c in grp.get_children():
		if not (c is Node3D):
			continue
		var tree := c as Node3D
		if not (tree is StaticBody3D):
			continue
		print("[P] --- ", tree.name, " pos=", tree.global_position)
		var base_y := 1e9
		var trunk_tris := -1
		var trunk_ymin := 1e9
		var trunk_ymax := -1e9
		var meshes := 0
		for mi: MeshInstance3D in _mesh_instances(tree):
			meshes += 1
			print("    mesh ", mi.name, " path=", mi.mesh.resource_path)
			for s in mi.mesh.get_surface_count():
				var arr: Array = mi.mesh.surface_get_arrays(s)
				if arr.size() == 0 or arr[Mesh.ARRAY_VERTEX] == null:
					continue
				var vs := arr[Mesh.ARRAY_VERTEX] as PackedVector3Array
				var idx := arr[Mesh.ARRAY_INDEX] as PackedInt32Array
				var xf: Transform3D = mi.global_transform
				var mn := 1e9
				var mx := -1e9
				for v in vs:
					var w: Vector3 = xf * v
					mn = minf(mn, w.y)
					mx = maxf(mx, w.y)
				base_y = minf(base_y, mn)
				var mat: Material = mi.mesh.surface_get_material(s)
				var mname: String = mat.resource_name if mat else "null"
				print("      s%d %s verts=%d tris=%d world_y=[%.2f..%.2f]" % [
					s, mname, vs.size(), idx.size() / 3, mn, mx])
				if mname.contains("trunk"):
					trunk_tris = idx.size() / 3
					trunk_ymin = mn
					trunk_ymax = mx
		if meshes == 0:
			print("    (нет MeshInstance3D)")
		# пол сбоку от дерева
		var floor_y := 1e9
		var floor_name := "?"
		for dx in [5.0, -5.0, 0.0]:
			var from := Vector3(tree.global_position.x + dx, 60.0, Z)
			var q := PhysicsRayQueryParameters3D.create(from, Vector3(from.x, -60.0, Z))
			var hit := space.intersect_ray(q)
			if hit.is_empty():
				print("    FLOOR x%+.0f: нет попадания" % dx)
				continue
			var hy: float = (hit.position as Vector3).y
			var hn: String = (hit.collider as Node).name if hit.collider else "?"
			print("    FLOOR x%+.0f: y=%.3f collider=%s" % [dx, hy, hn])
			if dx != 0.0 and hy < floor_y:
				floor_y = hy
				floor_name = hn
		var trunk_ok := trunk_tris > 100 and trunk_ymin <= 0.5 and trunk_ymax >= 4.6
		var on_ground := floor_y < 1e8 and absf(base_y - floor_y) <= 0.15
		print("    ВЕРДИКТ: trunk_tris=%d trunk_y=[%.2f..%.2f] base_y=%.3f floor_y=%.3f (%s)" % [
			trunk_tris, trunk_ymin, trunk_ymax, base_y, floor_y, floor_name])
		print("    TRUNK_OK=", trunk_ok, "  ON_GROUND=", on_ground)
	quit(0)

func _mesh_instances(n: Node) -> Array:
	var out := []
	if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
		out.append(n)
	for c in n.get_children():
		out.append_array(_mesh_instances(c))
	return out
