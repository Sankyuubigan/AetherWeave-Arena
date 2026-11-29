extends Node3D
class_name EnemyPuppet
## Клиентская марионетка врага (Фаза 4, ССОТ «24.11.26 Кооператив (сеть).md»):
## чистый визуал БЕЗ физики и ИИ — сервер симулирует моба, клиент рисует.
## Буфер снапшотов (последние ~2 тика рассылки = 100 мс @ 20 Гц): рендер идёт
## с задержкой INTERP_DELAY_MS, интерполяция между ДВУМЯ ОКРУЖАЮЩИМИ сэмплами
## глушит джиттер сети; при 100 мс RTT лаг рендера ≈ 100-200 мс.
## (2 сэмпла в лоб не работают: render_t = now-100 при шаге прихода 50 мс
## всегда старше обоих — нужен deque, пара вокруг render_t.)
##
## Скин по типу (0 melee / 1 ranged / 2 elite) — те же пути, что HellArena;
## нет скина — красная капсула (фолбэк HellArena). Анимация — клипы
## Running/Idle, если скин их содержит (нет — скользит молча, честно).

const INTERP_DELAY_MS := 100
const SAMPLE_TTL_MS := 2000   # старше — выкидываем (не интерполируем древность)
const MAX_SAMPLES := 8
const SKIN_PATHS := {
	0: "res://Scenes/enemy_Demon_T_Wiezzorek.tscn",    # melee (HellArena.MELEE_SKIN)
	1: "res://Scenes/enemy_Ganfaul_M_Aure.tscn",       # ranged (HellArena.RANGED_SKIN)
	2: "res://Scenes/enemy_Whiteclown_N_Hallin.tscn",  # elite (HellArena.ELITE_SKIN)
}
const FLAG_DEAD := 1  # = NetSnapshotCodec.FLAG_DEAD

var _skin_type := 0
var _anim: AnimationPlayer = null
var _samples: Array = []   # [t_ms, pos, yaw], по возрастанию t_ms
var _last_flags := 0

func _init(skin_type: int = 0) -> void:
	_skin_type = skin_type

func _ready() -> void:
	var path: String = SKIN_PATHS.get(_skin_type, "")
	var body: Node = null
	if not path.is_empty() and ResourceLoader.exists(path):
		var scene := load(path) as PackedScene
		if scene != null:
			body = scene.instantiate()
	if body == null:
		body = _build_capsule()
	add_child(body)
	_anim = body.find_children("*", "AnimationPlayer", true, false).pop_front()
	reset_physics_interpolation()

## Новый снапшот от EnemyNetSync (t_ms — время получения, wall-clock).
func push_sample(t_ms: int, pos: Vector3, yaw: float, flags: int) -> void:
	# unreliable (unsequenced) может привезти сэмпл СТАРЕЕ последнего: клампим
	# к последнему +1 мс — deque обязан быть монотонным по t_ms.
	if not _samples.is_empty() and t_ms <= int(_samples[-1][0]):
		t_ms = int(_samples[-1][0]) + 1
	_samples.append([t_ms, pos, wrapf(yaw, -PI, PI)])
	while _samples.size() > MAX_SAMPLES \
			or (_samples.size() > 1 and t_ms - int(_samples[0][0]) > SAMPLE_TTL_MS):
		_samples.pop_front()
	_last_flags = flags
	if flags & FLAG_DEAD:
		visible = false
	elif not visible:
		visible = true
		reset_physics_interpolation()

func _process(_delta: float) -> void:
	if _samples.is_empty():
		return
	var render_t := Time.get_ticks_msec() - INTERP_DELAY_MS
	var pos: Vector3
	var yaw: float
	if _samples.size() == 1 or render_t <= int(_samples[0][0]):
		pos = _samples[0][1]
		yaw = _samples[0][2]
	elif render_t >= int(_samples[-1][0]):
		pos = _samples[-1][1]
		yaw = _samples[-1][2]
	else:
		for i in range(1, _samples.size()):
			if render_t <= int(_samples[i][0]):
				var pa: Array = _samples[i - 1]
				var pb: Array = _samples[i]
				var span := maxf(float(int(pb[0]) - int(pa[0])), 1.0)
				var w := (float(render_t) - float(int(pa[0]))) / span
				pos = (pa[1] as Vector3).lerp(pb[1], w)
				yaw = lerp_angle(pa[2], pb[2], w)
				break
	global_position = pos
	rotation.y = yaw
	_drive_anim()

## Клип по движению: Running когда сэмплы едут, Idle когда стоят.
func _drive_anim() -> void:
	if _anim == null or _samples.size() < 2:
		return
	var moving := (_samples[-1][1] as Vector3).distance_to(_samples[0][1]) > 0.1
	var want := "Running" if moving else "Idle"
	if _anim.has_animation(want) and _anim.current_animation != want:
		_anim.play(want)

## Фолбэк HellArena: красная капсула.
func _build_capsule() -> Node:
	var mesh_inst := MeshInstance3D.new()
	var cap := CapsuleMesh.new()
	cap.radius = 0.4
	cap.height = 1.6
	mesh_inst.mesh = cap
	mesh_inst.position = Vector3(0, 0.8, 0)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.8, 0.15, 0.1)
	mesh_inst.material_override = mat
	return mesh_inst
