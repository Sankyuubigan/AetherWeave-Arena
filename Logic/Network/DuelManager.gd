extends Node
## DuelManager (Фаза 3, ССОТ «24.11.26 Кооператив (сеть).md»): дуэли в коопе.
## Запрос/ответ через сервер, кольцо (телепорт обоих дуэлянтов на ±RING_HALF
## от середины, позиции решает сервер — детерминизм на всех машинах),
## non-lethal: урон клампится до 1 HP (пол в NetCombat.apply_damage), финал
## «положил» → duel_ended(winner). Мобы не мешают: MatchManager.set_mobs_
## ignore_duelists(true) на время дуэли — арбитр CombatRules (правило 2) его
## читает. Правило 1 арбитра (active_duel_id) DuelManager заполняет сам:
## CombatIdentity обоих дуэлянтов на ВСЕХ машинах.
##
## Очистка: peer_left закрывает дуэли ушедшего (победа сопернику),
## network_stopped — чистит всё.
##
## Автолоады в check_parse по имени не резолвятся — только /root-пути.

signal duel_started(duel_id: int, a_peer: int, b_peer: int)
signal duel_ended(duel_id: int, winner_peer: int, reason: String)
signal duel_offer_received(from_peer: int)

const SERVER_PEER := 1
const RING_HALF := 4.0          # разбег дуэлянтов от центра кольца (м)
const RING_Y := 1.2             # подъём при телепорте (м, против утопания)
const OFFER_TTL_MS := 10000     # оффер живёт 10 с

var _next_duel_id := 0
var _duel_of_peer: Dictionary = {}  # peer → duel_id
var _duels: Dictionary = {}         # duel_id → {"a": peer, "b": peer}
var _offers: Dictionary = {}        # target_peer → {"from": peer, "until": ms}

func _ready() -> void:
	var nm := get_node_or_null("/root/NetworkManager")
	if nm != null:
		if not nm.peer_left.is_connected(_on_peer_left):
			nm.peer_left.connect(_on_peer_left)
		if not nm.network_stopped.is_connected(_on_network_stopped):
			nm.network_stopped.connect(_on_network_stopped)

## ── Публичный API (UI и гейт-проба) ────────────────────────────────────────

## Вызвать игрока с peer_id на дуэль. С сервера — сразу оффер.
func request_duel(target_peer: int) -> void:
	if NetRole.is_offline():
		return
	if NetRole.is_server():
		_server_offer(SERVER_PEER, target_peer)
	else:
		_rpc_request_duel.rpc_id(1, target_peer)

## Ответ адресата оффера (true = принять). Хост тоже бывает адресатом
## (клиент может вызвать хоста) — у него локальный путь accept.
func respond_duel(accept: bool) -> void:
	if NetRole.is_offline():
		return
	if NetRole.is_server():
		var o: Dictionary = _offers.get(SERVER_PEER, {})
		_offers.erase(SERVER_PEER)
		if o.is_empty() or not accept:
			return
		_server_start_duel(int(o["from"]), SERVER_PEER)
		return
	_rpc_respond_duel.rpc_id(1, accept)

## Активная дуэль пира (0 = нет).
func active_duel_of(peer_id: int) -> int:
	return int(_duel_of_peer.get(int(peer_id), 0))

## От кого висит оффер для меня (0 = нет; TTL 10 с).
func offer_from(peer_id: int) -> int:
	var o: Dictionary = _offers.get(int(peer_id), {})
	if o.is_empty() or Time.get_ticks_msec() > int(o.get("until", 0)):
		return 0
	return int(o.get("from", 0))

## ── Сервер: офферы и старт ─────────────────────────────────────────────────

@rpc("any_peer", "call_remote", "reliable")
func _rpc_request_duel(target_peer: int) -> void:
	if not NetRole.is_server():
		return
	_server_offer(multiplayer.get_remote_sender_id(), int(target_peer))

func _server_offer(from: int, target_peer: int) -> void:
	if from == target_peer:
		return
	var spawner := _spawner()
	if spawner == null:
		return
	if spawner.get_player(from) == null or spawner.get_player(target_peer) == null:
		return  # обоих нет в сети — оффер не рассылается
	if int(_duel_of_peer.get(from, 0)) != 0 or int(_duel_of_peer.get(target_peer, 0)) != 0:
		return  # кто-то уже в дуэли
	# 29.11.26 (07-ответ спеца, решение 3 + B.8): дуэль нельзя начать, пока
	# кто-то из двоих в PvP-зоне или в 3-секундном grace. Активная дуэль
	# приоритетнее зоны (правило 1 арбитра), но СТАРТ в зоне запрещён —
	# иначе дуэльный non-lethal конфликтует с обычным уроном в зоне.
	var pz := get_node_or_null("/root/PvpZones")
	if pz != null:
		if bool(pz.call("is_flagged", from)) or bool(pz.call("is_flagged", target_peer)):
			print("[Duel] отказ: пир в PvP-зоне/grace (%d → %d)" % [from, target_peer])
			return
	_offers[target_peer] = {"from": from, "until": Time.get_ticks_msec() + OFFER_TTL_MS}
	_rpc_duel_offer.rpc_id(target_peer, from)

@rpc("authority", "call_remote", "reliable")
func _rpc_duel_offer(from_peer: int) -> void:
	duel_offer_received.emit(int(from_peer))

@rpc("any_peer", "call_remote", "reliable")
func _rpc_respond_duel(accept: bool) -> void:
	if not NetRole.is_server():
		return
	var responder := multiplayer.get_remote_sender_id()
	var o: Dictionary = _offers.get(responder, {})
	if o.is_empty():
		return
	_offers.erase(responder)
	if bool(accept):
		_server_start_duel(int(o["from"]), responder)

func _server_start_duel(a: int, b: int) -> void:
	_next_duel_id += 1
	var duel_id := _next_duel_id
	# Мобы не мешают дуэли (арбитр CombatRules правило 2).
	var mm := get_node_or_null("/root/MatchManager")
	if mm != null and mm.has_method("set_mobs_ignore_duelists"):
		mm.set_mobs_ignore_duelists(true)
	# Кольцо: позиции решает СЕРВЕР (детерминизм на всех машинах) —
	# середина между дуэлянтами ± RING_HALF, подъём на RING_Y.
	var pa := _player_pos(a)
	var pb := _player_pos(b)
	var mid := (pa + pb) * 0.5
	var pos_a := mid + Vector3(-RING_HALF, RING_Y, 0)
	var pos_b := mid + Vector3(RING_HALF, RING_Y, 0)
	# Свои дуэльные правила арбитр берёт из CombatIdentity — заполняем её
	# на сервере сразу; клиенты заполнит RPC ниже (call_remote).
	_apply_duel_started(duel_id, a, b, pos_a, pos_b)
	_rpc_duel_started.rpc(duel_id, a, b, pos_a, pos_b)
	print("[Duel] дуэль %d: пиры %d ↔ %d, кольцо %s / %s" % [duel_id, a, b, pos_a, pos_b])

## Заполняет identity на ВСЕХ машинах + телепорт дуэлянтов на кольцо: сервер
## варпит обе реплики, клиент-владелец — свою предсказанную (warp_to,
## rollback-безопасный, см. PlayerController: прямая запись global_position
## затирается restore'ом ре-симуляции netfox).
func _apply_duel_started(duel_id: int, a: int, b: int, pos_a: Vector3,
		pos_b: Vector3) -> void:
	var spawner := _spawner()
	if spawner == null:
		return
	# Реестр дуэли ведём на ВСЕХ машинах — по нему _apply_duel_ended находит
	# и чистит identity в финале (клиентам duel_id приходит RPC'ом).
	_duels[duel_id] = {"a": a, "b": b}
	_duel_of_peer[a] = duel_id
	_duel_of_peer[b] = duel_id
	_set_duel_identity(a, duel_id, spawner)
	_set_duel_identity(b, duel_id, spawner)
	# Кольцо: на сервере варпим обе реплики (авторитет состояния). Удалённому
	# ПРЕДСКАЗЫВАЮЩЕМУ клиенту позиция не приезжает вместе со стейтом — его
	# body симулируется у него, поэтому владелец варпит свою копию локально
	# (warp_to → _warp_pending/_warp_by_tick, rollback-безопасно).
	# БАГ СЕТЬ-1 (28.11.26): без клиентской ветки предсказатель не сворачивал
	# к кольцу и убегал (probe_net_duel_lag: 295–362 м вместо ~8 м).
	if NetRole.is_server():
		for pid in [a, b]:
			_warp_duelist(spawner, pid, pos_a if pid == a else pos_b)
	else:
		for pid in [a, b]:
			if NetRole.is_local_player(pid):
				_warp_duelist(spawner, pid, pos_a if pid == a else pos_b)
	duel_started.emit(duel_id, a, b)

## Варп одной копии дуэлянта; при отсутствии warp_to (старая ветка) — прямая
## запись, чтобы гейт не падал на несетевых заглушках.
func _warp_duelist(spawner: Node, peer_id: int, target: Vector3) -> void:
	var p: Node = spawner.get_player(peer_id)
	if not (p is Node3D) or not is_instance_valid(p):
		return
	if p.has_method("warp_to"):
		p.warp_to(target)
	else:
		p.global_position = target

func _set_duel_identity(peer_id: int, duel_id: int, spawner: Node) -> void:
	var p: Node = spawner.get_player(int(peer_id))
	if p == null or not is_instance_valid(p):
		return
	var ident := p.get_node_or_null("CombatIdentity") as CombatIdentity
	if ident == null and p.get_parent() != null:
		ident = p.get_parent().get_node_or_null("CombatIdentity") as CombatIdentity
	if ident != null:
		ident.active_duel_id = duel_id

## ── Клиент: старт дуэли ────────────────────────────────────────────────────

@rpc("authority", "call_remote", "reliable")
func _rpc_duel_started(duel_id: int, a: int, b: int, pos_a: Vector3,
		pos_b: Vector3) -> void:
	if NetRole.is_offline():
		return
	_apply_duel_started(int(duel_id), int(a), int(b), pos_a, pos_b)

## ── Non-lethal финал (NetCombat.apply_damage вызывает) ────────────────────

## Сервер: duelyant доведён до 1 HP — дуэль окончена, победил attacker.
func report_downed(loser: Node, winner: Node) -> void:
	if not NetRole.is_server():
		return
	if loser == null or winner == null or not is_instance_valid(loser) \
			or not is_instance_valid(winner):
		return
	var loser_peer := _peer_of(loser)
	var winner_peer := _peer_of(winner)
	if loser_peer == 0 or winner_peer == 0:
		return
	var duel_id := int(_duel_of_peer.get(loser_peer, 0))
	if duel_id == 0 or int(_duel_of_peer.get(winner_peer, 0)) != duel_id:
		return
	_server_end_duel(duel_id, winner_peer, "downed")

## ── Завершение/очистка ─────────────────────────────────────────────────────

func _server_end_duel(duel_id: int, winner_peer: int, reason: String) -> void:
	var duel: Dictionary = _duels.get(duel_id, {})
	if duel.is_empty():
		return
	_duels.erase(duel_id)
	# Реестр серверной части стёрт; identity обоих чистит _apply_duel_ended
	# (ищет по _duel_of_peer — duel_id там живёт до финальной чистки).
	if _duels.is_empty():
		var mm := get_node_or_null("/root/MatchManager")
		if mm != null and mm.has_method("set_mobs_ignore_duelists"):
			mm.set_mobs_ignore_duelists(false)
	_apply_duel_ended(duel_id, winner_peer, reason)
	_rpc_duel_ended.rpc(duel_id, winner_peer, reason)
	print("[Duel] дуэль %d окончена: победил пир %d (%s)" % [duel_id, winner_peer, reason])

func _apply_duel_ended(duel_id: int, winner_peer: int, reason: String) -> void:
	var spawner := _spawner()
	if spawner == null:
		return
	# Identity обоих дуэлянтов чистим на КАЖДОЙ машине по duel_id
	# (duel_id в _duel_of_peer живёт до этой чистки — там он и ищется).
	for peer in _duel_of_peer.keys().duplicate():
		if int(_duel_of_peer[peer]) == int(duel_id):
			_set_duel_identity(int(peer), 0, spawner)
			_duel_of_peer.erase(peer)
	duel_ended.emit(int(duel_id), int(winner_peer), str(reason))

@rpc("authority", "call_remote", "reliable")
func _rpc_duel_ended(duel_id: int, winner_peer: int, reason: String) -> void:
	if NetRole.is_offline():
		return
	_apply_duel_ended(int(duel_id), int(winner_peer), str(reason))

func _on_peer_left(peer_id: int) -> void:
	# Дуэли ушедшего пира закрываются, победа уходит сопернику.
	if not NetRole.is_server():
		return
	var duel_id := int(_duel_of_peer.get(int(peer_id), 0))
	if duel_id == 0:
		return
	var duel: Dictionary = _duels.get(duel_id, {})
	if duel.is_empty():
		return
	var other := int(duel["b"]) if int(duel["a"]) == int(peer_id) else int(duel["a"])
	_server_end_duel(duel_id, other, "disconnect")
	# Висящие офферы ушедшего тоже гасим.
	for target in _offers.keys().duplicate():
		var o: Dictionary = _offers[target]
		if int(o.get("from", 0)) == int(peer_id):
			_offers.erase(target)

func _on_network_stopped() -> void:
	_duels.clear()
	_duel_of_peer.clear()
	_offers.clear()
	_next_duel_id = 0

## ── Хелперы ────────────────────────────────────────────────────────────────

func _player_pos(peer_id: int) -> Vector3:
	var spawner := _spawner()
	if spawner == null:
		return Vector3.ZERO
	var p: Node = spawner.get_player(int(peer_id))
	if p is Node3D and is_instance_valid(p):
		return p.global_position
	return Vector3.ZERO

func _peer_of(n: Node) -> int:
	if n.has_method("get_net_peer_id"):
		return int(n.call("get_net_peer_id"))
	var v = n.get("net_peer_id")
	return int(v) if v != null else 0

func _spawner() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.root.get_node_or_null("PlayerSpawner")
