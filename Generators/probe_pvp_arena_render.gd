extends SceneTree
## Рендер-проба Фазы C: PvP-арена на севере (забор + плита + зона).
## Запуск БЕЗ --headless: Godot -s res://Generators/probe_pvp_arena_render.gd
## PNG: _tmp_probe/pvp_arena/approach.png, inside.png

func _init() -> void:
	await process_frame
	var arena = (load("res://Scenes/MainArena.tscn") as PackedScene).instantiate()
	root.add_child(arena)
	current_scene = arena
	for i in 5:
		await process_frame

	var cam := Camera3D.new()
	arena.add_child(cam)
	cam.current = true
	var out := "res://_tmp_probe/pvp_arena/"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(out))

	# 1) подход с юга: видны тройные входы и забор
	cam.position = Vector3(0, 7, -35)
	cam.look_at(Vector3(0, 2, -70))
	for i in 8:
		await process_frame
	root.get_texture().get_image().save_png(out + "approach.png")
	print("[PVP-RENDER] approach.png")

	# 2) внутри арены: плита + забор по периметру
	cam.position = Vector3(0, 3, -60)
	cam.look_at(Vector3(0, 1, -84))
	for i in 8:
		await process_frame
	root.get_texture().get_image().save_png(out + "inside.png")
	print("[PVP-RENDER] inside.png")
	# 3) вид сверху: три входа (Юг/Запад/Восток) и глухой Север
	cam.position = Vector3(0, 55, -68)
	cam.look_at(Vector3(0, 0, -68))
	for i in 8:
		await process_frame
	root.get_texture().get_image().save_png(out + "top.png")
	print("[PVP-RENDER] top.png")

	# 4) южный вход с земли (без Q22-деревьев) — читается ли проход
	for d in root.find_children("Tree*", "Node3D", true, false):
		d.queue_free()
	for i in 4:
		await process_frame
	cam.position = Vector3(-3, 1.8, -42)
	cam.look_at(Vector3(0, 0.8, -56))
	for i in 8:
		await process_frame
	root.get_texture().get_image().save_png(out + "south_gate.png")
	print("[PVP-RENDER] south_gate.png")
	quit(0)
