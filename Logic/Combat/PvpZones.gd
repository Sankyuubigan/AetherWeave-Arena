extends Node
## РЕЕСТР PvP-зон + серверный авторитет флага `pvp_flagged`.
## Автолоад: зоны саморегистрируются в `_enter_tree` (PvpZone.gd), поэтому
## переживают смену карт MainArena → HellArena → MainArena.
##
## Правило спеца (07-ответ.md, правка #2): урон, если ОБА `pvp_flagged`.
## Флаг ставится мгновенно при входе в зону; при выходе держится ещё 3.0 с
## (grace) — это убирает расстрел снаружи и «танцы на пороге».
## Сервер авторитетно ведёт время: peer_id → время окончания флага в мс. Клиенты
## получают флаг снимком (реализация репликации — в NetCombat/MatchManager).

signal pvp_state_changed(inside: bool, grace_left_ms: int)

const GRACE_MS := 3000

var _zones: Array = []
var _flagged_until_ms: Dictionary = {} # peer_id → мс, до которых флаг держится
var _last_inside: Dictionary = {}       # peer_id → bool (для сигнала HUD)
var _known_players: Dictionary = {}     # peer_id → узел игрока (для clear_flag)
var _local_peer_id: int = 1

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS

func register_zone(zone: Node) -> void:
	if zone == null or not is_instance_valid(zone):
		return
	if not _zones.has(zone):
		_zones.append(zone)

func unregister_zone(zone: Node) -> void:
	_zones.erase(zone)
	# Ушедшая зона не должна оставлять «висящие» флаги на пирах.
	if _zones.is_empty():
		_flagged_until_ms.clear()
		_last_inside.clear()

func active_zones() -> Array:
	var out: Array = []
	for z in _zones:
		if is_instance_valid(z):
			out.append(z)
	return out

func is_point_in_pvp(point: Vector3) -> bool:
	for z in active_zones():
		if z.has_method("contains_point") and bool(z.call("contains_point", point)):
			return true
	return false

func is_node_in_pvp(node: Node3D) -> bool:
	if node == null or not is_instance_valid(node):
		return false
	return is_point_in_pvp(node.global_position)

## Единый арбитр флага — сервер authoritative. В оффлайне/пробах работает локально.
## Вызывать каждый тик для каждого живого игрока (из PlayerController._physics_process
## или из центрального _process PvpZones — см. _sync_players).
## Возвращает итоговый флаг и СРАЗУ пишет его в CombatIdentity игрока —
## вызывающий код не обязан звать второй метод.
func refresh_player(player: Node3D, peer_id: int) -> bool:
	if player == null or not is_instance_valid(player):
		return false
	_known_players[peer_id] = player
	var inside := is_node_in_pvp(player)
	var now := Time.get_ticks_msec()
	if inside:
		_flagged_until_ms[peer_id] = now + GRACE_MS
	else:
		# Если флага не было — не создаём его из «просто снаружи».
		if not _flagged_until_ms.has(peer_id):
			_flagged_until_ms[peer_id] = 0
	var flagged := is_flagged(peer_id)
	_apply_to_identity(player, flagged)
	return flagged

func is_flagged(peer_id: int) -> bool:
	if not _flagged_until_ms.has(peer_id):
		return false
	return int(_flagged_until_ms[peer_id]) > Time.get_ticks_msec()

func grace_left_ms(peer_id: int) -> int:
	if not _flagged_until_ms.has(peer_id):
		return 0
	return maxi(0, int(_flagged_until_ms[peer_id]) - Time.get_ticks_msec())

## Пишет текущий флаг пира в identity конкретного узла (HUD/пробы).
func apply_to_player(player: Node, peer_id: int) -> bool:
	var flagged := is_flagged(peer_id)
	_apply_to_identity(player, flagged)
	return flagged

## Внутри ли пир зоны прямо сейчас (без grace) — HUD различает «в PvP» и «выход».
func is_peer_inside(peer_id: int) -> bool:
	return bool(_last_inside.get(peer_id, false))

func clear_flag(peer_id: int) -> void:
	_flagged_until_ms[peer_id] = 0
	_last_inside[peer_id] = false
	_clear_identity_flag(peer_id)

func _clear_identity_flag(peer_id: int) -> void:
	var known: Variant = _known_players.get(peer_id)
	if known != null and is_instance_valid(known):
		_apply_to_identity(known, false)
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	for p in tree.get_nodes_in_group("players"):
		var ident := CombatRules.identity_of(p)
		if ident != null and int(ident.peer_id) == peer_id:
			ident.pvp_flagged = false
			ident.pvp_grace_until_ms = 0

## Тестовый/серверный хелпер: выставить флаг пира до абсолютного времени.
## Сразу пишет флаг в известный узел игрока — иначе identity «отстаёт» от
## реестра и арбитр видит старое состояние (ловил гейт probe_pvp_zone).
func set_flag_for(peer_id: int, until_ms: int) -> void:
	_flagged_until_ms[peer_id] = until_ms
	var known: Variant = _known_players.get(peer_id)
	if known != null and is_instance_valid(known):
		_apply_to_identity(known, is_flagged(peer_id))

func snapshot() -> Dictionary:
	var out := {}
	for id in _flagged_until_ms.keys():
		out[int(id)] = int(_flagged_until_ms[id])
	return out

func apply_snapshot(data: Dictionary) -> void:
	_flagged_until_ms.clear()
	for id in data.keys():
		_flagged_until_ms[int(id)] = int(data[id])

## Игроки живут в группах players/player (TargetSelector.all_players).
func _process(_delta: float) -> void:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	if multiplayer != null and multiplayer.multiplayer_peer != null:
		_local_peer_id = multiplayer.get_unique_id()
	for p in tree.get_nodes_in_group("players"):
		if not is_instance_valid(p):
			continue
		var pid := _peer_of(p)
		var was := bool(_last_inside.get(pid, false))
		var inside := is_node_in_pvp(p as Node3D)
		refresh_player(p as Node3D, pid)
		_last_inside[pid] = inside
		if inside != was and pid == _local_peer_id:
			pvp_state_changed.emit(inside, grace_left_ms(pid))

func _apply_to_identity(player: Node, flagged: bool) -> void:
	if player == null or not is_instance_valid(player):
		return
	var ident := CombatRules.identity_of(player)
	if ident == null:
		return
	if bool(ident.pvp_flagged) != flagged:
		ident.pvp_flagged = flagged
		ident.pvp_grace_until_ms = int(_flagged_until_ms.get(ident.peer_id, 0))

func _peer_of(player: Node) -> int:
	if player.has_method("get_net_peer_id"):
		return int(player.call("get_net_peer_id"))
	var id: Variant = player.get("net_peer_id")
	if id == null:
		return 1
	return int(id)
