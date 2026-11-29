extends SceneTree
## Визуальная проверка SkinRig (PRP Шаг 5.1 гейт «визуальная проверка кадром»):
## живой игрок (марионетка) с подменённым ригом в позе Run на сером фоне.
## Два кадра: Ch45 и Ch24. Не headless — нужен viewport.
## Запуск: _tmp_probe/render_skin_check.ps1 (скрытое окно).

const OUT_DIR := "res://_tmp_probe/skin_check"

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	await process_frame
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0.35, 0.4, 0.35)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(1, 1, 1)
	env.ambient_light_energy = 0.8
	root.add_child(WorldEnvironment.new())
	root.get_child(-1).environment = env
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-55, -30, 0)
	root.add_child(sun)

	# Живой игрок: подмена скина — ровно тот путь, что и в игре.
	var player: Node = (load("res://Scenes/player.tscn") as PackedScene).instantiate()
	player.set("local_control", false)
	root.add_child(player)
	var t0 := Time.get_ticks_msec()
	while player.get_node_or_null("SpellCasterComponent") == null \
			and Time.get_ticks_msec() - t0 < 10000:
		await process_frame

	for skin in ["Ch45_nonPBR", "Ch24_nonPBR"]:
		if not PlayerBuilder.set_skin(player, skin):
			print("RS: set_skin(%s) false — кадр пропущен" % skin)
			continue
		var model := player.get_node("GraphicsWrapper/PlayerModel")
		var skel: Skeleton3D = model.get_node_or_null("Skeleton3D")
		var ap: AnimationPlayer = player.get_node("GraphicsWrapper/AnimationPlayer")
		# Дерево локо по типу (безымянное @AnimationTree@) — выключить, иначе
		# оно каждый кадр перезаписывает ручной play позой Idle.
		for c in player.get_node("GraphicsWrapper").get_children():
			if c is AnimationTree:
				c.set("active", false)
		ap.stop()
		ap.play("Run")
		# Середина цикла бега (клип 0.7 с) — характерная поза.
		var t1 := Time.get_ticks_msec()
		while Time.get_ticks_msec() - t1 < 420:
			await physics_frame
		var cam := Camera3D.new()
		root.add_child(cam)
		# Кадрируем по фактическому AABB модели (персонаж не обязан быть в origin).
		var aabb := AABB()
		var first := true
		var stack: Array = [model]
		while stack.size() > 0:
			var nd = stack.pop_front()
			if nd is VisualInstance3D:
				var ta: AABB = model.global_transform.affine_inverse() \
						* nd.global_transform * nd.get_aabb()
				aabb = ta if first else aabb.merge(ta)
				first = false
			for c in nd.get_children():
				stack.append(c)
		var center: Vector3 = model.to_global(aabb.get_center())
		var radius: float = maxf(aabb.size.length() * 0.5, 0.5)
		cam.global_position = center + Vector3(radius * 1.1, radius * 0.5, radius * 1.6)
		cam.look_at(center, Vector3.UP)
		cam.current = true
		for i in 30:
			await process_frame
		var img: Image = root.get_viewport().get_texture().get_image()
		var out := "%s/skin_%s_run.png" % [OUT_DIR, skin]
		img.save_png(ProjectSettings.globalize_path(out))
		print("RS: кадр сохранён %s" % out)
		cam.queue_free()
		await process_frame
	print("RS: DONE")
	quit(0)
