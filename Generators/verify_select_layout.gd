extends SceneTree
## Гейт раскладки экрана выбора персонажа.
##
## Проверяет ровно ту жалобу владельца: панель со списком скинов НЕ должна
## перекрывать 3D-превью персонажа. Плюс переключение режимов список/создание.
## Запуск:
##   godot --headless --path <worktree> -s res://Generators/verify_select_layout.gd
## Код выхода 0 = PASS, 1 = FAIL.

func _init() -> void:
	_run()

func _run() -> void:
	var fails: Array[String] = []
	var packed := load("res://Scenes/CharacterSelect.tscn") as PackedScene
	if packed == null:
		printerr("FAIL: нет Scenes/CharacterSelect.tscn")
		quit(1)
		return
	var inst: Node = packed.instantiate()
	# Головной режим не даёт окна (root 64x64) — кладём экран в SubViewport
	# фиксированного размера, чтобы раскладка считалась как в реальном окне.
	var vp := SubViewport.new()
	vp.size = Vector2i(1280, 720)
	vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	root.add_child(vp)
	vp.add_child(inst)
	await process_frame
	await process_frame

	var list_box = inst.get("_list_box")
	var create_box = inst.get("_create_box")
	var strip = inst.get("_gallery_strip")
	var preview = inst.get("_preview")
	var dialog = inst.get("_delete_dialog")
	if list_box == null or create_box == null or strip == null or preview == null:
		printerr("FAIL: не найдены узлы раскладки (list/create/gallery/preview)")
		quit(1)
		return

	# --- стартовое состояние: список персонажей, галереи нет ---
	if not list_box.visible:
		fails.append("список персонажей скрыт при старте")
	if create_box.visible:
		fails.append("форма создания видна при старте")
	if strip.visible:
		fails.append("галерея скинов видна при старте")
	if dialog != null and dialog.visible:
		fails.append("диалог удаления виден при старте")

	# --- режим списка: превью целиком в окне ---
	var pr0: Rect2 = preview.get_global_rect()
	print("preview (список) =%s" % pr0)
	if pr0.end.y > 720.5 or pr0.end.x > 1280.5:
		fails.append("превью выходит за окно в режиме списка: %s" % pr0)

	# --- режим создания ---
	inst.call("_show_create")
	await process_frame
	await process_frame
	if list_box.visible:
		fails.append("после «Создать персонажа» список не скрылся")
	if not create_box.visible:
		fails.append("после «Создать персонажа» форма не показалась")
	if not strip.visible:
		fails.append("после «Создать персонажа» галерея не показалась")

	# --- галерея: сетка 4 колонки, кнопки по числу скинов ---
	var grid: GridContainer = null
	for n in strip.find_children("*", "GridContainer", true, false):
		grid = n
		break
	if grid == null:
		fails.append("в галерее нет GridContainer")
	else:
		var btns := grid.get_child_count()
		print("галерея: кнопок=%d колонок=%d" % [btns, grid.columns])
		if grid.columns != 4:
			fails.append("колонок в галерее %d, ожидалось 4" % grid.columns)
		if btns < 2:
			fails.append("в галерее %d кнопок (ожидалось >= 2)" % btns)

	# --- подпись под превью показывает выбранный в галерее скин ---
	var info = inst.get("_info")
	var sel := String(strip.call("get_selected_skin"))
	var disp := ""
	for s in inst.call("_skins"):
		if String(s.get("id", "")) == sel:
			disp = String(s.get("display_name", sel))
	print("выбранный скин=%s (%s)" % [sel, disp])
	if sel == "":
		fails.append("галерея не выбрала ни одного скина")
	if info != null and disp != "" and not info.text.contains(disp):
		fails.append("подпись под превью не показывает скин «%s»: %s" % [disp, info.text])

	# --- главное: галерея НЕ перекрывает превью ---
	var pr: Rect2 = preview.get_global_rect()
	var sr: Rect2 = strip.get_global_rect()
	var vr: Rect2 = inst.get_global_rect()
	print("viewport=%s" % vr)
	print("preview =%s" % pr)
	print("gallery =%s" % sr)
	if pr.size.x <= 1.0 or pr.size.y <= 1.0:
		fails.append("превью нулевого размера: %s" % pr)
	if sr.size.x <= 1.0 or sr.size.y <= 1.0:
		fails.append("галерея нулевого размера: %s" % sr)
	var inter := pr.intersection(sr)
	if inter.size.x > 0.5 and inter.size.y > 0.5:
		fails.append("галерея перекрывает превью, пересечение %s" % inter)
	var share := (pr.size.x * pr.size.y) / maxf(vr.size.x * vr.size.y, 1.0)
	print("доля превью в окне: %.1f%%" % (share * 100.0))
	if share < 0.30:
		fails.append("превью занимает всего %.1f%% окна" % (share * 100.0))
	if pr.size.y >= pr0.size.y:
		fails.append("галерея не отняла место у превью (было %.0f, стало %.0f) — она его перекрывает" % [pr0.size.y, pr.size.y])

	# --- ничего не обрезано за границей окна (иначе кнопки галереи не нажать) ---
	var status = inst.get("_status")
	for pair in [["превью", preview], ["галерея", strip], ["статус", status]]:
		if pair[1] == null:
			continue
		var r: Rect2 = pair[1].get_global_rect()
		if r.end.y > vr.end.y + 0.5 or r.end.x > vr.end.x + 0.5:
			fails.append("%s выходит за окно: %s" % [pair[0], r])

	# --- превью реально показывает скин и он целиком в кадре ---
	var model = preview.call("get_model")
	if model == null:
		fails.append("превью пустое в режиме создания — скин не показан")
	else:
		print("превью показывает: %s" % model.scene_file_path)
		if model.scene_file_path == "":
			fails.append("превью показывает модель без сцены скина")
		_check_in_frame(preview, model, fails)

	# --- клик по другому скину в галерее меняет превью (реальный путь) ---
	if not create_box.is_connected("submitted", Callable(inst, "_on_create_confirm")):
		fails.append("кнопка «Создать» не подключена к _on_create_confirm")
	if not create_box.is_connected("cancelled", Callable(inst, "_hide_create")):
		fails.append("кнопка «Отмена» не подключена к _hide_create")
	if not strip.is_connected("skin_picked", Callable(inst, "_on_gallery_skin")):
		fails.append("галерея не подключена к _on_gallery_skin")
	if grid != null and grid.get_child_count() >= 2:
		var b2: Button = grid.get_child(1)
		b2.button_pressed = true
		b2.pressed.emit()
		await process_frame
		var g2 := String(inst.get("_gallery_skin"))
		print("после клика выбран скин=%s" % g2)
		if g2 == sel:
			fails.append("клик по второму скину не сменил выбор (остался %s)" % g2)
		var m2 = preview.call("get_model")
		if m2 == null:
			fails.append("после клика по скину превью опустело")
		elif model != null and m2.scene_file_path == model.scene_file_path:
			fails.append("после клика по скину превью не сменило модель (%s)" % m2.scene_file_path)
		else:
			print("превью переключилось на: %s" % m2.scene_file_path)
			_check_in_frame(preview, m2, fails)

	# --- возврат к списку ---
	inst.call("_hide_create")
	await process_frame
	await process_frame
	if not list_box.visible:
		fails.append("после отмены список не вернулся")
	if create_box.visible:
		fails.append("после отмены форма осталась видимой")
	if strip.visible:
		fails.append("после отмены галерея осталась видимой")

	if fails.is_empty():
		print("VERIFY PASS: раскладка выбора персонажа корректна")
		quit(0)
	else:
		for f in fails:
			printerr("FAIL: %s" % f)
		print("VERIFY FAIL: %d проблем" % fails.size())
		quit(1)

## Проверить, что модель целиком попадает в кадр камеры превью.
## Это и есть машинная проверка жалобы «не видно самого скина».
func _check_in_frame(preview: Node, model: Node3D, fails: Array[String]) -> void:
	var cam: Camera3D = null
	for c in preview.find_children("*", "Camera3D", true, false):
		cam = c
		break
	var vp: SubViewport = null
	for v in preview.find_children("*", "SubViewport", true, false):
		vp = v
		break
	if cam == null or vp == null:
		fails.append("в превью нет камеры или SubViewport")
		return
	var vs := Vector2(vp.size)
	print("viewport превью=%s" % vs)
	if vs.x < 2.0 or vs.y < 2.0:
		fails.append("SubViewport превью не получил размер: %s" % vs)
		return
	var box := _model_aabb(model)
	print("AABB модели=%s" % box)
	if box.size.y <= 0.01:
		fails.append("у модели пустой AABB — меши не найдены")
		return
	for i in 8:
		var p := box.get_endpoint(i)
		if cam.is_position_behind(p):
			fails.append("часть модели за камерой превью: %s" % p)
			return
		var sp := cam.unproject_position(p)
		if sp.x < 0.0 or sp.y < 0.0 or sp.x > vs.x or sp.y > vs.y:
			fails.append("модель не помещается в кадр превью: угол %s -> %s (кадр %s)" % [p, sp, vs])
			return
	print("модель целиком в кадре превью")

## Мировой AABB всех MeshInstance3D модели.
func _model_aabb(node: Node) -> AABB:
	var out := AABB()
	var first := true
	for mi in node.find_children("*", "MeshInstance3D", true, false):
		var w: AABB = (mi as MeshInstance3D).global_transform * (mi as MeshInstance3D).get_aabb()
		if first:
			out = w
			first = false
		else:
			out = out.merge(w)
	return out
