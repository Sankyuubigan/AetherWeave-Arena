class_name CombatRules
extends RefCounted
## ЕДИНЫЙ арбитр «свой/чужой» (SPEC §4.2). Любая проверка урона/хила/баффа
## идёт ТОЛЬКО сюда — дублировать `if team != team` в снарядах, куполах и
## скиллах запрещено (иначе правила разъедутся и появятся дыры в PvP).

## Может ли attacker нанести урон target.
## Порядок: сам-в-себя → активная дуэль (перекрывает команду) → защита
## дуэлянтов от мобов → базовое правило команд.
static func can_damage(attacker: CombatIdentity, target: CombatIdentity,
		allow_self: bool = false) -> bool:
	if attacker == null or target == null:
		return false
	# entity_id == 0 = идентичность ещё не выдана. Сравнивать «нули» нельзя:
	# иначе два разных юнита с дефолтным id считаются одним и урон глохнет.
	if attacker.entity_id != 0 and attacker.entity_id == target.entity_id:
		return allow_self
	# 1. Дуэль в коопе: двое договорились — урон идёт сквозь общую команду.
	if attacker.active_duel_id != 0 and attacker.active_duel_id == target.active_duel_id:
		return true
	# 2. Мобы не мешают дуэли (флаг матча читается из MatchManager, если он есть).
	if target.active_duel_id != 0 and attacker.team_id == MatchTypes.TeamId.TEAM_MOBS:
		var mm := _match_manager()
		if mm != null and bool(mm.get("mobs_ignore_duelists")):
			return false
	# 3. Базовое правило: разные команды бьют друг друга.
	if attacker.allow_friendly_fire and attacker.team_id == target.team_id:
		return true
	return attacker.team_id != target.team_id

## Может ли caster лечить/баффать target (купол барда, сердечки).
static func can_heal_or_buff(caster: CombatIdentity, target: CombatIdentity) -> bool:
	if caster == null or target == null:
		return false
	# В активной дуэли друг против друга не хилим и не баффаем соперника.
	if caster.active_duel_id != 0 and caster.active_duel_id == target.active_duel_id:
		return caster.entity_id != 0 and caster.entity_id == target.entity_id
	return caster.team_id == target.team_id

static func _match_manager() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.root.get_node_or_null("MatchManager")
