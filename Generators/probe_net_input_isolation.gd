extends SceneTree
## Гейт изоляции ввода/камеры по сети (спец 05-ответ, гейт-требование).
##
## Проверяем ровно то, что сломалось у юзера 28.11.26 («камера глючит и
## управляет другим персом, фаербол кидает другой перс»):
##   1) марионетка входит в дерево ПЕРВОЙ (порядок roster [1,2] на клиенте) —
##      её камера НЕ становится current, spring_arm освобождается;
##   2) локальный забирает камеру make_current() и рендерит именно он;
##   3) у марионетки 0 UI-узлов (ActionBar/SkillMenu/AimAssist/BardFlowUI/
##      BardGrooveUI/HUD/LocalPlayerRig) и 0 input-обработки (тройка);
##   4) мировые VFX (ManaStanceVFX/AcousticBarrierVFX/Ragdoll) ЕСТЬ у
##      марионетки — купол вражеского барда в PvP виден (поправка 1);
##   5) логика (Stance/BardFlow/BardGroove) есть у обеих копий;
##   6) синтетическая мышь вращает ТОЛЬКО локального;
##   7) use_skill марионетки отклонён, локальный кастует (оффлайн-путь).
##
## EXIT 0 = PASS.

var _fails := 0

func _ck(cond: bool, label: String) -> void:
	if cond:
		print("  PASS  %s" % label)
	else:
		_fails += 1
		print("  FAIL  %s" % label)

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	print("=== PROBE: изоляция ввода/камеры марионетки (05-ответ) ===")
	await process_frame

	# ── 1) Марионетка спавнится ПЕРВОЙ (как на клиенте по roster [1,2]) ──
	var puppet := (load("res://Scenes/player.tscn") as PackedScene).instantiate()
	puppet.name = "Puppet"
	puppet.local_control = false # спавнер ставит флаг ДО add_child
	root.add_child(puppet)
	await process_frame
	await process_frame # queue_free spring_arm сгорает в конце кадра

	_ck(root.get_camera_3d() == null, "марионетка ПЕРВОЙ: камера НЕ current (поправка 2)")
	_ck(puppet.get("spring_arm") == null, "марионетка: spring_arm освобождён")
	_ck(puppet.find_children("*", "Camera3D", true, false).is_empty(),
			"марионетка: ни одного Camera3D под копией")
	_ck(not puppet.is_processing_input(), "марионетка: set_process_input(false)")
	_ck(not puppet.is_processing_unhandled_input(), "марионетка: unhandled_input глушён")
	_ck(not puppet.is_processing_unhandled_key_input(), "марионетка: unhandled_key_input глушён")

	# Слой 2 (мир): VFX у марионетки ОБЯЗАНЫ быть — иначе купол врага невидим.
	_ck(puppet.get_node_or_null("ManaStanceVFX") != null, "марионетка: ManaStanceVFX ЕСТЬ (поправка 1)")
	_ck(puppet.get_node_or_null("AcousticBarrierVFX") != null, "марионетка: AcousticBarrierVFX ЕСТЬ (поправка 1)")
	_ck(puppet.get_node_or_null("Ragdoll") != null, "марионетка: Ragdoll ЕСТЬ (смерть чужого видна)")

	# Слой 3 (логика): у всех.
	_ck(puppet.get_node_or_null("StanceComponent") != null, "марионетка: StanceComponent есть (логика)")
	_ck(puppet.get_node_or_null("BardFlowComponent") != null, "марионетка: BardFlowComponent есть (логика)")
	_ck(puppet.get_node_or_null("BardGrooveComponent") != null, "марионетка: BardGrooveComponent есть (логика)")

	# Слой 1 (локальный): у марионетки НИЧЕГО из этого.
	_ck(puppet.get_node_or_null("LocalPlayerRig") == null, "марионетка: LocalPlayerRig НЕТ")
	_ck(puppet.get_node_or_null("ActionBar") == null, "марионетка: ActionBar НЕТ")
	_ck(puppet.get_node_or_null("SkillMenu") == null, "марионетка: SkillMenu НЕТ")
	_ck(puppet.get_node_or_null("AimAssist") == null, "марионетка: AimAssist НЕТ")
	_ck(puppet.get_node_or_null("BardFlowUI") == null, "марионетка: BardFlowUI НЕТ")
	_ck(puppet.get_node_or_null("BardGrooveUI") == null, "марионетка: BardGrooveUI НЕТ")
	_ck(puppet.get_node_or_null("PlayerHUD") == null, "марионетка: HUD НЕТ")

	# ── 2) Локальный входит ВТОРЫМ и забирает камеру ─────────────────────
	var local := (load("res://Scenes/player.tscn") as PackedScene).instantiate()
	local.name = "Local"
	root.add_child(local)
	await process_frame
	await process_frame

	_ck(root.get_camera_3d() == local.get("camera"), "локальный: make_current — рендер его камерой")
	_ck(local.get("spring_arm") != null, "локальный: spring_arm жив")
	_ck(local.get("_cam_rig") != null, "локальный: CameraRig создан")
	_ck(int(local.get("_arm_mask")) != 0 or local.get("_cam_rig") != null, "локальный: arm_mask прокинут")
	_ck(not local.is_processing_input(), "контроллер: корень БЕЗ input-обработки (ввод только в PlayerInput)")
	_ck(local.get_node_or_null("PlayerHUD") != null, "локальный: HUD есть")
	_ck(local.get_node_or_null("ActionBar") != null, "локальный: ActionBar есть")
	_ck(local.get_node_or_null("SkillMenu") != null, "локальный: SkillMenu есть")
	_ck(local.get_node_or_null("BardFlowUI") != null, "локальный: BardFlowUI есть")
	_ck(local.get_node_or_null("BardGrooveUI") != null, "локальный: BardGrooveUI есть")
	_ck(local.get_node_or_null("ManaStanceVFX") != null, "локальный: ManaStanceVFX есть (слой 2)")
	_ck(local.get_node_or_null("AcousticBarrierVFX") != null, "локальный: AcousticBarrierVFX есть (слой 2)")
	var rig = local.get_node_or_null("LocalPlayerRig")
	_ck(rig != null and rig.get_node_or_null("PlayerInput") != null,
			"локальный: LocalPlayerRig/PlayerInput существует")

	# ── 3) Синтетическая мышь вращает ТОЛЬКО локального ──────────────────
	var pi = rig.get_node("PlayerInput")
	_ck(pi.is_processing_input() and pi.is_processing_unhandled_input(),
			"PlayerInput: _input/_unhandled_input активны")
	# ФИКС 1 (06-ответ 28.11.26): тело НИКЕМ не крутится напрямую — мышь пишет
	# угол в PlayerInput.input_yaw; тело получает yaw только через proxy.yaw
	# в _simulate (оффлайн — на ближайшем физ-тике).
	var yaw_before: float = pi.input_yaw
	pi.apply_mouse_motion(Vector2(200, 0))
	await process_frame
	_ck(absf(pi.input_yaw - yaw_before) > 0.05, "мышь крутит input_yaw ЛОКАЛЬНОГО")
	await physics_frame
	await physics_frame
	_ck(absf(wrapf(local.rotation.y - pi.input_yaw, -PI, PI)) < 0.05,
			"тело локального следует за proxy.yaw (_simulate)")
	_ck(puppet.rotation.y == 0.0, "мышь НЕ крутит марионетку")

	# ── 4) Esc-маршрут стойки жив (через PlayerInput, не через логику) ──
	var esc := InputEventKey.new()
	esc.keycode = KEY_ESCAPE
	esc.pressed = true
	pi._handle_escape(esc) # стойка неактивна — тихий no-op, не должен падать
	_ck(true, "Esc-маршрут PlayerInput не падает (стойка неактивна)")

	# ── 5) Каст марионетки невозможен, локальный кастует ─────────────────
	_ck(puppet.use_skill("fireball") == false, "марионетка: use_skill отклонён (guard local_control)")
	local.unlocked_skills["fireball"] = true
	var cast_ok: bool = local.use_skill("fireball")
	_ck(cast_ok, "локальный: use_skill прошёл (оффлайн полный каст)")

	print("NET INPUT ISOLATION GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)
