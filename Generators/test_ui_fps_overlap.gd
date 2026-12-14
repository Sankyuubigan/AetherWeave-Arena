extends SceneTree
## Регрессия t_0178 (перезапуск по 11-ответ.md): FPS/PING не должен перекрывать
## ни заголовок экрана выбора, ни модальный диалог удаления.
##
## Настоящая сцена Scenes/CharacterSelect.tscn + настоящий FpsCounter
## (автолоад-узел, если есть; иначе инстанс Graphics/FpsCounter.gd с тем же
## именем) в одном дереве — прошлая проба без автолоадов этого не видела.
## Экран — SubViewport 1280x720 (как Generators/verify_select_layout.gd):
## headless-окно корня в -s режиме имеет размер 64x64 и для замеров не годится.
##
## Проверки:
##  (а) диалог по центру вьюпорта, фон панели alpha=1;
##  (б) при открытом диалоге FpsCounter скрыт (visible==false), после отмены — снова виден;
##  (в) без модалки rect заголовка и rect лейбла FpsCounter не пересекаются.
## Запуск: godot --headless -s res://Generators/test_ui_fps_overlap.gd
## Exit 0 = PASS, 1 = FAIL.

func _init() -> void:
	_run()

func _find_fps() -> Node:
	return root.find_child("FpsCounter", true, false)

func _run() -> void:
	var fails: Array[String] = []
	# Дать дереву подняться: автолоады появляются не в _init MainLoop-скрипта.
	await process_frame
	await process_frame

	var vp := SubViewport.new()
	vp.size = Vector2i(1280, 720)
	vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	root.add_child(vp)

	# Настоящий FpsCounter: автолоад, если поднялся; иначе инстанс в тот же вьюпорт.
	var fps: Node = _find_fps()
	if fps == null:
		var fps_script := load("res://Graphics/FpsCounter.gd")
		if fps_script == null:
			printerr("FAIL: не загрузился Graphics/FpsCounter.gd")
			quit(1)
			return
		fps = fps_script.new()
		fps.name = "FpsCounter"
		vp.add_child(fps)
	print("FpsCounter path=%s layer=%s" % [fps.get_path(), fps.get("layer")])

	var packed := load("res://Scenes/CharacterSelect.tscn") as PackedScene
	if packed == null:
		printerr("FAIL: нет CharacterSelect.tscn")
		quit(1)
		return
	var inst: Node = packed.instantiate()
	vp.add_child(inst)
	await process_frame
	await process_frame
	await process_frame

	var vp_size := Vector2(1280, 720)
	print("viewport=%s" % vp_size)

	# (в) Без модалки: заголовок не пересекается с лейблом FpsCounter.
	var fps_label: Control = fps.get("label") as Control
	var header: Node = inst.find_child("Header", true, false)
	var title: Control = header.get_child(0) as Control if header != null else null
	if fps_label == null or title == null:
		fails.append("не найдены лейбл FpsCounter или заголовок (label=%s title=%s)" % [fps_label, title])
	else:
		var tr := title.get_global_rect()
		var fr := fps_label.get_global_rect()
		print("title rect=%s" % tr)
		print("fps label rect=%s text=%s" % [fr, fps_label.text])
		if tr.intersects(fr):
			fails.append("заголовок пересекается с FpsCounter: title=%s fps=%s" % [tr, fr])

	# (а)+(б) Диалог открыт: центр/alpha и скрытый FpsCounter.
	var dialog: Node = inst.get("_delete_dialog")
	if dialog == null:
		fails.append("_delete_dialog == null")
	else:
		dialog.call("ask", "Тестовый Герой")
		await process_frame
		await process_frame
		await process_frame
		var panel: Control = dialog.find_child("DeletePanel", true, false) as Control
		if panel == null:
			fails.append("нет DeletePanel")
		else:
			var c := panel.get_global_rect().get_center()
			var vc := vp_size * 0.5
			print("panel center=%s viewport center=%s" % [c, vc])
			if absf(c.x - vc.x) > 4.0 or absf(c.y - vc.y) > 4.0:
				fails.append("панель не по центру: center=%s expected=%s" % [c, vc])
			var sb = panel.get_theme_stylebox("panel")
			if sb is StyleBoxFlat:
				var a := (sb as StyleBoxFlat).bg_color.a
				print("panel bg alpha=%.3f" % a)
				if a < 0.99:
					fails.append("фон панели прозрачен: alpha=%.3f" % a)
			else:
				fails.append("у панели нет StyleBoxFlat: %s" % sb)
		print("при открытом диалоге FpsCounter.visible=%s label_visible_in_tree=%s" % [
			fps.visible, fps_label.is_visible_in_tree() if fps_label != null else "нет лейбла"])
		if fps.visible:
			fails.append("FpsCounter виден при открытом диалоге (просвечивает сквозь Dim)")
		# Отмена: диалог скрыт, FpsCounter снова виден (F3-состояние не сломано).
		var no: Button = dialog.find_child("CancelDelete", true, false) as Button
		if no != null:
			no.pressed.emit()
			await process_frame
			await process_frame
			print("после Отмена: dialog.visible=%s FpsCounter.visible=%s" % [dialog.visible, fps.visible])
			if dialog.visible:
				fails.append("после «Отмена» диалог остался виден")
			if not fps.visible:
				fails.append("FpsCounter не вернулся после закрытия диалога")

	if fails.is_empty():
		print("TEST PASS")
		quit(0)
	else:
		for f in fails:
			printerr("FAIL: %s" % f)
		print("TEST FAIL: %d проблем" % fails.size())
		quit(1)
