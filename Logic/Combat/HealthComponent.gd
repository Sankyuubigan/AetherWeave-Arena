extends Node
## Здоровье сущности (SPEC §В3): ЧИСТАЯ логика — HP, редукция, отражение,
## интерцепторы. Никакой физики (это Hurtbox/тело) и никакой презентации
## (цифры/музыка — CombatFeedback по сигналам).
##
## Перенесено с extends StaticBody3D: тело коллизии теперь отдельный узел,
## иначе сервер тащил бы рендер-зависимости в логику.

signal damaged(amount: int, attacker: Node, hit_pos: Vector3)
## Попытка удара ДО фильтров (купол/редукция): презентация боя (музыка) должна
## реагировать и на полностью поглощённый удар. HP при этом не меняется.
signal damage_attempted(amount: int)
signal healed(amount: int)
signal died(impulse_dir: Vector3, amount: int)
signal respawned()
## Отражение урона (Шаги 3/6): слушают BardFlowComponent/VFX (кормит купол).
signal damage_reflected(attacker: Node, reflected_dmg: int, hit_pos: Vector3)
## Запрос обновить полоску HP (UI-слой подписывается; на headless никто).
signal health_changed(current: int, maximum: int)

@export var max_health: int = 100
var current_health: int = 100
var is_dead: bool = false
var is_friendly: bool = false # Флаг для определения фракции

## Возрождение после смерти. `respawn_delay <= 0` — автоматики нет (режимы
## с раундами/матчами возрождают сами). `respawn_handler` позволяет владельцу
## подставить своё возрождение (легаси-манекены сбрасывают позицию в respawn()).
@export var respawn_delay: float = 5.0
var respawn_handler: Callable = Callable()

## Баффы Потока Барда (Q16 Шаг 3, инвариант спеца №36): клампы в СЕТТЕРАХ —
## никакой код не может записать значение вне диапазона (Logic-инвариант).
@export var damage_reduction: float = 0.0:
	set(v):
		damage_reduction = clampf(v, 0.0, 0.5)
@export var reflect_ratio: float = 0.0:
	set(v):
		reflect_ratio = clampf(v, 0.0, 0.6)

## Купол Потока Барда (Q16 Шаг 6): Callable-хук по образцу power_provider —
## если вернул true, урон полностью съеден прочностью купола (HP не тронут).
var damage_interceptor: Callable = Callable()

func _ready():
	add_to_group("aim_targets") # AIM ASSIST Q29: цель наведения (фракция в is_friendly)
	current_health = max_health
	health_changed.emit(current_health, max_health)

func take_damage(amount: int, impulse_dir: Vector3 = Vector3.ZERO, attacker: Node = null, is_reflected: bool = false):
	if is_dead:
		return

	# Презентация «бой идёт» — до фильтров: удар в купол тоже бой.
	damage_attempted.emit(amount)

	# Q16 Шаг 6: купол Потока Барда перехватывает удар ДО потери HP.
	if damage_interceptor.is_valid() \
			and bool(damage_interceptor.call(amount, impulse_dir, attacker, is_reflected)):
		return

	# Q16 Шаг 3: редукция баффов (кламп 0..0.5 в сеттере) — до применения.
	var applied := amount
	if damage_reduction > 0.0:
		applied = int(round(float(amount) * (1.0 - damage_reduction)))

	current_health -= applied
	var hit_pos := _world_pos() + Vector3(0, 2.0, 0)
	health_changed.emit(maxi(current_health, 0), max_health)
	# Презентация (цифры) — подписчик CombatFeedback. На headless его нет.
	damaged.emit(applied, attacker, hit_pos)

	# Q16 Шаг 3: отражение (Поток Барда). raw (ДО редукции) × reflect_ratio
	# уходит атакующему. is_reflected=true — гард пинг-понга: отражённый урон
	# не отражается обратно (два «барда» не пинг-понгуют). Сигнатуры attackers
	# разнятся (регресс 8a41311) — разбор по числу аргументов метода.
	if reflect_ratio > 0.0 and not is_reflected and attacker != null \
			and is_instance_valid(attacker) and not attacker.is_queued_for_deletion() \
			and attacker.has_method("take_damage"):
		var refl := int(round(float(amount) * reflect_ratio))
		var td_args := 1
		for m in attacker.get_method_list():
			if m.name == "take_damage":
				td_args = m.args.size()
				break
		if td_args >= 4:
			attacker.take_damage(refl, impulse_dir, self, true)
		elif td_args >= 2:
			attacker.take_damage(refl, impulse_dir)
		else:
			attacker.take_damage(refl)
		damage_reflected.emit(attacker, refl, hit_pos)

	if current_health <= 0:
		current_health = 0
		health_changed.emit(0, max_health)
		die(impulse_dir, applied)

func heal(amount: int):
	if is_dead:
		return

	current_health += amount
	if current_health > max_health:
		current_health = max_health

	health_changed.emit(current_health, max_health)
	healed.emit(amount)

func die(impulse_dir: Vector3 = Vector3.ZERO, amount: int = max_health):
	if is_dead:
		return
	is_dead = true
	died.emit(impulse_dir, amount)
	_await_respawn()

## Рэгдолл-смерть и скрытие меша — часть ПРЕДСТАВЛЕНИЯ владельца, поэтому
## живёт у него (легаси-адаптер/скин), а не в логике HP.
func _await_respawn() -> void:
	if respawn_delay <= 0.0:
		return
	await get_tree().create_timer(respawn_delay).timeout
	if not is_instance_valid(self) or not is_dead:
		return # сцена сменилась/владелец возродил раньше
	if respawn_handler.is_valid():
		respawn_handler.call()
	else:
		respawn()

func respawn():
	current_health = max_health
	is_dead = false
	health_changed.emit(current_health, max_health)
	respawned.emit()

## Мировая позиция владельца (для точки попадания в событиях).
func _world_pos() -> Vector3:
	var host := get_parent()
	if host is Node3D:
		return (host as Node3D).global_position
	return Vector3.ZERO
