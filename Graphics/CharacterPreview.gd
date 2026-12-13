extends SubViewportContainer
## 3D-превью скина для экрана выбора персонажа.
##
## Самодостаточный компонент: собирает SubViewport + Environment + камеру + два
## источника света + контейнер модели, грузит сцену скина и проигрывает Idle из
## ТОЙ ЖЕ библиотеки, что и игра (dual: треки Mixamo + UE). Вращение модели — в
## `_process`.
##
## Вынесено из CharacterSelect.gd, чтобы файл экрана не разрастался
## (правило проекта: ≤500 строк на файл).

## Библиотека анимаций превью ОБЯЗАНА совпадать с игровой
## (PlayerAnimationComponent: `locomotion_dual.res`). Dual-библиотека содержит
## треки ОБОИХ ригов в одном клипе: Mixamo (старые скины) + UE (новые скины
## пака). На чисто-Mixamo `shared_animations.res` новые UE-скины стоят в T-позе:
## ни один трек не находит свою кость (0/53), AnimationPlayer «играет» вхолостую.
const ANIMS_DUAL := "res://Graphics/AnimationsLocal/locomotion_dual.res"
const ANIMS_FALLBACK := "res://Graphics/Animations/shared_animations.res"
const SPIN_SPEED := 0.5

var _viewport: SubViewport
var _root: Node3D
var _model: Node3D

func _ready() -> void:
	stretch = true
	custom_minimum_size = Vector2(360, 300)
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	_build()

func _process(delta: float) -> void:
	if _root != null:
		_root.rotation.y += delta * SPIN_SPEED

## Текущая модель скина (null, если превью пустое).
func get_model() -> Node3D:
	return _model

## Показать скин по пути к сцене. Пустой путь очищает превью.
func show_skin(scene_path: String) -> void:
	_clear()
	if scene_path == "":
		return
	if not ResourceLoader.exists(scene_path):
		push_error("[CharacterPreview] нет сцены скина: %s" % scene_path)
		return
	var packed := load(scene_path) as PackedScene
	if packed == null:
		push_error("[CharacterPreview] не загрузилась сцена скина: %s" % scene_path)
		return
	var model := packed.instantiate() as Node3D
	if model == null:
		push_error("[CharacterPreview] скин не Node3D: %s" % scene_path)
		return
	_root.add_child(model)
	_model = model
	_root.rotation.y = 0.0
	_play_idle(model)

## ── Сборка вьюпорта ────────────────────────────────────────────────────────

func _build() -> void:
	_viewport = SubViewport.new()
	_viewport.name = "PreviewViewport"
	_viewport.own_world_3d = true
	_viewport.transparent_bg = false
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(_viewport)

	var env := WorldEnvironment.new()
	var e := Environment.new()
	e.background_mode = Environment.BG_COLOR
	e.background_color = Color(0.08, 0.09, 0.13)
	e.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	e.ambient_light_color = Color(0.62, 0.68, 0.85)
	e.ambient_light_energy = 0.7
	env.environment = e
	_viewport.add_child(env)

	var cam := Camera3D.new()
	cam.name = "PreviewCamera"
	cam.fov = 40.0
	cam.look_at_from_position(Vector3(0, 1.15, 3.2), Vector3(0, 1.0, 0), Vector3.UP)
	_viewport.add_child(cam)

	var key := DirectionalLight3D.new()
	key.name = "KeyLight"
	key.rotation_degrees = Vector3(-35, 35, 0)
	key.light_energy = 1.3
	_viewport.add_child(key)

	var fill := DirectionalLight3D.new()
	fill.name = "FillLight"
	fill.rotation_degrees = Vector3(-15, -140, 0)
	fill.light_energy = 0.5
	_viewport.add_child(fill)

	_root = Node3D.new()
	_root.name = "PreviewRoot"
	_viewport.add_child(_root)

## ── Модель и анимация ──────────────────────────────────────────────────────

func _clear() -> void:
	if _model != null and is_instance_valid(_model):
		_root.remove_child(_model)
		_model.queue_free()
	_model = null

func _play_idle(model: Node3D) -> void:
	var lib := _anim_library()
	if lib == null:
		return
	if not lib.has_animation("Idle"):
		push_warning("[CharacterPreview] в библиотеке нет анимации Idle")
		return
	var ap := AnimationPlayer.new()
	ap.name = "PreviewAnim"
	model.add_child(ap)
	# Треки в библиотеке заданы относительно корня модели скина —
	# ровно как в player.tscn (root_node = "../PlayerModel").
	ap.root_node = NodePath("..")
	ap.add_animation_library("", lib)
	_warn_if_rig_mismatch(model, lib.get_animation("Idle"))
	ap.play("Idle")

## Библиотека анимаций: игровая dual, fallback — чисто-Mixamo.
func _anim_library() -> AnimationLibrary:
	var path := ANIMS_DUAL if ResourceLoader.exists(ANIMS_DUAL) else ANIMS_FALLBACK
	var lib = load(path)
	if not (lib is AnimationLibrary):
		push_warning("[CharacterPreview] нет библиотеки анимаций: %s" % path)
		return null
	return lib

## Гейт рига: если ни один трек клипа не находит кость скелета модели —
## превью покажет T-позу. Молчать нельзя (баг m_0243: новые UE-скины стояли
## в T-позе без единой ошибки в логе).
func _warn_if_rig_mismatch(model: Node3D, anim: Animation) -> void:
	var skels := model.find_children("*", "Skeleton3D", true, false)
	if skels.is_empty() or anim == null:
		return
	var sk: Skeleton3D = skels[0]
	var bones := {}
	for i in sk.get_bone_count():
		bones[sk.get_bone_name(i)] = true
	var matched := 0
	for t in anim.get_track_count():
		if bones.has(str(anim.track_get_path(t)).get_slice(":", 1)):
			matched += 1
	if matched == 0:
		push_warning("[CharacterPreview] риг скина %s не совпал с клипом Idle (0/%d треков) — будет T-поза" % [
			model.name, anim.get_track_count()])
