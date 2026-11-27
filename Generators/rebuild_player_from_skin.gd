extends SceneTree

var skin_name: String
var mode := "player"  # player | enemy (скины врагов, заказ юзера 18.11.26)
var skin_dir: String
var raw_fbx: String
var godot_exe: String
var tex_count: int = 0
var model_parent := "res://Graphics/PlayerModel/"

func _init():
	parse_args()

	if mode == "enemy":
		model_parent = "res://Graphics/EnemyModel/"
	skin_dir = "%s%s/" % [model_parent, skin_name]
	raw_fbx = "%sraw/%s.fbx" % [model_parent, skin_name]
	godot_exe = OS.get_executable_path()

	ensure_skin_dir()

	print("Loading FBX via FBXDocument...")
	var model_root = load_fbx_direct(raw_fbx)
	if not model_root:
		print("ERROR: cannot load %s" % raw_fbx)
		quit(1)

	if tex_count > 0 and not webps_are_imported():
		print("WebP not yet imported. Running Editor --import...")
		run_editor_import()
		print("Re-checking WebP import after --import...")
		if not webps_are_imported():
			print("WARNING: WebP still not importable. Building with embedded textures (large .tscn).")
			print("  Open project in Godot Editor once to fix, then re-run.")
		else:
			print("WebP imported! Reloading FBX to build compact scene...")
			model_root.queue_free()
			model_root = load_fbx_direct(raw_fbx)
			if not model_root:
				print("ERROR: cannot reload %s" % raw_fbx)
				quit(1)

	if mode == "enemy":
		build_enemy_scene(model_root)
	else:
		# Сетевой SkinRig (SPEC §В2): отдельный ЧИСТЫЙ визуальный префаб —
		# только модель/скелет/анимации/сокеты, без CharacterBody3D и геймплея.
		# Строим ДО player.tscn: player.tscn забирает model_root себе в дерево,
		# а риг делаем из копии (меши/скины — общие .res, вес не растёт).
		build_skin_rig(model_root.duplicate())
		build_player_scene(model_root)
	clean_old_png()
	print("Done! Skin '%s' ready." % [skin_name])
	quit()


func parse_args():
	skin_name = "Ch24_nonPBR"
	mode = "player"
	var positional: Array[String] = []
	for arg in OS.get_cmdline_args():
		var trimmed = arg.trim_suffix(".fbx").strip_edges()
		if trimmed.is_empty() or trimmed.length() < 2:
			continue
		if trimmed.begins_with("res:") or trimmed.begins_with("-"):
			continue
		if trimmed.ends_with(".gd"):
			continue
		if trimmed.to_lower() in ["headless", "editor"]:
			continue
		positional.append(trimmed)
	if positional.size() > 0:
		skin_name = positional[0]
	if positional.size() > 1 and positional[1] in ["player", "enemy"]:
		mode = positional[1]


func ensure_skin_dir():
	var parent = DirAccess.open(model_parent)
	if parent and not parent.dir_exists(skin_name):
		parent.make_dir(skin_name)
		print("Created: %s" % skin_dir)


func webps_are_imported() -> bool:
	var dir = DirAccess.open(skin_dir)
	if not dir:
		return false
	dir.list_dir_begin()
	var file = dir.get_next()
	while file != "":
		if file.ends_with(".webp"):
			var full = skin_dir + file
			var tex = load(full)
			if tex:
				return true
		file = dir.get_next()
	dir.list_dir_end()
	return false


func run_editor_import():
	var project_path = ProjectSettings.globalize_path("res://")
	var err = OS.execute(godot_exe, ["--path", project_path, "--import"], [], true)
	if err != OK:
		print("WARNING: OS.execute for --import returned error code %d" % err)


# ─── FBXDocument ────────────────────────────────────────────────────

func load_fbx_direct(path: String) -> Node:
	var fbx_doc = FBXDocument.new()
	if not fbx_doc:
		print("FBXDocument not available in this Godot build")
		return null

	var state = FBXState.new()
	state.base_path = ProjectSettings.globalize_path(path.get_base_dir())

	var err = fbx_doc.append_from_file(path, state)
	if err != OK:
		print("FBXDocument error: %s" % error_string(err))
		return null

	# Извлекаем встроенные изображения, сохраняем как WebP, заменяем в материалах
	self.tex_count = extract_images_and_replace(state)

	var scene_root = fbx_doc.generate_scene(state)
	if not scene_root:
		print("FBXDocument generated null scene")
		return null

	print("FBX loaded: %s" % scene_root.name)
	dump_node_tree(scene_root, "")
	return scene_root


func extract_images_and_replace(state: FBXState) -> int:
	var images = state.get_images()
	if images.is_empty():
		return 0

	var materials = state.get_materials()
	var count = 0

	for i in images.size():
		var tex = images[i] as Texture2D
		if not tex:
			continue

		var img = tex.get_image()
		if not img:
			continue

		var webp_name = "%s_tex_%d.webp" % [skin_name, i]
		var webp_path = skin_dir + webp_name
		img.save_webp(webp_path, 0.95)
		count += 1
		print("  IMG: %s -> %s" % [tex.resource_path.get_file(), webp_name])

		var new_tex = ResourceLoader.load(webp_path, "Texture2D", ResourceLoader.CACHE_MODE_REPLACE)
		if not new_tex:
			new_tex = ImageTexture.create_from_image(img)

		for mat in materials:
			if not (mat is BaseMaterial3D):
				continue
			replace_in_mat(mat, tex, new_tex)

	return count


func replace_in_mat(mat: BaseMaterial3D, old_tex: Texture2D, new_tex: Texture2D):
	var slots = ["albedo_texture", "normal_texture", "roughness_texture", "metallic_texture", "ao_texture", "emission_texture"]
	for slot in slots:
		var current = mat.get(slot) as Texture2D
		if current == old_tex:
			mat.set(slot, new_tex)
			print("    SET %s" % slot)


func dump_node_tree(node: Node, indent: String):
	var info = node.name
	if node is MeshInstance3D:
		var mi = node as MeshInstance3D
		info += " [MeshInstance3D]"
		if mi.mesh:
			info += " mesh=%s surfaces=%d" % [mi.mesh.resource_name, mi.mesh.get_surface_count()]
			for si in mi.mesh.get_surface_count():
				var m = mi.mesh.surface_get_material(si)
				if m:
					info += " mat%d=%s" % [si, m.resource_name]
	print(indent + info)
	for child in node.get_children():
		dump_node_tree(child, indent + "  ")


# ─── Очистка ────────────────────────────────────────────────────────

func clean_old_png():
	var dir = DirAccess.open(model_parent)
	if not dir:
		return
	dir.list_dir_begin()
	var file = dir.get_next()
	while file != "":
		if file.ends_with(".png") or file.ends_with(".png.import"):
			dir.remove(file)
			print("  CLEAN: removed " + file)
		file = dir.get_next()
	dir.list_dir_end()


# ─── Сборка SkinRig (чистый визуал, SPEC §В2) ──────────────────────
# Контракт: корень Node3D, внутри ТОЛЬКО модель + AnimationPlayer + Marker3D
# сокеты. Никакого CharacterBody3D/CollisionShape3D/Camera3D/геймплей-скриптов —
# иначе PlayerBuilder получит вложенное тело с дублирующимися коллайдерами.
# Сокеты нужны сетевому слою: спавн кастов, крепление оружия, пивот камеры.

func build_skin_rig(model_root: Node):
	if model_root == null:
		print("  WARN: SkinRig — нет модели, пропускаем")
		return

	# Скелет/анимации — до переезда модели в новый корень.
	var skel := find_skeleton_node(model_root)
	var fbx_ap := find_animation_player(model_root)
	if fbx_ap and fbx_ap.get_parent():
		fbx_ap.get_parent().remove_child(fbx_ap)
		fbx_ap.queue_free()

	var rig := Node3D.new()
	rig.name = "PlayerSkinRig"

	model_root.name = "PlayerModel"
	if model_root.get_parent():
		model_root.get_parent().remove_child(model_root)
	rig.add_child(model_root)

	var lib = load("res://Graphics/Animations/shared_animations.res")
	if lib:
		var ap := AnimationPlayer.new()
		ap.name = "AnimationPlayer"
		rig.add_child(ap)
		ap.root_node = NodePath("PlayerModel")
		ap.add_animation_library("", lib)
		print("  SKINRIG: анимации подключены")
	else:
		print("  WARN: SkinRig — shared_animations.res не найден, анимаций нет")

	# Сокеты (SPEC §В2): Marker3D под руками/головой. Кисти — через
	# BoneAttachment3D (следуют за костями), остальные — прямые дети корня.
	if skel:
		for hand_info in [["Socket_HandR", "mixamorig_RightHand"], ["Socket_HandL", "mixamorig_LeftHand"]]:
			var att := BoneAttachment3D.new()
			att.name = hand_info[0]
			att.bone_name = hand_info[1]
			skel.add_child(att)
			att.owner = rig
		# Голова: кость Head, если есть.
		if skel.find_bone("mixamorig_Head") >= 0:
			var head_att := BoneAttachment3D.new()
			head_att.name = "Socket_Head"
			head_att.bone_name = "mixamorig_Head"
			skel.add_child(head_att)
			head_att.owner = rig

	for socket_name in ["Socket_CastOrigin", "Socket_CameraPivot"]:
		var m := Marker3D.new()
		m.name = socket_name
		if socket_name == "Socket_CastOrigin":
			m.position = Vector3(0, 1.4, 0.4)
		else:
			m.position = Vector3(0.7, 1.5, 0)
		rig.add_child(m)
		m.owner = rig

	set_owner_recursive(rig, rig)

	var packed := PackedScene.new()
	packed.pack(rig)
	var rig_path := "res://Scenes/Skins/player_skin_%s.tscn" % skin_name
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://Scenes/Skins"))
	var err := ResourceSaver.save(packed, rig_path)
	if err != OK:
		print("  ERROR: SkinRig не сохранён: %s" % error_string(err))
	else:
		print("  SKINRIG -> " + rig_path)


# ─── Сборка player.tscn ────────────────────────────────────────────

func build_player_scene(model_root: Node):
	# ── Externalize mesh and skin ─────────────────────────────────
	var mesh_instance = find_first_mesh_instance(model_root)
	var mesh_path = skin_dir + skin_name + "_mesh.res"
	var skin_path = skin_dir + skin_name + "_skin.res"

	if mesh_instance and mesh_instance.mesh:
		ResourceSaver.save(mesh_instance.mesh, mesh_path)
		mesh_instance.mesh = load(mesh_path)
		print("  MESH -> " + mesh_path)

	if mesh_instance and mesh_instance.skin:
		ResourceSaver.save(mesh_instance.skin, skin_path)
		mesh_instance.skin = load(skin_path)
		print("  SKIN -> " + skin_path)

	# ── Load shared animation library ──────────────────────────────
	var lib = load("res://Graphics/Animations/shared_animations.res")
	if not lib:
		print("  ERROR: shared_animations.res not found! Run build_animations.gd first.")
		quit(1)
	print("  ANIM: shared_animations.res loaded")

	# Remove any FBX-generated AnimationPlayer from model
	var fbx_ap = find_animation_player(model_root)
	if fbx_ap and fbx_ap.get_parent():
		fbx_ap.get_parent().remove_child(fbx_ap)
		fbx_ap.queue_free()

	# ── Build scene tree ──────────────────────────────────────────
	var root = CharacterBody3D.new()
	root.name = "Player"
	root.set_script(load("res://Logic/PlayerController.gd"))

	var collision = CollisionShape3D.new()
	collision.name = "CollisionShape3D"
	var shape = CapsuleShape3D.new()
	shape.radius = 0.5
	shape.height = 2.0
	collision.shape = shape
	root.add_child(collision)

	var wrapper = Node3D.new()
	wrapper.name = "GraphicsWrapper"
	root.add_child(wrapper)

	model_root.name = "PlayerModel"
	if model_root.get_parent():
		model_root.get_parent().remove_child(model_root)
	wrapper.add_child(model_root)

	# ── Якоря кистей (план каст-анимаций, Шаг 2) ────────────────────
	# BoneAttachment3D — ребёнок Skeleton3D: точки спавна снарядов (инста-каст)
	# и крепления будущего оружия (лазер). CastPoint — маркер для спавна.
	var hand_skel = find_skeleton_node(model_root)
	if hand_skel:
		for hand_info in [["RightHandAnchor", "mixamorig_RightHand"], ["LeftHandAnchor", "mixamorig_LeftHand"]]:
			var anchor = BoneAttachment3D.new()
			anchor.name = hand_info[0]
			anchor.bone_name = hand_info[1]
			hand_skel.add_child(anchor)
			var cast_point = Marker3D.new()
			cast_point.name = "CastPoint"
			anchor.add_child(cast_point)
		print("  ANCHORS: RightHand/LeftHand -> " + str(hand_skel.name))
	else:
		print("  WARN: Skeleton3D не найден — якоря кистей не созданы")

	var ap = AnimationPlayer.new()
	ap.name = "AnimationPlayer"
	wrapper.add_child(ap)
	ap.root_node = NodePath("../PlayerModel")
	ap.add_animation_library("", lib)

	var anim_comp = Node.new()
	anim_comp.name = "PlayerAnimationComponent"
	anim_comp.set_script(load("res://Graphics/PlayerAnimationComponent.gd"))
	root.add_child(anim_comp)

	var spring_arm = SpringArm3D.new()
	spring_arm.name = "SpringArm3D"
	spring_arm.position = Vector3(0.7, 1.5, 0)
	spring_arm.spring_length = 3.0
	spring_arm.margin = 0.2
	root.add_child(spring_arm)

	var camera = Camera3D.new()
	camera.name = "Camera3D"
	camera.position = Vector3.ZERO
	spring_arm.add_child(camera)

	var spell_caster = Node.new()
	spell_caster.name = "SpellCasterComponent"
	spell_caster.set_script(load("res://Logic/SpellCasterComponent.gd"))
	root.add_child(spell_caster)

	var canvas = CanvasLayer.new()
	canvas.name = "CrosshairUI"
	root.add_child(canvas)

	var container = CenterContainer.new()
	container.name = "CrosshairContainer"
	container.set_anchors_preset(Control.PRESET_FULL_RECT)
	canvas.add_child(container)

	var cross = ColorRect.new()
	cross.name = "Crosshair"
	cross.custom_minimum_size = Vector2(4, 4)
	cross.color = Color(0.0, 1.0, 0.0)
	container.add_child(cross)

	set_owner_recursive(root, root)

	var packed = PackedScene.new()
	packed.pack(root)
	ResourceSaver.save(packed, "res://Scenes/player.tscn")
	print("Player scene saved!")


func set_owner_recursive(node: Node, owner_node: Node):
	if node == owner_node:
		for child in node.get_children():
			set_owner_recursive(child, owner_node)
		return
	node.owner = owner_node
	for child in node.get_children():
		set_owner_recursive(child, owner_node)


# ─── Сборка enemy_<skin>.tscn (режим enemy) ─────────────────────────
# Тело врага: CharacterBody3D БЕЗ скрипта — поведение (HellMeleeEnemy/
# HellRangedEnemy) вешает HellArena при спавне set_script'ом: одно поведение
# = один скин (заказ юзера 18.11.26). Капсула r=0.45/h=1.8 c офсетом 0.9 —
# как у капсульного фолбэка HellEnemyBase (рэгдолл-кукла считает низ по ней же).
# Камера/крестик/SpellCaster игроку — НЕ копируем.

func build_enemy_scene(model_root: Node):
	var mesh_instance = find_first_mesh_instance(model_root)
	var mesh_path = skin_dir + skin_name + "_mesh.res"
	var skin_path = skin_dir + skin_name + "_skin.res"

	if mesh_instance and mesh_instance.mesh:
		ResourceSaver.save(mesh_instance.mesh, mesh_path)
		mesh_instance.mesh = load(mesh_path)
		print("  MESH -> " + mesh_path)

	if mesh_instance and mesh_instance.skin:
		ResourceSaver.save(mesh_instance.skin, skin_path)
		mesh_instance.skin = load(skin_path)
		print("  SKIN -> " + skin_path)

	var lib = load("res://Graphics/Animations/shared_animations.res")
	if not lib:
		print("  ERROR: shared_animations.res not found! Run build_animations.gd first.")
		quit(1)

	var fbx_ap = find_animation_player(model_root)
	if fbx_ap and fbx_ap.get_parent():
		fbx_ap.get_parent().remove_child(fbx_ap)
		fbx_ap.queue_free()

	var root = CharacterBody3D.new()
	root.name = "EnemySkin"

	var collision = CollisionShape3D.new()
	collision.name = "CollisionShape3D"
	var shape = CapsuleShape3D.new()
	shape.radius = 0.45
	shape.height = 1.8
	collision.shape = shape
	collision.position.y = 0.9
	root.add_child(collision)

	var wrapper = Node3D.new()
	wrapper.name = "GraphicsWrapper"
	root.add_child(wrapper)

	model_root.name = "EnemyModel"
	if model_root.get_parent():
		model_root.get_parent().remove_child(model_root)
	wrapper.add_child(model_root)

	var ap = AnimationPlayer.new()
	ap.name = "AnimationPlayer"
	wrapper.add_child(ap)
	ap.root_node = NodePath("../EnemyModel")
	ap.add_animation_library("", lib)

	var anim_comp = Node.new()
	anim_comp.name = "EnemyAnimComponent"
	anim_comp.set_script(load("res://Graphics/EnemyAnimComponent.gd"))
	root.add_child(anim_comp)

	set_owner_recursive(root, root)

	var packed = PackedScene.new()
	packed.pack(root)
	var scene_path = "res://Scenes/enemy_%s.tscn" % skin_name.replace(" ", "_")
	ResourceSaver.save(packed, scene_path)
	print("Enemy scene saved: " + scene_path)


static func find_skeleton_node(node: Node) -> Skeleton3D:
	if not node:
		return null
	if node is Skeleton3D:
		return node
	for c in node.get_children():
		var r = find_skeleton_node(c)
		if r:
			return r
	return null

static func find_animation_player(node: Node) -> AnimationPlayer:
	if not node:
		return null
	if node is AnimationPlayer:
		return node
	for c in node.get_children():
		var r = find_animation_player(c)
		if r:
			return r
	return null

static func find_first_mesh_instance(node: Node) -> MeshInstance3D:
	if not node:
		return null
	if node is MeshInstance3D:
		return node
	for c in node.get_children():
		var r = find_first_mesh_instance(c)
		if r:
			return r
	return null
