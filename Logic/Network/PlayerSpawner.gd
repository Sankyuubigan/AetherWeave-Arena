extends Node
## Сетевой спавн игроков (Фаза 1).
##
## Модель — ROSTER (список peer_id), а не per-peer RPC-спагетти:
##   * сервер — авторитет: держит список участников;
##   * после каждого изменения рассылает _rpc_set_roster всем;
##   * каждый пир сам создаёт ВСЕХ игроков, но local_control = true только
##     у своего (чужие — марионетки без камеры/HUD).
##
## Почему так: roster идемпотентен (повторный вызов ничего не ломает),
## переживает реконнект и не зависит от порядка прихода RPC.
##
## КРИТИЧНО: local_control ставится ДО add_child — иначе _ready() успеет
## создать камеру и перехватить мышь у настоящего локального игрока.

const PLAYER_SCENE := "res://Scenes/player.tscn"
const SPAWN_GROUP := "net_spawned_players"
const BUILTIN_PLAYER_NAME := "Player"
## id хоста в ENet (он же единственный серверный пир).
const SERVER_PEER_ID := 1
## Свой peer_id, запомненный пока соединение живо. После разрыва
## get_unique_id() отдаёт 1 (серверный id), и «не я» превращается в «удалить
## себя» — клиент терял собственного персонажа при выходе хоста.
var _local_peer_id: int = 0

var _players: Dictionary = {}  # peer_id -> Node
var _roster: Array[int] = []
## Сырое состояние, присланное КЛИЕНТАМИ (peer_id -> [pos, yaw, vel, on_floor]).
## Сервер не берёт позицию из своей копии персонажа клиента: та плавно
## интерполируется, и рассылка её обратно давала бы двойное сглаживание
## (клиент видел бы свой же путь, прошедший через фильтр). Ретранслируем как есть.
var _client_state: Dictionary = {}
## Снапшоты позиций 20 Гц (Фаза 1). Rollback-реконсиляция — Фаза 2.
var _snapshot_accum: float = 0.0
const SNAPSHOT_HZ := 20.0

## Автолоад по пути, не по имени: прямая ссылка компилируется только при
## загруженном реестре автолоадов (check_parse грузит скрипты поодиночке).
func _net() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.root.get_node_or_null("NetworkManager")

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var nm := _net()
	if nm == null:
		return
	nm.server_started.connect(_on_server_started)
	nm.joined_server.connect(_on_joined_server)
	nm.peer_joined.connect(_on_peer_joined)
	nm.peer_left.connect(_on_peer_left)
	nm.server_disconnected.connect(_on_server_disconnected)

func _process(delta: float) -> void:
	var nm := _net()
	if nm == null or not nm.is_networked():
		return
	# Пока сеть жива — помним, кто мы. После разрыва get_unique_id() уже
	# бесполезен (см. _local_peer_id).
	_local_peer_id = multiplayer.get_unique_id()
	_snapshot_accum += delta
	var period := 1.0 / SNAPSHOT_HZ
	if _snapshot_accum < period:
		return
	_snapshot_accum = 0.0
	if NetRole.is_server():
		_broadcast_snapshots()
	else:
		_send_own_state()

## Клиент → сервер: своё состояние 20 Гц.
## Без этого хост НИКОГДА не видел, где находится клиент: снапшоты шли только
## сервер→клиент, и копия клиента на сервере застывала на точке спавна.
func _send_own_state() -> void:
	var me = get_local_player()
	if me == null or not is_instance_valid(me):
		return
	var on_floor: bool = me.is_grounded() if me.has_method("is_grounded") else me.is_on_floor()
	_rpc_client_state.rpc(me.global_position, me.rotation.y, me.velocity, on_floor)

## Сервер: собрать состояние всех игроков и разослать одним пакетом.
## Формат записи: [position, yaw, velocity, on_floor].
## velocity/on_floor — для анимации марионетки: без них чужой игрок скользил
## статуей в Idle (аниматор читает скорость и «на земле ли»).
func _broadcast_snapshots() -> void:
	if multiplayer.get_peers().is_empty():
		return
	var data := {}
	for id in _players.keys():
		if id == SERVER_PEER_ID:
			var p = _players[id]
			if not is_instance_valid(p):
				continue
			data[id] = [p.global_position, p.rotation.y, p.velocity,
					p.is_grounded() if p.has_method("is_grounded") else p.is_on_floor()]
		elif _client_state.has(id):
			data[id] = _client_state[id]
	if data.is_empty():
		return
	_rpc_snapshot.rpc(data)

## Клиент → сервер: свой собственный персонаж (20 Гц).
## any_peer обязателен (клиент — не authority); личность берём из
## get_remote_sender_id(), а не из полезной нагрузки — иначе любой пир мог бы
## двигать чужого персонажа.
@rpc("any_peer", "call_remote", "unreliable_ordered")
func _rpc_client_state(pos: Vector3, yaw: float, vel: Vector3, on_floor: bool) -> void:
	if not NetRole.is_server():
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender == 0 or sender == SERVER_PEER_ID:
		return
	if not _players.has(sender):
		return
	_client_state[sender] = [pos, yaw, vel, on_floor]
	# Локальная копия на сервере тоже должна двигаться — иначе хосту
	# показывать нечего, а коллизии/таргетинг считались бы по точке спавна.
	var p = _players.get(sender)
	if p != null and is_instance_valid(p) and p.has_method("set_net_target"):
		p.set_net_target(pos, yaw, vel, on_floor)

@rpc("authority", "call_remote", "unreliable_ordered")
func _rpc_snapshot(data: Dictionary) -> void:
	var my_id := multiplayer.get_unique_id()
	for key in data.keys():
		var id := int(key)
		# Своего персонажа не трогаем: им управляет локальный ввод,
		# а сервер догонит его сам (Фаза 2 — реконсиляция).
		if id == my_id:
			continue
		var p = _players.get(id)
		if p == null or not is_instance_valid(p):
			continue
		var arr = data[key]
		if p.has_method("set_net_target"):
			# Старый формат (2 поля) тоже принимаем: сервер и клиент могут
			# быть разных версий при частичном обновлении билдов.
			var vel: Vector3 = arr[2] if arr.size() > 2 else Vector3.ZERO
			var on_floor: bool = bool(arr[3]) if arr.size() > 3 else true
			p.set_net_target(arr[0], float(arr[1]), vel, on_floor)

## ── Публичное ──────────────────────────────────────────────────────────────

func get_player(peer_id: int) -> Node:
	var p = _players.get(peer_id)
	return p if is_instance_valid(p) else null

func get_all_players() -> Array:
	var out: Array = []
	for id in _players.keys():
		var p = _players[id]
		if is_instance_valid(p):
			out.append(p)
	return out

func get_local_player() -> Node:
	return get_player(_my_id())

## Кто «я». Пока соединение живо — get_unique_id(). После разрыва он отдаёт
## серверный id (1), и поиск «своего» персонажа промахивался: игрок жив, но
## get_local_player() возвращал null (ловилось гейтом репликации).
func _my_id() -> int:
	if _local_peer_id != 0:
		return _local_peer_id
	return multiplayer.get_unique_id()

func get_roster() -> Array[int]:
	return _roster.duplicate()

## ── Серверная часть ────────────────────────────────────────────────────────

func _on_server_started(_port: int) -> void:
	_local_peer_id = SERVER_PEER_ID
	_rebuild_roster()

func _on_peer_joined(peer_id: int) -> void:
	if not NetRole.is_server():
		return
	print("[Spawner] пир %d вошёл — обновляю roster" % peer_id)
	_rebuild_roster()

func _on_peer_left(peer_id: int) -> void:
	if not NetRole.is_server():
		# На клиенте roster обновит сервер.
		_despawn(peer_id)
		return
	print("[Spawner] пир %d вышел — обновляю roster" % peer_id)
	_rebuild_roster()

## Сервер: собрать список участников и разослать всем (включая себя).
func _rebuild_roster() -> void:
	if not NetRole.is_server():
		return
	var ids: Array[int] = [1]
	for id in multiplayer.get_peers():
		ids.append(id)
	ids.sort()
	_roster = ids
	_apply_roster(ids)
	_rpc_set_roster.rpc(ids)

## ── Клиентская часть ───────────────────────────────────────────────────────

func _on_joined_server(my_id: int) -> void:
	# Клиент ничего не создаёт сам: ждёт roster от сервера.
	_local_peer_id = my_id
	print("[Spawner] подключились, ждём roster от сервера")

func _on_server_disconnected() -> void:
	# Сервер ушёл — чистим марионеток, локальный остаётся играть один.
	# ВАЖНО: identity берём ДО сброса пира. NetworkManager обнуляет
	# multiplayer_peer в этом же сигнале, после чего get_unique_id() отдаёт 1
	# (серверный id), и «не я» превращалось в «удалить себя»: клиент терял
	# собственного персонажа при выходе хоста.
	var my_id := _local_peer_id
	if my_id == 0:
		my_id = multiplayer.get_unique_id()
	for id in _players.keys():
		if int(id) != my_id:
			_despawn(id)
	_roster.clear()

@rpc("authority", "call_remote", "reliable")
func _rpc_set_roster(ids: Array) -> void:
	var typed: Array[int] = []
	for i in ids:
		typed.append(int(i))
	_roster = typed
	_apply_roster(typed)

## ── Создание/удаление ──────────────────────────────────────────────────────

func _apply_roster(ids: Array[int]) -> void:
	# Встроенный в арену Player не нужен никому: игроков создаём мы.
	# Убираем ОДИН раз за применение roster (иначе на каждого пира — лишний вызов).
	_remove_builtin_player(get_tree())
	# 1. Убрать тех, кого больше нет в roster.
	for id in _players.keys():
		if not ids.has(id):
			_despawn(id)
	# 2. Создать недостающих.
	var slot := 0
	for id in ids:
		_spawn_for_peer(id, slot)
		slot += 1

func _spawn_for_peer(peer_id: int, slot: int) -> void:
	if _players.has(peer_id) and is_instance_valid(_players[peer_id]):
		return
	var tree := get_tree()
	if tree == null:
		return
	# В обычной игре персонажей кладём в текущую сцену. В -s-прогонах
	# (гейты) current_scene == null — тогда корень дерева: иначе спавн
	# молча не работает и гейт не может проверить роли.
	var host: Node = tree.current_scene if tree.current_scene != null else tree.root
	if host == null:
		return

	var scene := load(PLAYER_SCENE) as PackedScene
	if scene == null:
		push_error("[Spawner] не загрузился %s" % PLAYER_SCENE)
		return

	var player: Node = scene.instantiate()
	player.name = "Player_%d" % peer_id
	# Флаг ДО add_child (см. шапку).
	player.set("local_control", peer_id == multiplayer.get_unique_id())
	if player.has_method("set_net_peer_id"):
		player.set_net_peer_id(peer_id)

	host.add_child(player)
	var nm := _net()
	var mode: int = int(nm.get("match_mode")) if nm != null else MatchTypes.GameMode.COOP_PVE
	var offset := MatchTypes.spawn_offsets(mode, _team_of(peer_id), slot)
	player.global_position = Vector3(0, 1, 0) + offset
	player.add_to_group(SPAWN_GROUP)
	_players[peer_id] = player
	print("[Spawner] пир %d → %s (%s)" % [peer_id, player.name,
			"локальный" if peer_id == multiplayer.get_unique_id() else "марионетка"])
	# Боевка: сервер должен знать, какие скиллы открыты у клиента, иначе его
	# касты отклоняются как «не изучен» (копия персонажа — свежий player.tscn).
	if NetRole.is_server():
		var nc = get_node_or_null("/root/NetCombat")
		if nc != null and nc.has_method("on_puppet_spawned"):
			nc.on_puppet_spawned(peer_id)
	elif peer_id == multiplayer.get_unique_id():
		var nc2 = get_node_or_null("/root/NetCombat")
		if nc2 != null and nc2.has_method("send_loadout"):
			# Кадр задержки: _ready() персонажа ещё заполняет unlocked_skills.
			nc2.call_deferred("send_loadout")

func _despawn(peer_id: int) -> void:
	var p = _players.get(peer_id)
	if p != null and is_instance_valid(p):
		p.queue_free()
	_players.erase(peer_id)
	# Иначе ретрансляция продолжала бы слать состояние ушедшего пира
	# (персонажа уже нет, а запись осталась — данные-зомби).
	_client_state.erase(peer_id)
	var nc = get_node_or_null("/root/NetCombat")
	if nc != null and nc.has_method("forget_peer"):
		nc.forget_peer(peer_id)

## Встроенный в арену Player (из .tscn) в сети не нужен: игроков создаёт
## спавнер. Иначе на арене окажется лишний неуправляемый персонаж.
func _remove_builtin_player(tree: SceneTree) -> void:
	var scene: Node = tree.current_scene if tree.current_scene != null else tree.root
	if scene == null:
		return
	var builtin := scene.get_node_or_null(BUILTIN_PLAYER_NAME)
	if builtin != null:
		print("[Spawner] убираю встроенного Player из сцены (сетевая игра)")
		builtin.queue_free()

func _team_of(peer_id: int) -> int:
	var nm := _net()
	var mode: int = int(nm.get("match_mode")) if nm != null else MatchTypes.GameMode.COOP_PVE
	if mode == MatchTypes.GameMode.COOP_PVE:
		return MatchTypes.TeamId.TEAM_ALPHA
	return MatchTypes.TeamId.TEAM_ALPHA if peer_id == 1 else MatchTypes.TeamId.TEAM_BRAVO
