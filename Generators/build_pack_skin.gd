extends SceneTree
## Генератор скинов пака "Modular Character Outfits - Fantasy".
## Собирает скин: outfit-FBX (UE-риг, 65 костей) + голова/глаза/брови из base-body-FBX.
## Текстуры — Image.load_from_file + S3TC + ImageTexture + ResourceSaver (.res, без --import).
## Запуск: -s res://Generators/build_pack_skin.gd -- <skin_id>|all

const PACK := "res://Graphics/PlayerModel/raw/Modular Character Outfits - Fantasy/"
const OUT := "res://Graphics/PlayerModelLocal/"
const TEX := OUT + "tex/"
const SKIN_SCENE := "res://Scenes/Skins/player_skin_%s.tscn"

# skin_id -> [outfit_fbx, body_fbx, outfit_tex, gender, hair_n]
const SKINS := {
	"knight_male":   ["Male_Knight.fbx",   "Superhero_Male_FullBody.fbx",   "Knight", "Male",   "1"],
	"knight_female": ["Female_Knight.fbx", "Superhero_Female_FullBody.fbx", "Knight", "Female", "2"],
	"noble_male":    ["Male_Noble.fbx",    "Superhero_Male_FullBody.fbx",   "Noble",  "Male",   "1"],
	"noble_female":  ["Female_Noble.fbx",  "Superhero_Female_FullBody.fbx", "Noble",  "Female", "2"],
	"wizard_male":   ["Male_Wizard.fbx",   "Superhero_Male_FullBody.fbx",   "Wizard", "Male",   "1"],
	"wizard_female": ["Female_Wizard.fbx", "Superhero_Female_FullBody.fbx", "Wizard", "Female", "2"],
}

var _tex_cache := {}

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var which := args[0] if args.size() > 0 else "all"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(TEX))
	var ids: Array = SKINS.keys() if which == "all" else [which]
	for id in ids:
		if not SKINS.has(id):
			print("UNKNOWN skin: ", id)
			continue
		print("=== BUILD ", id, " ===")
		_build(id)
	quit(0)

func _build(id: String) -> void:
	var cfg: Array = SKINS[id]
	var outfit_fbx: String = PACK + "FantasyOutfits/FBX/Outfits/" + str(cfg[0])
	var body_fbx: String = PACK + "BaseCharacters/FBX/" + str(cfg[1])
	var outfit_tex: String = cfg[2]
	var gender: String = cfg[3]
	var hair_n: String = cfg[4]

	var outfit_root := _load_fbx(outfit_fbx)
	var body_root := _load_fbx(body_fbx)
	if outfit_root == null or body_root == null:
		print("  FAIL load fbx")
		return
	root.add_child(outfit_root)
	root.add_child(body_root)

	var skel := _find_skel(outfit_root)
	if skel == null:
		print("  FAIL: no Skeleton3D in outfit")
		return
	var body_skel := _find_skel(body_root)
	if body_skel == null:
		print("  FAIL: no Skeleton3D in body")
		return

	# ПЛОСКАЯ иерархия как у Ch24: PlayerModel/Skeleton3D. Анимационные треки
	# адресуют "Skeleton3D:<кость>", а FBX кладёт между корнем и скелетом
	# Armature с конверсией Z-up→Y-up — запекаем её трансформ в сам скелет,
	# иначе ни один трек не резолвится (проверено probe_anim_ue.gd: pose_changes=NO).
	# Локальные позы мешей тела снимаем ОТНОСИТЕЛЬНО СКЕЛЕТА до _flatten_armature:
	# после снятия лишнего yaw скелет поворачивается, и меши должны ехать вместе с
	# костями (сохраняется локальный трансформ), а не оставаться в старом мире —
	# иначе у головы/глаз/тела появляется ложный локальный Ry(180).
	var body_local: Array = []
	for mi in _meshes(body_root):
		body_local.append([mi, skel.global_transform.affine_inverse() * mi.global_transform])

	_flatten_armature(skel, outfit_root)

	# Материалы outfit-мешей
	for mi in _meshes(outfit_root):
		_assign_material(mi, outfit_tex, gender, hair_n)

	# Переносим меши тела (голова/глаза/брови) на скелет outfit с сохранением
	# их положения в скелетном пространстве (кость-относительно, не мир-относительно)
	for entry in body_local:
		var mi: MeshInstance3D = entry[0]
		mi.reparent(skel, false)
		_rebind_body_mesh(mi, entry[1], skel, body_skel)
		_assign_material(mi, outfit_tex, gender, hair_n)

	# Сокеты
	for pair in [["Socket_HandR", "hand_r"], ["Socket_HandL", "hand_l"], ["Socket_Head", "Head"]]:
		if skel.find_bone(pair[1]) < 0:
			print("  WARN: bone ", pair[1], " not found")
			continue
		var att := BoneAttachment3D.new()
		att.name = pair[0]
		att.bone_name = pair[1]
		skel.add_child(att)
	for sn in ["Socket_CastOrigin", "Socket_CameraPivot"]:
		var m := Marker3D.new()
		m.name = sn
		m.position = Vector3(0, 1.4, 0.4) if sn == "Socket_CastOrigin" else Vector3(0.7, 1.5, 0)
		outfit_root.add_child(m)

	# Внешние ресурсы: меши + skin
	var skin_dir := OUT + id + "/"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(skin_dir))
	var idx := 0
	for mi in _meshes(outfit_root):
		if mi.mesh:
			var mp := skin_dir + "mesh_%d.res" % idx
			ResourceSaver.save(mi.mesh, mp, ResourceSaver.FLAG_COMPRESS)
			mi.mesh = load(mp)
		if mi.skin:
			var sp := skin_dir + "skin_%d.res" % idx
			ResourceSaver.save(mi.skin, sp)
			mi.skin = load(sp)
		idx += 1

	outfit_root.name = "PlayerModel"
	_set_owner(outfit_root, outfit_root)
	var packed := PackedScene.new()
	packed.pack(outfit_root)
	var err := ResourceSaver.save(packed, SKIN_SCENE % id)
	print("  SCENE -> ", SKIN_SCENE % id, " err=", err, " meshes=", idx)

func _load_fbx(path: String) -> Node:
	var doc = FBXDocument.new()
	var state = FBXState.new()
	state.base_path = ProjectSettings.globalize_path(path.get_base_dir())
	var err = doc.append_from_file(path, state)
	if err != OK:
		print("  FBX FAIL ", path, ": ", error_string(err))
		return null
	var scene = doc.generate_scene(state)
	if scene == null:
		print("  generate_scene FAIL ", path)
		return null
	var ap := scene.find_children("*", "AnimationPlayer", true, false)
	for a in ap:
		a.get_parent().remove_child(a)
		a.queue_free()
	return scene

func _find_skel(n: Node) -> Skeleton3D:
	var arr := n.find_children("*", "Skeleton3D", true, false)
	return arr[0] if arr.size() > 0 else null

## t_0176: перепривязка меша тела на outfit-скелет + вжатие под одежду.
## Диагноз (temp/probe4.gd, срезы радиусов тело vs одежда в bind-позе): полный
## меш тела SuperHero_* рендерится поверх одежды и торчит наружу на 1.5–6 см
## (бёдра/таз, грудь). В UE тело под одеждой не рендерится; здесь вжимаем
## вершины тела к их доминирующей кости и пересобираем Skin с bind-позами
## outfit-скелета (bind = inv(outfit_rest)), чтобы тело деформировалось точно
## как одежда. Вершины запекаются в outfit-skeleton space: v_os = xf * v,
## mi.transform = IDENTITY. Открытые зоны (голова, кисти, пальцы) не вжимаются.
func _rebind_body_mesh(mi: MeshInstance3D, xf: Transform3D, skel: Skeleton3D, body_skel: Skeleton3D) -> void:
	if mi.mesh == null or mi.skin == null:
		mi.transform = xf
		return
	var old_skin := mi.skin
	# Новый Skin — в порядке костей outfit-скелета: bind = inv(global_rest).
	# ARRAY_BONES меша перемапливаем: индекс старого skin -> индекс кости outfit.
	var new_skin := Skin.new()
	var bone_rest := {}  # bone_name -> global rest в outfit-скелете
	for oi in skel.get_bone_count():
		var rest := skel.get_bone_global_rest(oi)
		bone_rest[skel.get_bone_name(oi)] = rest
		new_skin.add_bind(oi, rest.affine_inverse())
	var remap := {}  # old bind idx -> outfit bone idx
	var pelvis_idx := skel.find_bone("pelvis")
	for i in old_skin.get_bind_count():
		var bname: StringName = body_skel.get_bone_name(old_skin.get_bind_bone(i))
		var oi := skel.find_bone(bname)
		remap[i] = oi if oi >= 0 else pelvis_idx
	var new_mesh := ArrayMesh.new()
	for si in mi.mesh.get_surface_count():
		var arrays := mi.mesh.surface_get_arrays(si)
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		# Тип/stride костей у FBX-мешей разный: тело — PackedInt32Array x8 влияний,
		# мелкие меши (глаза/волосы) могут быть PackedByteArray x4. Сохраняем
		# исходный тип Variant как есть (probe7: roundtrip int32 работает, а
		# принудительный PackedInt32Array ломал byte-меши в add_surface_from_arrays).
		var bones = arrays[Mesh.ARRAY_BONES]
		var weights = arrays[Mesh.ARRAY_WEIGHTS]
		var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
		var tangents: PackedFloat32Array = arrays[Mesh.ARRAY_TANGENT]
		var has_tangent := tangents.size() == verts.size() * 4
		var has_normal := normals.size() == verts.size()
		var stride := 0
		if bones != null and verts.size() > 0 and bones.size() % verts.size() == 0:
			stride = bones.size() / verts.size()
		for vi in verts.size():
			var v := xf * verts[vi]
			if stride > 0 and weights != null and weights.size() >= (vi + 1) * stride:
				var bi := 0
				var bw := -1.0
				for k in stride:
					var w: float = weights[vi * stride + k]
					if w > bw:
						bw = w
						bi = int(bones[vi * stride + k])
					bones[vi * stride + k] = remap.get(int(bones[vi * stride + k]), pelvis_idx)
				var bname: StringName = body_skel.get_bone_name(old_skin.get_bind_bone(bi))
				var f := _shrink_factor(bname)
				# ball_ (пальцы) вжимаем к origin кости foot_: origin самой ball_ у пальцев,
				# вжатие к ней — почти no-op, пальцы noble/wizard торчали из обуви (probe10).
				var oname := bname
				if bname.begins_with("ball_"):
					oname = "foot_" + bname.trim_prefix("ball_")
				if f < 1.0 and bone_rest.has(oname):
					var o: Vector3 = bone_rest[oname].origin
					v = o + (v - o) * f
			verts[vi] = v
			if has_normal:
				normals[vi] = (xf.basis * normals[vi]).normalized()
			if has_tangent:
				var t := Vector3(tangents[vi * 4], tangents[vi * 4 + 1], tangents[vi * 4 + 2])
				t = (xf.basis * t).normalized()
				tangents[vi * 4] = t.x
				tangents[vi * 4 + 1] = t.y
				tangents[vi * 4 + 2] = t.z
		arrays[Mesh.ARRAY_VERTEX] = verts
		if stride > 0:
			arrays[Mesh.ARRAY_BONES] = bones
		if has_normal:
			arrays[Mesh.ARRAY_NORMAL] = normals
		if has_tangent:
			arrays[Mesh.ARRAY_TANGENT] = tangents
		# Custom-слоты FBX (глаза/брови: ARRAY_CUSTOM0 = PackedFloat32Array) движок
		# в add_surface_from_arrays принимает только как PackedByteArray (probe8:
		# roundtrip без изменений падает именно на них) — данные не используются, сбрасываем.
		for ci in range(Mesh.ARRAY_CUSTOM0, Mesh.ARRAY_CUSTOM0 + 4):
			if arrays[ci] != null and not (arrays[ci] is PackedByteArray):
				arrays[ci] = null
		new_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var old_mat = mi.mesh.surface_get_material(si)
		if old_mat and si < new_mesh.get_surface_count():
			new_mesh.surface_set_material(si, old_mat)
	if new_mesh.get_surface_count() == 0:
		print("  WARN rebind: no surfaces for ", mi.name, " — keeping original mesh")
		mi.transform = xf
		return
	mi.mesh = new_mesh
	mi.skin = new_skin
	mi.transform = Transform3D.IDENTITY

## Коэффициент вжатия вершин тела к доминирующей кости (по имени кости).
## Открытые зоны не трогаем: голова (у wizard/noble головы в outfit нет),
## кисти и пальцы. Бёдра торчат сильнее всего (до 6 см) — вжатие 0.78.
func _shrink_factor(bone_name: String) -> float:
	if bone_name == "Head" or bone_name.begins_with("hand_") or "_leaf" in bone_name:
		return 1.0
	if bone_name.begins_with("index_") or bone_name.begins_with("middle_") \
			or bone_name.begins_with("pinky_") or bone_name.begins_with("ring_") \
			or bone_name.begins_with("thumb_"):
		return 1.0
	if bone_name.begins_with("thigh_") or bone_name.begins_with("calf_"):
		return 0.78
	if bone_name.begins_with("foot_") or bone_name.begins_with("ball_"):
		# probe10: мужские стопы торчали из обуви на 0.6–3.1 см при 0.95; при 0.80
		# (и вжатии ball_ к foot_) оставалось до 2.2 см на пальцах — нужно 0.70
		return 0.70
	if bone_name == "neck_01":
		return 0.85
	if bone_name == "spine_03":
		# probe10: верх груди noble_male торчал у горжета на 0.7–2.3 см при 0.82
		return 0.76
	if bone_name.begins_with("clavicle_"):
		# probe10: верх груди noble_male у горжета торчал до 2.2 см (доминанта clavicle_)
		return 0.74
	if bone_name.begins_with("upperarm_") or bone_name.begins_with("lowerarm_"):
		return 0.82
	if bone_name == "pelvis" or bone_name.begins_with("spine_"):
		return 0.82
	return 0.9

## Убрать промежуточный Armature: скелет становится прямым ребёнком корня скина,
## его трансформ = трансформ Armature (Z-up→Y-up), дети скелета едут вместе с ним.
##
## ВАЖНО (t_0057): FBXDocument для UE-пака отдаёт Armature с ЛИШНИМ yaw 180°:
## Ry(180)·Rx(-90) вместо чистого Rx(-90). Модель в итоге смотрит в -Z, а инвариант
## docs/cast_pipeline.md §7.1 требует "при rotation.y = 0 смотрит в +Z" (носок в
## UE-скелете = -Y_src; Rx(-90) даёт -Y -> +Z, лишний Ry(180) разворачивает в -Z).
## Поэтому yaw вокруг мировой Y вычищается: остаётся чистая конверсия осей.
func _flatten_armature(skel: Skeleton3D, root_node: Node) -> void:
	var arm := skel.get_parent()
	if arm == null or arm == root_node:
		return
	var arm_xf: Transform3D = (arm as Node3D).transform if arm is Node3D else Transform3D.IDENTITY
	var skel_xf: Transform3D = skel.transform
	var combined := arm_xf * skel_xf
	var fixed := _strip_yaw(combined)
	if not fixed.is_equal_approx(combined):
		print("  flatten: снят лишний yaw 180° у Armature (euler %s -> %s)" % [
			str(combined.basis.get_euler() * 180.0 / PI), str(fixed.basis.get_euler() * 180.0 / PI)])
	skel.reparent(root_node, false)
	skel.transform = fixed
	arm.get_parent().remove_child(arm)
	arm.queue_free()
	print("  flatten: Armature убран, Skeleton3D -> ", root_node.name,
		" | skel.transform X=", fixed.basis.x, " Y=", fixed.basis.y, " Z=", fixed.basis.z)

## Снять поворот вокруг мировой Y (yaw) с basis трансформа, сохранив наклон осей.
## Знак yaw определяется по вертикали источника (UE: up = +Z_src): api вернёт
## поворот, при котором -Y_src (носок) смотрит в +Z мира, как требует SSOT §7.1.
static func _strip_yaw(t: Transform3D) -> Transform3D:
	var b := t.basis.orthonormalized()
	var nose := -b.y          # -Y_src в мировых координатах (носок/грудь вперёд)
	var yaw := atan2(nose.x, nose.z)
	if absf(yaw) < deg_to_rad(0.5):
		return t
	var fix := Basis(Vector3.UP, -yaw)
	var out := t
	out.basis = fix * t.basis   # левое умножение поворотом сохраняет масштаб
	return out

func _meshes(n: Node) -> Array:
	return n.find_children("*", "MeshInstance3D", true, false)

func _assign_material(mi: MeshInstance3D, outfit_tex: String, gender: String, hair_n: String) -> void:
	if mi.mesh == null:
		return
	for si in mi.mesh.get_surface_count():
		var old = mi.mesh.surface_get_material(si)
		var mname: String = old.resource_name if old else ""
		var mat := _make_material(mname, outfit_tex, gender, hair_n)
		if mat:
			mi.mesh.surface_set_material(si, mat)

func _make_material(mname: String, outfit_tex: String, gender: String, hair_n: String) -> Material:
	var g := gender
	if mname.begins_with("MI_Knight") or mname.begins_with("MI_Noble") or mname.begins_with("MI_Wizard"):
		var set_name := mname.substr(3)  # Knight/Noble/Wizard
		var m := ORMMaterial3D.new()
		m.resource_name = mname
		m.albedo_texture = _tex("FantasyOutfits/Textures/T_%s_BaseColor.png" % set_name, 512, false)
		m.normal_texture = _tex("FantasyOutfits/Textures/T_%s_Normal.png" % set_name, 512, true)
		m.orm_texture = _tex("FantasyOutfits/Textures/T_%s_ORM.png" % set_name, 256, false)
		return m
	if mname.begins_with("MI_Regular_"):
		var m := StandardMaterial3D.new()
		m.resource_name = mname
		m.albedo_texture = _tex("FantasyOutfits/Textures/T_Regular_%s_Dark_BaseColor.png" % g, 256, false)
		m.normal_texture = _tex("FantasyOutfits/Textures/T_Regular_%s_Normal.png" % g, 256, true)
		m.roughness_texture = _tex("FantasyOutfits/Textures/T_Regular_%s_Roughness.png" % g, 128, false)
		return m
	if mname.begins_with("MI_Hair_"):
		var m := StandardMaterial3D.new()
		m.resource_name = mname
		m.albedo_texture = _tex("BaseCharacters/Textures/T_Hair_%s_BaseColor.png" % hair_n, 256, false)
		m.normal_texture = _tex("BaseCharacters/Textures/T_Hair_%s_Normal.png" % hair_n, 256, true)
		return m
	if mname.begins_with("MI_Eyes"):
		var m := StandardMaterial3D.new()
		m.resource_name = mname
		m.albedo_texture = _tex("BaseCharacters/Textures/T_Eye_Brown.png", 128, false)
		m.normal_texture = _tex("BaseCharacters/Textures/T_Eye_Normal.png", 128, true)
		return m
	if mname.begins_with("MI_Superhero_"):
		var m := StandardMaterial3D.new()
		m.resource_name = mname
		var alb := "T_Superhero_Male_Dark.png" if g == "Male" else "T_Superhero_Female_Dark_BaseColor.png"
		m.albedo_texture = _tex("BaseCharacters/Textures/" + alb, 256, false)
		m.normal_texture = _tex("BaseCharacters/Textures/T_Superhero_%s_Normal.png" % g, 256, true)
		m.roughness_texture = _tex("BaseCharacters/Textures/T_Superhero_%s_Roughness.png" % g, 128, false)
		return m
	return null

func _tex(rel: String, size: int, is_normal: bool) -> Texture2D:
	var key := "%s|%d|%s" % [rel, size, is_normal]
	if _tex_cache.has(key):
		return _tex_cache[key]
	var src := PACK + rel
	var out_name := rel.get_file().get_basename() + "_%d%s.res" % [size, "_n" if is_normal else ""]
	var out_path := TEX + out_name
	if ResourceLoader.exists(out_path):
		var t = load(out_path)
		_tex_cache[key] = t
		return t
	if not FileAccess.file_exists(src):
		print("  WARN: tex missing ", src)
		return null
	var img := Image.load_from_file(ProjectSettings.globalize_path(src))
	if img == null:
		print("  WARN: img load fail ", src)
		return null
	if img.get_width() != size:
		img.resize(size, size, Image.INTERPOLATE_LANCZOS)
	img.convert(Image.FORMAT_RGBA8)
	img.generate_mipmaps()
	var src_mode := Image.COMPRESS_SOURCE_NORMAL if is_normal else Image.COMPRESS_SOURCE_GENERIC
	var err: int = img.compress(Image.COMPRESS_S3TC, src_mode)
	if err != OK:
		print("  WARN: compress fail ", rel, " ", error_string(err))
	var tex := ImageTexture.create_from_image(img)
	tex.resource_path = out_path
	ResourceSaver.save(tex, out_path)
	_tex_cache[key] = tex
	return tex

func _set_owner(node: Node, owner_node: Node) -> void:
	if node != owner_node:
		node.owner = owner_node
	for c in node.get_children():
		_set_owner(c, owner_node)
