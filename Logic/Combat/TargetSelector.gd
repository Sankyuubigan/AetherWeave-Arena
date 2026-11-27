class_name TargetSelector
extends RefCounted
## Выбор цели-игрока для врагов/снарядов (SPEC: мультиплеер 2+ игроков).
##
## Зачем: старый код брал `get_first_node_in_group("player")` — при двух
## игроках враг бил «первого в дереве», игнорируя расстояние и правила
## фракций. Здесь ОДНО место выбора: ближайший живой и допустимый по
## CombatRules.can_damage (дуэли/команды/дружественный огонь).

## Группа игроков. `players` — актуальная; `player` — легаси-совместимость
## (старые сцены/пробы добавляют только её).
const GROUP_PLAYERS := "players"
const GROUP_PLAYERS_LEGACY := "player"

## Все живые игроки в дереве (без дублей, если узел в обеих группах).
static func all_players(tree: SceneTree) -> Array[Node]:
	var out: Array[Node] = []
	for g in [GROUP_PLAYERS, GROUP_PLAYERS_LEGACY]:
		for n in tree.get_nodes_in_group(g):
			if n != null and is_instance_valid(n) and not out.has(n):
				out.append(n)
	return out

## Ближайший живой игрок к `from`. `attacker` (опц.) — для фильтра фракций:
## враг не должен «видеть» союзника/игрока в активной дуэли с другим.
static func nearest_player(tree: SceneTree, from: Vector3, attacker: Node = null) -> Node:
	var atk_ident := _identity_of(attacker) if attacker != null else null
	var best: Node = null
	var best_d := INF
	for p in all_players(tree):
		if not _is_alive(p):
			continue
		if atk_ident != null:
			var target_ident := _identity_of(p)
			if target_ident != null and not CombatRules.can_damage(atk_ident, target_ident):
				continue
		if not (p is Node3D):
			continue
		var d: float = from.distance_squared_to((p as Node3D).global_position)
		if d < best_d:
			best_d = d
			best = p
	return best

## Ближайший живой узел из произвольного списка групп (FFA-боты и т.п.).
static func nearest_in_groups(tree: SceneTree, groups: Array, from: Vector3,
		attacker: Node = null, exclude: Node = null) -> Node:
	var atk_ident := _identity_of(attacker) if attacker != null else null
	var best: Node = null
	var best_d := INF
	for g in groups:
		for n in tree.get_nodes_in_group(g):
			if n == null or not is_instance_valid(n) or n == exclude:
				continue
			if not _is_alive(n) or not (n is Node3D):
				continue
			if atk_ident != null:
				var target_ident := _identity_of(n)
				if target_ident != null and not CombatRules.can_damage(atk_ident, target_ident):
					continue
			var d: float = from.distance_squared_to((n as Node3D).global_position)
			if d < best_d:
				best_d = d
				best = n
	return best

static func _is_alive(n: Node) -> bool:
	if n == null or not is_instance_valid(n):
		return false
	var dead = n.get("is_dead")
	return not (dead is bool and dead)

static func _identity_of(n: Node) -> CombatIdentity:
	if n == null:
		return null
	if n is CombatIdentity:
		return n
	var direct := n.get_node_or_null("CombatIdentity") as CombatIdentity
	if direct != null:
		return direct
	# Идентичность может висеть на родителе (например, у Hurtbox).
	var parent := n.get_parent()
	if parent != null:
		return parent.get_node_or_null("CombatIdentity") as CombatIdentity
	return null
