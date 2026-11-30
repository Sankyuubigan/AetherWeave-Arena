extends SceneTree
## Гейт Фазы C (07-ответ спеца): геометрия PvP-арены на мейн карте.
## Запуск: Godot --headless -s res://Generators/probe_pvp_arena_geom.gd
## Проверки: монолит 100×8×140 (z=−20), плита 40×0.6×40 (z=−70), забор 1.6 м,
## 3 прохода шириной 5 м, север глухой, зона 36×18×36 (0,7,−68).

var _checks := 0
var _fails: Array[String] = []

func _init() -> void:
	call_deferred("_run")

func _ok(cond: bool, name: String) -> void:
	_checks += 1
	if not cond:
		_fails.append(name)
		print("[GEOM] FAIL: %s" % name)

func _box_of(node: Node) -> BoxShape3D:
	if node == null:
		return null
	for c in node.get_children():
		if c is CollisionShape3D:
			return (c as CollisionShape3D).shape as BoxShape3D
	return null

func _scene() -> Node:
	var packed := load("res://Scenes/MainArena.tscn") as PackedScene
	if packed == null:
		return null
	return packed.instantiate()

func _find(node: Node, name: String) -> Node:
	if node == null:
		return null
	if node.name == name:
		return node
	for c in node.get_children():
		var found := _find(c, name)
		if found != null:
			return found
	return null

func _run() -> void:
	print("[GEOM] старт гейта геометрии PvP-арены")
	var scene := _scene()
	_ok(scene != null, "MainArena.tscn загрузился")
	if scene == null:
		_finish()
		return
	root.add_child(scene)

	# Монолит пола: 100×8×140, центр z=−20, верх y=0.
	var fb := _find(scene, "FloorBacking")
	var fb_box := _box_of(fb)
	_ok(fb_box != null, "FloorBacking есть коллизия")
	if fb_box != null:
		_ok(fb_box.size.is_equal_approx(Vector3(100, 8, 140)), "монолит 100×8×140")
		var cs: CollisionShape3D = null
		for c in fb.get_children():
			if c is CollisionShape3D:
				cs = c as CollisionShape3D
		var top: float = (fb as Node3D).global_position.y + cs.position.y + fb_box.size.y * 0.5
		_ok(absf(top) < 0.01, "верх монолита y=0 (факт %.3f)" % top)

	# Плита арены: 40×0.6×40, верх y=0, контур строго в z∈[−90..−50].
	var plate := _find(scene, "PvpArenaPlate")
	var plate_box := _box_of(plate)
	_ok(plate_box != null, "плита арены есть коллизия")
	if plate_box != null:
		_ok(plate_box.size.is_equal_approx(Vector3(40, 0.6, 40)), "плита 40×0.6×40")
		var cs: CollisionShape3D = null
		var cs_pos: Vector3 = Vector3.ZERO
		for c in plate.get_children():
			if c is CollisionShape3D:
				cs = c as CollisionShape3D
				cs_pos = cs.position
		# Коллизия смещена внутри StaticBody3D (центр body = 0).
		var center: Vector3 = (plate as Node3D).global_position + cs_pos
		_ok(absf(center.z + 70.0) < 0.01 and absf(center.x) < 0.01, "плита центр (0,-70)")
		_ok(center.z - 20.0 >= -90.0 and center.z + 20.0 <= -50.0,
				"плита не пересекает arena.tscn (z −90..−50)")
		var top: float = center.y + plate_box.size.y * 0.5
		_ok(absf(top) < 0.01, "верх плиты y=0 (факт %.3f)" % top)
		# Визуальная плита приподнята на 0.03 м — нет Z-fighting с монолитом.
		var visual := _find(plate, "Visual")
		_ok(visual != null and visual is MeshInstance3D, "у плиты есть визуальный меш")
		if visual != null and visual is MeshInstance3D:
			_ok((visual as Node3D).position.y > cs.position.y, "визуальная плита выше коллизии (нет Z-fighting)")

	# Забор: 7 сегментов, высота ровно 1.6 м, три 5-метровых прохода.
	var fence_names := ["NorthWall", "SouthWallW", "SouthWallE",
			"WestWallN", "WestWallS", "EastWallN", "EastWallS"]
	for n in fence_names:
		var body := _find(scene, "PvpFence_" + n)
		var box := _box_of(body)
		_ok(box != null, "сегмент забора %s есть" % n)
		if box != null:
			_ok(absf(box.size.y - 1.6) < 0.001, "%s: высота 1.6 м" % n)
	# Юг: разрыв x∈[−2.5..+2.5] на z=−50, остальное перекрыто.
	_ok(not _blocked_at(scene, Vector3(0, 1, -50)), "Южный вход открыт (x=0)")
	_ok(_blocked_at(scene, Vector3(10, 1, -50)), "южная стена блокирует (x=10)")
	_ok(not _blocked_at(scene, Vector3(-18, 1, -68)), "Западный вход открыт")
	_ok(not _blocked_at(scene, Vector3(18, 1, -68)), "Восточный вход открыт")
	_ok(_blocked_at(scene, Vector3(0, 1, -86)), "Северная стена глухая")
	_ok(_blocked_at(scene, Vector3(-18, 1, -78)), "западная стена блокирует")
	_ok(_blocked_at(scene, Vector3(18, 1, -78)), "восточная стена блокирует")

	# Зона: 36×18×36, центр (0,7,−68), покрывает y=0 и y=8, не покрывает y=17.
	var zone := _find(scene, "PvpArenaZone")
	_ok(zone != null and zone is Area3D, "PvpArenaZone — Area3D")
	if zone != null:
		var box := _box_of(zone)
		_ok(box != null and box.size.is_equal_approx(Vector3(36, 18, 36)), "зона 36×18×36")
		_ok((zone as Node3D).position.is_equal_approx(Vector3(0, 7, -68)), "зона центр (0,7,−68)")
		_ok(zone.has_method("contains_point"), "у зоны есть contains_point")
		if zone.has_method("contains_point"):
			_ok(bool(zone.call("contains_point", Vector3(0, 1, -68))), "зона покрывает пол y=1")
			_ok(bool(zone.call("contains_point", Vector3(0, 8, -68))), "зона покрывает крылья y=8")
			_ok(not bool(zone.call("contains_point", Vector3(0, 17, -68))), "зона НЕ покрывает y=17")
			_ok(not bool(zone.call("contains_point", Vector3(0, 1, 0))), "зона НЕ покрывает центр карты")

	_finish()

func _blocked_at(scene: Node, point: Vector3) -> bool:
	for c in scene.get_children():
		if not (c is StaticBody3D) or not String(c.name).begins_with("PvpFence_"):
			continue
		var box := _box_of(c)
		if box == null:
			continue
		var local: Vector3 = (c as Node3D).global_position - point
		var ext := box.size * 0.5
		if absf(local.x) <= ext.x and absf(local.y) <= ext.y and absf(local.z) <= ext.z:
			return true
	return false

func _finish() -> void:
	print("[GEOM] итого %d проверок, провалов %d" % [_checks, _fails.size()])
	for f in _fails:
		print("[GEOM]  - %s" % f)
	quit(1 if not _fails.is_empty() else 0)
