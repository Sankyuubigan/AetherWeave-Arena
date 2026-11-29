extends SceneTree
## Гейты PRP Фаза 5 (SkinRig, спец п.2):
##   5.1 — структура ригов Scenes/Skins/player_skin_<name>.tscn: корень ровно
##       Node3D, сокеты Socket_HandR/HandL/Head на живых костях, в поддереве
##       НЕТ Camera3D/CharacterBody3D/CollisionShape3D/AnimationPlayer/скриптов.
##       player.tscn инстансит риг как PlayerModel, AnimationPlayer глядит на него.
##   5.2 — PlayerBuilder.set_skin: два рига по очереди на живого игрока —
##       инстанс нужного рига, 3 сокета, модификаторы скелета переехали,
##       CastIK перепривязан, анимации играют на новом скелете (кость Hips
##       движется в Run), player.tscn не изменился (MD5), чужой скин → false.
## EXIT 0 = ALL PASS.

const RIG_DIR := "res://Scenes/Skins/"
const SKINS := ["Ch24_nonPBR", "Ch45_nonPBR"]
const SOCKETS := ["Socket_HandR", "Socket_HandL", "Socket_Head"]
const PLAYER_SCENE := "res://Scenes/player.tscn"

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
	await process_frame
	Engine.max_fps = 60
	print("=== PROBE: SkinRig и смена скинов ===")
	for s in SKINS:
		_check_rig(s)
	_check_player_scene()
	await _run_swap()
	print("SKIN RIG GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

## ── 5.1: структура рига ──────────────────────────────────────────────────────

func _check_rig(skin: String) -> void:
	var path := RIG_DIR + "player_skin_%s.tscn" % skin
	if not ResourceLoader.exists(path):
		_ck(false, "риг существует: " + path)
		return
	var rig: Node = (load(path) as PackedScene).instantiate()
	_ck(rig != null and rig.get_class() == "Node3D",
			"%s: корень ровно Node3D" % skin)
	var skel := _find_skel(rig)
	for sname in SOCKETS:
		var sock := _find(rig, sname)
		var on_bone := false
		if sock != null and sock is BoneAttachment3D and skel != null:
			var bn := String(sock.get("bone_name"))
			on_bone = bn != "" and skel.find_bone(bn) != -1
		_ck(on_bone, "%s: сокет %s на живой кости" % [skin, sname])
	var banned := 0
	var scripted := 0
	for n in _all_nodes(rig):
		if n is Camera3D or n is CharacterBody3D or n is CollisionShape3D or n is AnimationPlayer:
			banned += 1
		if n.get_script() != null:
			scripted += 1
	_ck(banned == 0, "%s: нет камеры/тела/коллизии/AnimationPlayer" % skin)
	_ck(scripted == 0, "%s: нет скриптов в риге" % skin)
	rig.free()

## ── player.tscn: инстанс рига + AnimationPlayer глядит на PlayerModel ────────

func _check_player_scene() -> void:
	var inst: Node = (load(PLAYER_SCENE) as PackedScene).instantiate()
	var model: Node = inst.get_node_or_null("GraphicsWrapper/PlayerModel")
	var is_rig := model != null and String(model.scene_file_path).begins_with(RIG_DIR)
	_ck(is_rig, "player.tscn: PlayerModel — инстанс SkinRig (%s)"
			% (String(model.scene_file_path) if model else "нет узла"))
	var ap: Node = inst.get_node_or_null("GraphicsWrapper/AnimationPlayer")
	var ok := ap != null and model != null \
			and ap.get_node_or_null(NodePath("../PlayerModel")) == model
	_ck(ok, "player.tscn: AnimationPlayer указывает на PlayerModel")
	inst.free()

## ── 5.2: смена скинов живому игроку ──────────────────────────────────────────

func _run_swap() -> void:
	var md5_before := FileAccess.get_md5(PLAYER_SCENE)
	var player: Node = (load(PLAYER_SCENE) as PackedScene).instantiate()
	player.set("local_control", false)
	root.add_child(player)
	var t0 := Time.get_ticks_msec()
	while player.get_node_or_null("SpellCasterComponent") == null \
			and Time.get_ticks_msec() - t0 < 10000:
		await process_frame
	_ck(player.get_node_or_null("SpellCasterComponent") != null,
			"живой игрок заспавнился (PlayerBuilder.build отработал)")

	# Ждём, пока аним-компонент создаст модификаторы скелета (lean/hand/aim) —
	# их переезд при подмене и проверяем.
	var skel0 := _find_skel(player.get_node_or_null("GraphicsWrapper/PlayerModel"))
	var t1 := Time.get_ticks_msec()
	while skel0 != null and _mods_on(skel0) == 0 and Time.get_ticks_msec() - t1 < 5000:
		await process_frame
		skel0 = _find_skel(player.get_node_or_null("GraphicsWrapper/PlayerModel"))
	_ck(skel0 != null and _mods_on(skel0) >= 2,
			"аним-компонент создал модификаторы скелета")

	for skin in SKINS:
		await _swap_and_check(player, skin)

	_ck(not PlayerBuilder.set_skin(player, "NoSuchSkin_XX"),
			"несуществующий скин → false")
	_ck(md5_before == FileAccess.get_md5(PLAYER_SCENE),
			"player.tscn не изменился (MD5 до/после)")
	player.queue_free()

func _swap_and_check(player: Node, skin: String) -> void:
	var ok: bool = PlayerBuilder.set_skin(player, skin)
	_ck(ok, "set_skin(%s) → true" % skin)
	if not ok:
		return
	var model: Node = player.get_node_or_null("GraphicsWrapper/PlayerModel")
	_ck(model != null and String(model.scene_file_path).ends_with("player_skin_%s.tscn" % skin),
			"%s: PlayerModel — инстанс нужного рига" % skin)
	var socks := 0
	for sname in SOCKETS:
		if _find(model, sname) != null:
			socks += 1
	_ck(socks == SOCKETS.size(), "%s: все 3 сокета на месте" % skin)

	var skel := _find_skel(model)
	var mods := 0
	if skel != null:
		mods = _mods_on(skel)
	_ck(mods >= 2, "%s: модификаторы скелета переехали (%d шт.)" % [skin, mods])

	var ik_skel: Skeleton3D = null
	var sc: Node = player.get_node_or_null("SpellCasterComponent")
	if sc != null:
		var ik: Node = sc.get_node_or_null("CastIK")
		if ik != null:
			ik_skel = ik.get("skeleton")
	_ck(ik_skel != null and skel != null and ik_skel == skel,
			"%s: CastIK указывает на новый скелет" % skin)

	if skel == null:
		_ck(false, "%s: скелет не найден" % skin)
		return
	# Анимации играют на новом скелете: дерево локо выключаем (оно водит
	# стейтами по скорости — у марионетки всегда Idle) и играем Run напрямую.
	var ap: AnimationPlayer = player.get_node_or_null("GraphicsWrapper/AnimationPlayer")
	var hips := skel.find_bone("mixamorig_Hips")
	if ap == null or hips == -1:
		_ck(false, "%s: нет AnimationPlayer/кости Hips" % skin)
		return
	var tree: Node = player.get_node_or_null("GraphicsWrapper/AnimationTree")
	if tree != null:
		tree.set("active", false)
	# Вторая подмена: play() той же анимации на доигравшем плеере НЕ
	# перезапускает её (застряла на последнем кадре = 0 движения) — стоп
	# возвращает скелет в rest и ставит клип с начала. Амплитуда Hips за
	# окно надёжнее одной дельты позы (та зависит от фазы клипа).
	# Дерево локо ищем ПО ТИПУ: comp создаёт его без имени → Godot даёт
	# «@AnimationTree@ID», поиск по имени «AnimationTree» тихо не находит.
	for c in player.get_node("GraphicsWrapper").get_children():
		if c is AnimationTree:
			c.set("active", false)
	ap.stop()
	ap.play("Run")
	var lo := 1e9
	var hi := -1e9
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 1200:
		await physics_frame
		var y := skel.get_bone_global_pose(hips).origin.y
		lo = minf(lo, y)
		hi = maxf(hi, y)
	_ck(hi - lo > 0.01,
			"%s: анимация играет на новом скелете (амплитуда Hips %.3f м)" % [skin, hi - lo])

## ── утилиты ──────────────────────────────────────────────────────────────────

func _mods_on(skel: Skeleton3D) -> int:
	var n := 0
	for c in skel.get_children():
		if c is SkeletonModifier3D:
			n += 1
	return n

func _all_nodes(node: Node) -> Array:
	var out: Array = [node]
	for c in node.get_children():
		out.append_array(_all_nodes(c))
	return out

func _find(node: Node, nm: String) -> Node:
	if node.name == nm:
		return node
	for c in node.get_children():
		var r := _find(c, nm)
		if r != null:
			return r
	return null

func _find_skel(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node
	for c in node.get_children():
		var r := _find_skel(c)
		if r != null:
			return r
	return null
