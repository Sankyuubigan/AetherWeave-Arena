extends SceneTree
## Баг 6 (репорт юзера 28.11.26, второй заход): «цифры хп выше, на прицеле».
## ОКОННЫЙ прогон — снимаем СКРИНШОТЫ игры глазами:
##   before.png  — арена, камера на манекен (видно постоянную полоску HP)
##   hit_02.png  — через ~0.2 с после удара (цифра урона на подлёте)
##   hit_06.png  — через ~0.6 с (цифра почти на пике подъёма)
## Запуск: godot -s res://Generators/probe_digits_shot.gd
## (без --headless: рендер и цифры только в окне)

const OUT := "res://_tmp_probe/bug6/"

func _init() -> void:
	call_deferred("_run")

func _find_rig(player: Node) -> Node:
	for c in player.get_children():
		var s = c.get_script()
		if s != null and String(s.resource_path).ends_with("PlayerCameraRig.gd"):
			return c
	return null

func _shot(name: String) -> void:
	var img: Image = root.get_viewport().get_texture().get_image()
	img.save_png(OUT + name)
	print("  SHOT  %s  (%dx%d)" % [OUT + name, img.get_width(), img.get_height()])

func _run() -> void:
	print("=== БАГ 6: скриншоты цифр над манекеном ===")
	DisplayServer.window_set_vsync_mode(0, DisplayServer.VSYNC_DISABLED)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT))
	var arena = load("res://Scenes/MainArena.tscn").instantiate()
	root.add_child(arena)
	current_scene = arena
	for i in 40:
		await physics_frame
	var player = arena.get_node_or_null("Player")
	var dummy = arena.get_node_or_null("Dummy")
	print("  DIAG  player=%s dummy=%s" % [str(player), str(dummy)])
	if player == null or dummy == null:
		quit(1)
		return
	var rig = _find_rig(player)
	if rig != null:
		rig.set("cam_pitch", -0.10)  # чуть вниз: манекен в центре кадра
	for i in 15:
		await process_frame
	_shot("before.png")
	# Удар ядром напрямую (CombatFeedback подписан на сигнал ядра).
	dummy.call("take_damage", 37, Vector3.ZERO, player)
	var t0 := Time.get_ticks_msec()
	var shots := [["hit_02.png", 200], ["hit_06.png", 600]]
	for s in shots:
		while Time.get_ticks_msec() - t0 < int(s[1]):
			await process_frame
		_shot(s[0])
	print("DIGITS SHOT: done")
	quit(0)
