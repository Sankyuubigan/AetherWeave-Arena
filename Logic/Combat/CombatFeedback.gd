class_name CombatFeedback
extends Node
## Клиентский отклик на боевые события (SPEC §В3): цифры урона, звук боя.
## Живёт ТОЛЬКО на клиентах — на headless не создаётся и ничего не делает.
##
## Зачем отдельный узел: HealthComponent не должен знать про DamageNumbers и
## MusicDirector (иначе на сервере всплывают null-вызовы, а логика начинает
## зависеть от презентации). Это ЕДИНСТВЕННОЕ место, которое их дёргает.

## Ссылка на HealthComponent-владельца (ставится при сборке).
var health: Node = null
## Узел, чья мировая позиция используется для цифр (обычно тело/визуал).
## null → пробуем сам health, если он Node3D.
var anchor: Node3D = null
## Цифры над головой жертвы (docstring «Label3D над жертвой»): 2.2 висели
## заметно выше головы и в 3-м лице ложились «на прицел» (баг 4 юзера
## 28.11.26). Урон и хил берут одну и ту же точку (_number_pos).
var number_offset: Vector3 = Vector3(0, 1.6, 0)

func _ready() -> void:
	# Dedicated server не рисует и не звучит (SPEC §2.3).
	if DisplayServer.get_name() == "headless":
		set_process(false)
		set_physics_process(false)
		return
	if health == null:
		return
	# Музыка боя — на ЛЮБУЮ попытку удара (в т.ч. съеденную куполом).
	if health.has_signal("damage_attempted"):
		health.damage_attempted.connect(_on_damage_attempted)
	if health.has_signal("damaged"):
		health.damaged.connect(_on_damaged)
	if health.has_signal("healed"):
		health.healed.connect(_on_healed)

func _on_damage_attempted(_amount: int) -> void:
	_note_combat()

func _on_damaged(amount: int, _attacker: Node, _hit_pos: Vector3) -> void:
	# Над жертвой, не в hit_pos (docstring «Label3D над жертвой»): точка
	# попадания висит в воздухе у прицела — «цифры HP на прицеле, намного
	# выше» (баг 4 юзера 28.11.26). AoE кладёт цифры над каждой жертвой.
	_spawn_number_at(_number_pos(), amount, false)

func _on_healed(amount: int) -> void:
	_spawn_number_at(_number_pos(), amount, true)

func _note_combat() -> void:
	var md = get_node_or_null("/root/MusicDirector")
	if md != null and md.has_method("note_combat"):
		md.note_combat()

func _number_pos() -> Vector3:
	if anchor != null and is_instance_valid(anchor):
		return anchor.global_position + number_offset
	if health is Node3D:
		return (health as Node3D).global_position + number_offset
	return Vector3.ZERO

func _spawn_number_at(pos: Vector3, amount: int, is_heal: bool) -> void:
	if pos == Vector3.ZERO:
		pos = _number_pos()
		if pos == Vector3.ZERO:
			return
	var dn = get_node_or_null("/root/DamageNumbers")
	if dn == null or not dn.has_method("spawn_at"):
		return
	dn.spawn_at(pos, amount, is_heal)
