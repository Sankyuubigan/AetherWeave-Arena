class_name PvpZone
extends Area3D
## PvP-зона: объём внутри арены, где игроки наносят урон друг другу.
## Геометрия статична и одинакова на всех пирах — RPC для проверки «в зоне»
## не нужен. Флаг `pvp_flagged` и 3-секундный grace ведёт сервер (PvpZones).
##
## contains_point — виртуальный метод: сейчас BoxShape3D в локальных координатах
## (`to_local` поддерживает и повёрнутые зоны), позже можно переопределить под
## цилиндр/полигон, не трогая CombatRules.
##
## Саморегистрация в PvpZones: `_enter_tree/_exit_tree`, а НЕ `_ready` автолоада —
## зоны должны переживать переходы MainArena → HellArena → MainArena.

const GRACE_MS := 3000

func _enter_tree() -> void:
	var reg := _registry()
	if reg != null:
		reg.call("register_zone", self)
	else:
		call_deferred("_deferred_register")

func _exit_tree() -> void:
	var reg := _registry()
	if reg != null:
		reg.call("unregister_zone", self)

func _deferred_register() -> void:
	var reg := _registry()
	if reg != null and is_inside_tree():
		reg.call("register_zone", self)

func _registry() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.root.get_node_or_null("PvpZones")

## Виртуальный метод проверки точки. Переопределяй в наследниках.
func contains_point(world_pos: Vector3) -> bool:
	var box: BoxShape3D = null
	for child in get_children():
		if child is CollisionShape3D:
			box = (child as CollisionShape3D).shape as BoxShape3D
			if box != null:
				break
	if box == null:
		return false
	var local := to_local(world_pos)
	var ext := box.size * 0.5
	return absf(local.x) <= ext.x and absf(local.y) <= ext.y and absf(local.z) <= ext.z

func contains_node(node: Node3D) -> bool:
	return node != null and is_instance_valid(node) and contains_point(node.global_position)
