extends Node
## Матч-менеджер (единственный общий сервер, решение спеца 07-ответ):
## единая точка истины о командах и слотах участников. CombatRules._match_manager()
## ищет узел /root/MatchManager.
##
## БЕЗ class_name: имя занято автолоадом — class_name с именем автолоада
## в Godot 4 = «hides autoload singleton» (тот же паттерн, что NetworkManager/
## PlayerSpawner/NetCombat). Типизированный доступ — get_node_or_null(
## "/root/MatchManager") + duck-typing.
##
## Авторитет: СЕРВЕР. Состав меняется только у сервера; в оффлайне менеджер
## локальный (пробы, одиночка). Клиентам уходит снимок _rpc_match_state
## (authority, reliable) при подключении и каждой смене.
##
## Машина состояний/раунды УДАЛЕНА (правка спеца #5): в проде state всегда
## LOBBY, `start_loading`/`set_state` мёртвы. Матч — это весь сервер, PvP
## включается ПРОСТРАНСТВОМ (PvpZone), а не режимом.

signal players_changed

var mode: int = MatchTypes.GameMode.OPEN_WORLD
var state: int = MatchTypes.MatchState.LOBBY
var mobs_ignore_duelists: bool = true
## peer_id -> {"team_id": int, "slot_index": int, "ready": bool}
var players: Dictionary = {}


func _net() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.root.get_node_or_null("NetworkManager")


func _ready() -> void:
	var nm := _net()
	if nm == null:
		return
	nm.server_started.connect(_on_server_started)
	nm.peer_joined.connect(_on_peer_joined)
	nm.peer_left.connect(_on_peer_left)
	nm.server_disconnected.connect(_on_server_disconnected)
	# leave() хоста тоже сбрасывает матч — раньше состав висел и повторный хост
	# в том же процессе показывал «игроков 0 → 3».
	nm.network_stopped.connect(_on_network_stopped)


## ── Сервер: изменения матча ────────────────────────────────────────────────

## Режимов больше нет: вызов оставлен как no-op для старых проб/скриптов.
func set_mode(_new_mode: int) -> void:
	print("[Match] режим один (OPEN_WORLD) — запрос режима проигнорирован")


func set_mobs_ignore_duelists(v: bool) -> void:
	if not _server_may_change() or v == mobs_ignore_duelists:
		return
	print("[Match] mobs_ignore_duelists %s → %s" % [mobs_ignore_duelists, v])
	mobs_ignore_duelists = v
	_broadcast()


## Сервер: новый участник. Команды/слоты пересобираются ЦЕЛИКОМ —
## детерминизм на всех пирах важнее стабильности слотов.
func join_player(peer_id: int) -> void:
	if not _server_may_change() or players.has(peer_id):
		return
	print("[Match] пир %d вошёл в матч (было %d)" % [peer_id, players.size()])
	# Сначала САМ ПИР: _assign_teams пересобирает только существующие записи —
	# без добавления новый пир выпадал из матча молча (гейт 2.1 поймал).
	players[peer_id] = {
		"team_id": MatchTypes.TeamId.NEUTRAL,
		"slot_index": -1,
		"ready": false,
	}
	_assign_teams()
	_broadcast()


func remove_player(peer_id: int) -> void:
	if not _server_may_change() or not players.has(peer_id):
		return
	players.erase(peer_id)
	print("[Match] пир %d вышел из матча (осталось %d)" % [peer_id, players.size()])
	_assign_teams()
	_broadcast()


func set_ready(peer_id: int, ready: bool) -> void:
	if not _server_may_change() or not players.has(peer_id):
		return
	var rec: Dictionary = players[peer_id]
	if bool(rec.get("ready", false)) == ready:
		return
	rec["ready"] = ready
	print("[Match] пир %d ready → %s" % [peer_id, ready])
	_broadcast()


## ── Чтение ─────────────────────────────────────────────────────────────────

func get_team_of(peer_id: int) -> int:
	var rec: Dictionary = players.get(peer_id, {})
	return int(rec.get("team_id", MatchTypes.TeamId.NEUTRAL))


func get_slot_of(peer_id: int) -> int:
	var rec: Dictionary = players.get(peer_id, {})
	return int(rec.get("slot_index", -1))


func get_player_ids() -> Array:
	return players.keys()


## ── Снимок (сервер → клиенты) ──────────────────────────────────────────────

func snapshot() -> Dictionary:
	var pl := {}
	for id in players.keys():
		var rec: Dictionary = players[id]
		pl[int(id)] = {
			"team_id": int(rec.get("team_id", 0)),
			"slot_index": int(rec.get("slot_index", -1)),
			"ready": bool(rec.get("ready", false)),
		}
	return {
		"mode": mode,
		"state": state,
		"mobs_ignore_duelists": mobs_ignore_duelists,
		"players": pl,
	}


## Применить снимок (клиент; локальный менеджер в пробах). Ничего не рассылает.
func apply_snapshot(data: Dictionary) -> void:
	print("[Match] снимок: игроков %d → %d" % [
		players.size(), (data.get("players", {}) as Dictionary).size()])
	mobs_ignore_duelists = bool(data.get("mobs_ignore_duelists", mobs_ignore_duelists))
	players.clear()
	var pl: Dictionary = data.get("players", {})
	for id in pl.keys():
		var rec: Dictionary = pl[id]
		players[int(id)] = {
			"team_id": int(rec.get("team_id", 0)),
			"slot_index": int(rec.get("slot_index", -1)),
			"ready": bool(rec.get("ready", false)),
		}
	players_changed.emit()


@rpc("authority", "call_remote", "reliable")
func _rpc_match_state(data: Dictionary) -> void:
	apply_snapshot(data)


## ── Внутреннее ─────────────────────────────────────────────────────────────

## Менять матч может сервер; в оффлайне (пробы, одиночка) — локальный менеджер.
func _server_may_change() -> bool:
	if not NetRole.is_offline() and not NetRole.is_server():
		push_warning("[Match] смена матча не с сервера — игнорирую")
		return false
	return true


## Один общий сервер: все ALPHA, слот = порядковый индекс (кольцо
## spawn_offsets). PvP определяется зоной, а не командой в матче.
func _assign_teams() -> void:
	var ids := players.keys()
	ids.sort()
	for i in range(ids.size()):
		var pid := int(ids[i])
		players[pid] = {
			"team_id": MatchTypes.TeamId.TEAM_ALPHA,
			"slot_index": i,
			"ready": bool((players.get(pid, {}) as Dictionary).get("ready", false)),
		}
	players_changed.emit()


func _broadcast() -> void:
	if not NetRole.is_server():
		return
	_rpc_match_state.rpc(snapshot())


func _on_server_started(_port: int) -> void:
	if NetRole.is_offline():
		return
	players.clear()
	players[1] = {"team_id": MatchTypes.TeamId.TEAM_ALPHA, "slot_index": 0, "ready": false}
	_assign_teams()


func _on_peer_joined(peer_id: int) -> void:
	join_player(peer_id)


func _on_peer_left(peer_id: int) -> void:
	remove_player(peer_id)


func _on_server_disconnected() -> void:
	if NetRole.is_server():
		return
	print("[Match] сервер ушёл — сброс матча")
	players.clear()
	players_changed.emit()


func _on_network_stopped() -> void:
	print("[Match] сеть остановлена — сброс матча")
	players.clear()
	players_changed.emit()
