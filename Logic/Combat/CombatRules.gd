class_name CombatRules
extends RefCounted
## ЕДИНЫЙ арбитр «свой/чужой» (SPEC §4.2). Любая проверка урона/хила/баффа
## идёт ТОЛЬКО сюда — дублировать `if team != team` в снарядах, куполах и
## скиллах запрещено (иначе правила разъедутся и появятся дыры в PvP).
##
## 29.11.26 (07-ответ спеца): PvP — это МЕСТО, а не режим. Урон разрешён,
## если ОБА бойца `pvp_flagged` (зона или 3-секундный grace после выхода).
## `is_friendly` — флаг «хилябельности», а НЕ фракция: арбитр его не читает.

## Может ли attacker нанести урон target.
## Порядок: сам-в-себя → активная дуэль (перекрывает команду) → защита
## дуэлянтов от мобов → PvP-флаг → базовое правило команд.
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
	# 3. PvP-зона (07-ответ спеца): ОБА флагнуты — урон идёт сквозь команду.
	# Флаг держится 3 с после выхода → нельзя расстреливать из-за забора
	# и «танцевать на пороге». Только игроки (peer_id != 0), мобы не флагнуты.
	if attacker.pvp_flagged and target.pvp_flagged \
			and attacker.peer_id != 0 and target.peer_id != 0:
		return true
	# 4. Базовое правило: разные команды бьют друг друга.
	if attacker.allow_friendly_fire and attacker.team_id == target.team_id:
		return true
	return attacker.team_id != target.team_id

## Может ли caster лечить/баффать target (купол барда, сердечки).
## Симметрично урону (07-ответ спеца): если можно ударить — нельзя вылечить.
static func can_heal_or_buff(caster: CombatIdentity, target: CombatIdentity) -> bool:
	if caster == null or target == null:
		return false
	# В активной дуэли друг против друга не хилим и не баффаем соперника.
	if caster.active_duel_id != 0 and caster.active_duel_id == target.active_duel_id:
		return caster.entity_id != 0 and caster.entity_id == target.entity_id
	# PvP-зона: флагнутый противник НЕ лечится и НЕ баффается (вкл. купол барда).
	if caster.pvp_flagged and target.pvp_flagged \
			and caster.peer_id != 0 and target.peer_id != 0:
		return caster.entity_id != 0 and caster.entity_id == target.entity_id
	return caster.team_id == target.team_id

## ── ЕДИНЫЕ ПРОКСИ ДЛЯ ВСЕХ БОЕВЫХ ПУТЕЙ (07-ответ спеца, §2) ──────────────
## Ни один эффект/снаряд/автоцель НЕ должен читать is_friendly как фракцию.

static func identity_of(node: Node) -> CombatIdentity:
	if node == null or not is_instance_valid(node):
		return null
	if node is CombatIdentity:
		return node as CombatIdentity
	var direct := node.get_node_or_null("CombatIdentity") as CombatIdentity
	if direct != null:
		return direct
	var parent := node.get_parent()
	if parent != null:
		return parent.get_node_or_null("CombatIdentity") as CombatIdentity
	return null

## Враг ли target для attacker по всем правилам (зона/дуэль/команда).
## Фолбэк для узлов без CombatIdentity: старый is_friendly-флаг как «фракция»
## (дамми/мобы в пробах), НО только если оба флага заданы явно.
static func is_hostile_pair(attacker_node: Node, target_node: Node) -> bool:
	if attacker_node == null or target_node == null \
			or not is_instance_valid(attacker_node) or not is_instance_valid(target_node):
		return false
	var a := identity_of(attacker_node)
	var t := identity_of(target_node)
	if a != null and t != null:
		return can_damage(a, t)
	# Легаси-фолбэк: мобы/дамми без CombatIdentity. is_friendly = «свой».
	if attacker_node == target_node:
		return false
	var a_friendly = attacker_node.get("is_friendly")
	var t_friendly = target_node.get("is_friendly")
	if a_friendly == null or t_friendly == null:
		# Нет идентичности и нет флага — считаем врагом (старое поведение
		# для ботов/мобов), чтобы не появилось «невидимых» целей.
		return true
	return bool(a_friendly) != bool(t_friendly)

static func can_heal_pair(caster_node: Node, target_node: Node) -> bool:
	if caster_node == null or target_node == null \
			or not is_instance_valid(caster_node) or not is_instance_valid(target_node):
		return false
	var c := identity_of(caster_node)
	var t := identity_of(target_node)
	if c != null and t != null:
		return can_heal_or_buff(c, t)
	var c_friendly = caster_node.get("is_friendly")
	var t_friendly = target_node.get("is_friendly")
	if c_friendly == null or t_friendly == null:
		return false
	return bool(c_friendly) and bool(t_friendly)

static func _match_manager() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.root.get_node_or_null("MatchManager")

## ── ЦВЕТ ПОЛОСКИ HP НАД ГОЛОВОЙ (B.7.6) ────────────────────────────────────
## Спец: игрок в PvP-зоне подсвечивается КРАСНЫМ (как враг), вне — союзным.
## Цвет не «фракция на всю жизнь», а состояние пары «локальный игрок ↔ цель»,
## поэтому он пересчитывается, а не задаётся один раз при сборке полоски.
const HP_BAR_HOSTILE := Color(0.9, 0.1, 0.1, 1.0)
const HP_BAR_FRIENDLY := Color(0.2, 0.9, 0.2, 1.0)

## Локальный игрок этой машины (local_control), иначе null (сервер/headless).
static func local_player() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	for p in tree.get_nodes_in_group("players"):
		if p != null and is_instance_valid(p) and bool(p.get("local_control")):
			return p
	return null

## Цвет полоски для `node`: красный, если локальный игрок может его бить.
static func hp_bar_color(node: Node) -> Color:
	var local := local_player()
	if local == null or local == node:
		return HP_BAR_FRIENDLY
	return HP_BAR_HOSTILE if is_hostile_pair(local, node) else HP_BAR_FRIENDLY
