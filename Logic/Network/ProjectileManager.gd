extends Node
## ProjectileManager (Фаза 3, ССОТ «24.11.26 Кооператив (сеть).md»).
## Сервер — единственный владелец боевых снарядов: спавн-эффекты на сервере
## зовут register_spawn(), менеджер рассылает s2c-событие, клиенты рисуют
## БЕЗВРЕДНУЮ копию через общий ProjectilePool. Catch-up: копия дотягивается
## вперёд на половину пинга (время полёта RPC), чтобы стартовать примерно
## там же, где серверный снаряд уже улетел. Урон копий режется гардаом
## NetCombatAPI.damage_enabled() в самих снарядах (ProjectileComponent и др.).
##
## Автолоады в check_parse по имени не резолвятся — только /root-пути;
## ProjectilePool — preload-константа (не автолоад).

const ProjectilePool = preload("res://Logic/Skills/ProjectilePool.gd")
const CATCHUP_MAX_S := 1.5
const DIR_SPEED_FALLBACK := 15.0

var _next_id := 0
var spawned_for_clients := 0  # телеметрия гейта N3

## Сервер: объявить спавн боевого снаряда всем клиентам. Вызывается ПОСЛЕ
## настройки proj (позиция/направление/меты) — снапшотится текущее состояние.
func register_spawn(proj: Node3D, scene_path: String, target: Node = null) -> void:
	if NetRole.is_offline() or not NetRole.is_server():
		return
	if proj == null or not is_instance_valid(proj):
		return
	if scene_path.is_empty():
		return
	_next_id += 1
	var origin: Vector3 = proj.global_position
	var vel := _velocity_of(proj)
	var target_path := ""
	if target != null and is_instance_valid(target) and target.is_inside_tree():
		target_path = str(target.get_path())
	_rpc_spawn.rpc(origin, vel, scene_path, target_path)
	spawned_for_clients += 1

## Оценка скорости снаряда: честный velocity, иначе direction × speed.
func _velocity_of(proj: Node3D) -> Vector3:
	var v = proj.get("velocity")
	if v != null:
		return v
	var dir_v = proj.get("direction")
	if dir_v == null:
		return Vector3.ZERO
	var dir := Vector3(dir_v)
	var speed_v = proj.get("speed")
	var speed: float = DIR_SPEED_FALLBACK if speed_v == null else float(speed_v)
	return dir * speed

## Клиент: безвредная копия с catch-up. call_remote — серверу дубликат не
## нужен (у него боевой снаряд уже живёт).
@rpc("authority", "call_remote", "reliable")
func _rpc_spawn(origin: Vector3, vel: Vector3, scene_path: String,
		target_path: String) -> void:
	if NetRole.is_offline():
		return
	var scene := load(scene_path) as PackedScene
	if scene == null:
		push_warning("[ProjMgr] сцена снаряда не загрузилась: %s" % scene_path)
		return
	var tree := get_tree()
	# Парент как в SpawnProjectileEffect: current_scene, в -s-пробах — root
	# (current_scene в SceneTree-скриптах отсутствует).
	var parent: Node = null
	if tree != null:
		parent = tree.current_scene if tree.current_scene != null else tree.root
	if parent == null:
		return
	var proj := ProjectilePool.acquire(scene, parent)
	if proj == null:
		return
	proj.set_meta("net_visual", true)
	# Catch-up: пока RPC ехал (≈ RTT/2), серверный снаряд летел. Стартуем
	# копию из предсказанной точки — видимый полёт совпадает с серверным.
	var catchup := clampf(_ping_half_s(), 0.0, CATCHUP_MAX_S)
	proj.global_position = origin + vel * catchup
	proj.reset_physics_interpolation()
	if vel.length_squared() > 0.001 and proj.has_method("set_direction"):
		proj.set_direction(vel.normalized())
	if not target_path.is_empty():
		var tn := get_node_or_null(target_path)
		if tn != null and proj.has_method("set_target"):
			proj.set_target(tn)

## Половина пинга до сервера в секундах (0, если ещё не измерен).
func _ping_half_s() -> float:
	var nm := get_node_or_null("/root/NetworkManager")
	if nm != null and nm.has_method("get_peer_ping"):
		var p := int(nm.get_peer_ping(1))
		if p > 0:
			return float(p) / 2000.0
	return 0.0
