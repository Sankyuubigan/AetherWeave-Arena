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
		# SkinRig (PRP Шаг 5.1): ЧИСТЫЙ визуальный префаб — Node3D + скелет +
		# меш + сокеты, без CharacterBody3D/Camera3D/геймплей-скриптов и без
		# AnimationPlayer (источник анимаций остаётся в player.tscn).
		# Меш/скин — внешние .res ДО упаковки, иначе .tscn встраивает FBX-меш.
		normalize_mixamo_bones(model_root)
		externalize_mesh_and_skin(model_root)
		build_skin_rig(model_root)
		build_player_scene()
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

## Миксамо-префикс: некоторые FBX-экспорты идут с костями "mixamorig1_*",
## а общая библиотека анимаций (build_animations.gd) хранит треки "mixamorig_*".
## Без нормализации анимации не двигают скелет (T-поза в игре) и
## BoneAttachment-сокеты не биндятся. Правим И имена костей скелета,
## И имена биндов скина (скин ссылается на кости ПО ИМЕНИ). ДО экстернализации.
func normalize_mixamo_bones(model_root: Node):
	var skel := find_skeleton_node(model_root)
	if skel == null:
		return
	var renamed := 0
	for i in skel.get_bone_count():
		var bn := skel.get_bone_name(i)
		if bn.begins_with("mixamorig1_"):
			skel.set_bone_name(i, "mixamorig_" + bn.substr("mixamorig1_".length()))
			renamed += 1
	print("  BONES normalized: %d renamed (mixamorig1_ -> mixamorig_)" % renamed)
	var mi := find_first_mesh_instance(model_root)
	if mi and mi.skin:
		var binds := 0
		for j in mi.skin.get_bind_count():
			var bname := mi.skin.get_bind_name(j)
			if bname.begins_with("mixamorig1_"):
				mi.skin.set_bind_name(j, "mixamorig_" + bname.substr("mixamorig1_".length()))
				binds += 1
		print("  SKIN binds normalized: %d" % binds)


func build_skin_rig(model_root: Node):
	if model_root == null:
		print("  WARN: SkinRig — нет модели, пропускаем")
		return

	# FBX-корень САМ становится корнем рига: в player.tscn инстанс
	# переименовывается в "PlayerModel", и пути анимационных треков
	# (root_node "../PlayerModel") совпадают со старой встроенной моделью.
	# FBX-AnimationPlayer не пакуем — источник анимаций в player.tscn.
	var fbx_ap := find_animation_player(model_root)
	if fbx_ap and fbx_ap.get_parent():
		fbx_ap.get_parent().remove_child(fbx_ap)
		fbx_ap.queue_free()

	var skel := find_skeleton_node(model_root)

	# Сокеты (SPEC §В2): кисти/голова — BoneAttachment3D (следуют за костями),
	# точка каста/пивот камеры — Marker3D прямые дети корня рига.
	for socket_info in [["Socket_HandR", "mixamorig_RightHand"],
			["Socket_HandL", "mixamorig_LeftHand"], ["Socket_Head", "mixamorig_Head"]]:
		if skel == null or skel.find_bone(socket_info[1]) < 0:
			print("  WARN: кость %s не найдена — сокет %s не создан"
					% [socket_info[1], socket_info[0]])
			continue
		var att := BoneAttachment3D.new()
		att.name = socket_info[0]
		att.bone_name = socket_info[1]
		skel.add_child(att)

	for socket_name in ["Socket_CastOrigin", "Socket_CameraPivot"]:
		var m := Marker3D.new()
		m.name = socket_name
		if socket_name == "Socket_CastOrigin":
			m.position = Vector3(0, 1.4, 0.4)
		else:
			m.position = Vector3(0.7, 1.5, 0)
		model_root.add_child(m)

	set_owner_recursive(model_root, model_root)
	# Корень рига должен иметь имя: без него player.tscn ссылается на
	# безымянную сцену, а отладка дерева визуала ломается (28.11.26).
	model_root.name = "PlayerModel"
	dump_node_tree(model_root, "  SKINRIG: ")

	var packed := PackedScene.new()
	packed.pack(model_root)
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://Scenes/Skins"))
	var err := ResourceSaver.save(packed, rig_path())
	if err != OK:
		print("  ERROR: SkinRig не сохранён: %s" % error_string(err))
	else:
		print("  SKINRIG -> " + rig_path())


func rig_path() -> String:
	return "res://Scenes/Skins/player_skin_%s.tscn" % skin_name


func externalize_mesh_and_skin(model_root: Node):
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


# ─── Сборка player.tscn ────────────────────────────────────────────

func build_player_scene():
	# ── Load shared animation library ──────────────────────────────
	var lib = load("res://Graphics/Animations/shared_animations.res")
	if not lib:
		print("  ERROR: shared_animations.res not found! Run build_animations.gd first.")
		quit(1)
	print("  ANIM: shared_animations.res loaded")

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

	# Модель — ИНСТАНС SkinRig (PRP Шаг 5.1): player.tscn ссылается на
	# Scenes/Skins/player_skin_<name>.tscn вместо встроенной модели. Смена
	# скина = подмена одного узла (PlayerBuilder.set_skin), не пересборка.
	var rig_scene: PackedScene = load(rig_path())
	if rig_scene == null:
		print("  ERROR: SkinRig не найден: " + rig_path())
		quit(1)
	var rig_instance: Node3D = rig_scene.instantiate()
	rig_instance.name = "PlayerModel"
	wrapper.add_child(rig_instance)
	print("  SKIN INSTANCED: " + rig_path())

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

	set_owner_recursive(root, root, rig_instance)

	var packed = PackedScene.new()
	packed.pack(root)
	ResourceSaver.save(packed, "res://Scenes/player.tscn")
	print("Player scene saved!")


func set_owner_recursive(node: Node, owner_node: Node, skip: Node = null):
	# skip: сам узел получает owner (иначе pack его не сохранит), но его
	# ПОДДЕРЕВО не трогается — там owner уже стоит от instantiate().
	# Перезапись owner внутренних детей инстанса на корень player-сцены
	# заставляла pack() сохранять их ЯВНЫМИ узлами → при загрузке контент
	# инстанса + явные узлы = ДВОЙНОЙ Skeleton3D (битый origin кастов —
	# баг юзера 28.11.26 «скиллы летят со спавна»).
	if node != owner_node:
		node.owner = owner_node
	if node == skip:
		return
	for child in node.get_children():
		set_owner_recursive(child, owner_node, skip)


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
