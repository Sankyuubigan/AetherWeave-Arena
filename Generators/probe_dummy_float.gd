extends SceneTree
## Гейт «манекены висят в воздухе» (30.11.26). Мерит в ЖИВОЙ MainArena:
##   node_y  — мировая Y корня манекена
##   mesh    — мировой AABB ВИДИМЫХ мешей (min_y..max_y) — то, что видит игрок
##   col     — мировой AABB коллизий манекена (min_y..max_y)
##   ground  — Y пола под манекеном (луч из-под земли вверх, мимо самого манекена)
## PASS: |mesh_min_y - ground| <= 0.15 м у каждого видимого меша.
## Выход: EXIT=0 PASS, EXIT=1 FAIL.

var _fails := 0

func _init() -> void:
	var packed: PackedScene = load("res://Scenes/MainArena.tscn")
	var scene := packed.instantiate()
	root.add_child(scene)
	for i in 4:
		await process_frame
	await physics_frame

	var names := ["Dummy", "DummyLine", "DummyTriangle", "FriendlyDummy", "FriendlyDummyStill"]
	var state: PhysicsDirectSpaceState3D = root.world_3d.direct_space_state
	for n in names:
		var node := scene.get_node_or_null(n) as Node3D
		if node == null:
			print("[DUMMY-GND] %s: НЕТ В СЦЕНЕ" % n)
			_fails += 1
			continue
		var excl: Array[RID] = []
		_collect_rids(node, excl)
		var mp := node.global_position
		# Луч сверху вниз мимо самого манекена: верхняя грань пола под точкой.
		var q := PhysicsRayQueryParameters3D.create(Vector3(mp.x, 20.0, mp.z), Vector3(mp.x, -20.0, mp.z), 0xFFFFFFFF, excl)
		q.hit_from_inside = false
		var hit := state.intersect_ray(q)
		var ground_y := float(hit.get("position", Vector3(0, -999, 0)).y) if not hit.is_empty() else -999.0

		var lo := Vector3(1e9, 1e9, 1e9)
		var hi := Vector3(-1e9, -1e9, -1e9)
		var vis_count := 0
		for mi in node.find_children("*", "MeshInstance3D", true, false):
			var m := mi as MeshInstance3D
			if not m.is_visible_in_tree() or m.mesh == null:
				continue
			var ab: AABB = m.global_transform * m.get_aabb()
			lo = lo.min(ab.position)
			hi = hi.max(ab.end)
			vis_count += 1

		var clo := Vector3(1e9, 1e9, 1e9)
		var chi := Vector3(-1e9, -1e9, -1e9)
		for cs in node.find_children("*", "CollisionShape3D", true, false):
			var c := cs as CollisionShape3D
			if c.disabled or c.shape == null:
				continue
			var ab: AABB = c.global_transform * c.shape.get_debug_mesh().get_aabb()
			clo = clo.min(ab.position)
			chi = chi.max(ab.end)

		var gap := lo.y - ground_y
		print("[DUMMY-GND] %-18s node_y=%.2f ground=%.2f mesh_y=[%.2f..%.2f] col_y=[%.2f..%.2f] gap=%.2f visible_meshes=%d" % [
			n, mp.y, ground_y, lo.y, hi.y, clo.y, chi.y, gap, vis_count])
		if vis_count == 0:
			print("  -> FAIL: нет видимых мешей (манекен невидим?)")
			_fails += 1
		elif absf(gap) > 0.15:
			print("  -> FAIL: меш %.2f м от пола" % gap)
			_fails += 1
		else:
			print("  -> PASS")

	print("[DUMMY-GND] ИТОГ: %s (fails=%d)" % ["PASS" if _fails == 0 else "FAIL", _fails])
	quit(0 if _fails == 0 else 1)

func _collect_rids(node: Node, out: Array[RID]) -> void:
	if node is CollisionObject3D:
		out.append((node as CollisionObject3D).get_rid())
	for c in node.get_children():
		_collect_rids(c, out)
