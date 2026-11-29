extends SceneTree
## Репорт юзера 28.11.26: «фпс стал 60 и выше не поднимается, раньше был 200» —
## после фикса бага 2 (netfox/time/sync_to_physics=true → тик-луп переехал в
## _physics_process). Оконный прогон БЕЗ отключения vsync (окружение как у юзера).
## Меряем process-фпс оффлайн и на хосте + DIAG: max_fps, режим vsync, физ-Гц.
##   godot -s res://Generators/probe_fps_win.gd

const PORT := 17872

func _init() -> void:
	call_deferred("_run")

## [0] фпс (кадров/с за окно), [1] avg кадр мс по process-кадрам.
func _measure(sec: float, tag: String) -> Array:
	var n0 := Engine.get_frames_drawn()
	var t0 := Time.get_ticks_msec()
	var total := 0.0
	var frames := 0
	var mx := 0.0
	while Time.get_ticks_msec() - t0 < int(sec * 1000.0):
		var u0 := Time.get_ticks_usec()
		await process_frame
		var dt := float(Time.get_ticks_usec() - u0) / 1000.0
		total += dt
		frames += 1
		mx = maxf(mx, dt)
	var wall := float(Time.get_ticks_msec() - t0) / 1000.0
	var drawn := float(Engine.get_frames_drawn() - n0)
	var fps := drawn / wall
	print("  DIAG  %s: фпс=%.0f (drawn %d за %.1f с) | avg кадр %.2f мс | max %.2f мс | frames=%d"
			% [tag, fps, int(drawn), wall, total / maxf(float(frames), 1.0), mx, frames])
	return [fps, total / maxf(float(frames), 1.0)]

func _run() -> void:
	print("=== ФПС: оконный замер — 2 окна: vsync включён / выключен ===")
	await process_frame
	print("  DIAG  Engine.max_fps=%d | физ-Гц=%d | vsync=%d | интерполяция=%s" % [
			Engine.max_fps, Engine.physics_ticks_per_second,
			DisplayServer.window_get_vsync_mode(0),
			str(ProjectSettings.get_setting("physics/common/physics_interpolation"))])
	var arena = load("res://Scenes/MainArena.tscn").instantiate()
	root.add_child(arena)
	current_scene = arena
	for i in 30:
		await physics_frame
	for i in 60:
		await process_frame  # прогрев шейдеров/компиляций
	var off := await _measure(3.0, "офлайн, vsync вкл")

	# Развилка: если без vsync фпс взлетает — потолок был VSYNC (монитор);
	# если остаётся ~60 — рендер запирает физика (тик-луп в _physics_process).
	DisplayServer.window_set_vsync_mode(0, DisplayServer.VSYNC_DISABLED)
	for i in 10:
		await process_frame
	var off_novsync := await _measure(3.0, "офлайн, vsync ВЫКЛ")
	DisplayServer.window_set_vsync_mode(0, DisplayServer.VSYNC_ENABLED)
	for i in 10:
		await process_frame

	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	if nm == null or spawner == null:
		quit(1)
		return
	nm.host_game(PORT, 4)  # 4 = COOP_PVE
	var w := 0.0
	while spawner.get_local_player() == null and w < 15.0:
		await process_frame
		w += 1.0 / 60.0
	for i in 60:
		await process_frame
	var host := await _measure(3.0, "хост")

	print("FPS PROBE: офлайн=%.0f хост=%.0f" % [off[0], host[0]])
	nm.leave()
	await process_frame
	quit(0)
