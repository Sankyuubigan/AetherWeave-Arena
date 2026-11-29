class_name Hurtbox
extends Area3D
## Зона попадания (SPEC §В3): отдельный Area3D вместо «HealthComponent = тело».
## Физика тела (StaticBody3D/CharacterBody3D) отвечает за столкновения, Hurtbox —
## только за приём урона. Снаряды/хитсканы мониторят этот слой.
##
## ВАЖНО: урон НЕ считается здесь. Hurtbox лишь передаёт попадание в
## HealthComponent, чтобы правила (купол/редукция/отражение) жили в одном месте.

## Ссылка на HealthComponent, которому принадлежит зона (ставится при сборке).
var health: Node = null
## Идентичность владельца (для CombatRules); может быть null у простых целей.
var identity: CombatIdentity = null

func _ready() -> void:
	monitoring = false     # зона сама ничего не ищет — её находят
	monitorable = true
	# Слои ставятся сборщиком/сценой; дефолт — PLAYER_BODY (бит 4, слой 3).
	if collision_layer == PhysicsLayers.WORLD:
		collision_layer = PhysicsLayers.PLAYER_BODY
	collision_mask = 0

## Единая точка входа урона: прогоняет через правила и HealthComponent.
## Возвращает true, если урон был принят (для VFX/логов вызывающего).
func receive_damage(amount: int, impulse_dir: Vector3 = Vector3.ZERO,
		attacker: Node = null, is_reflected: bool = false) -> bool:
	if health == null or not is_instance_valid(health):
		return false
	if not health.has_method("take_damage"):
		return false
	# Фильтр «свой/чужой» — только если у обоих есть идентичность.
	if identity != null and attacker != null:
		var atk_ident := attacker.get_node_or_null("CombatIdentity") as CombatIdentity
		if atk_ident == null:
			atk_ident = attacker as CombatIdentity
		if atk_ident != null and not CombatRules.can_damage(atk_ident, identity):
			return false
	health.take_damage(amount, impulse_dir, attacker, is_reflected)
	return true
