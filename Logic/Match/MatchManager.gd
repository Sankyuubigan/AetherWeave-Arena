extends Node
## Матч-менеджер (PRP Фаза 2, спец п.9): единая точка истины о режиме,
## состоянии, командах и слотах участников. CombatRules._match_manager()
## ищет узел /root/MatchManager.
##
## БЕЗ class_name: имя занято автолоадом — class_name с именем автолоада
## в Godot 4 = «hides autoload singleton» (тот же паттерн, что NetworkManager/
## PlayerSpawner/NetCombat). Типизированный доступ — get_node_or_null(
## "/root/MatchManager") + duck-typing.
##
## Авторитет: СЕРВЕР. Все изменения (set_mode/set_state/join/remove/ready)
## валидны только у сервера; в оффлайне менеджер локальный (пробы, одиночка).
## Клиентам уходит снимок _rpc_match_state (authority, reliable) при
## подключении и каждой смене; каждое изменение — лог «было → стало»
## (PRP правило 5).

signal state_changed(old_state: int, new_state: int)
## Любая мутация состава/режима (и применение снимка на клиенте):
## спавнер обновляет team_id в CombatIdentity уже заспавненных игроков.
signal players_changed

var mode: int = MatchTypes.GameMode.COOP_PVE
var state: int = MatchTypes.MatchState.LOBBY
var arena_seed: int = 0
var mobs_ignore_duelists: bool = true
## peer_id -> {"team_id": int, "slot_index": int, "ready": bool}
var players: Dictionary = {}

## ── Машина состояний (PRP Фаза 3) ──────────────────────────────────────────
## Допустимые переходы (Шаг 3.1): «состояние → разрешённые следующие».
## Всё вне таблицы — push_error и отказ (set_state вернёт false).
const _STATE_TRANSITIONS := {
	MatchTypes.MatchState.LOBBY: [MatchTypes.MatchState.LOADING_ARENA],
	MatchTypes.MatchState.LOADING_ARENA: [MatchTypes.MatchState.LOBBY, MatchTypes.MatchState.COUNTDOWN],
	MatchTypes.MatchState.COUNTDOWN: [MatchTypes.MatchState.PLAYING, MatchTypes.MatchState.LOBBY],
	MatchTypes.MatchState.PLAYING: [MatchTypes.MatchState.ROUND_END, MatchTypes.MatchState.LOBBY],
	MatchTypes.MatchState.ROUND_END: [MatchTypes.MatchState.COUNTDOWN, MatchTypes.MatchState.MATCH_END, MatchTypes.MatchState.LOBBY],
	MatchTypes.MatchState.MATCH_END: [MatchTypes.MatchState.LOBBY],
}
## Барьер загрузки (Шаг 3.2): клиенты отвечают c2s_arena_ready; кто не ответил
## за таймаут — исключается из матча (кроме хоста), старт с кем есть.
const LOADING_TIMEOUT_MS := 20000
## Отсчёт до боя: сервер считает по NetworkTime, PLAYING объявляется снимком.
const COUNTDOWN_S := 3.0

var score: Dictionary = {}                # team_id → выигранные раунды
var round_wins_limit: int = 3
var _arena_ready_peers: Dictionary = {}   # peer_id → true
var _loading_deadline_ms: int = 0
var _countdown_deadline_ms: int = 0
var _dead_peers: Dictionary = {}          # peer_id → true (умершие в раунде)
## Ритм-античит (Фаза 3): тик сервера, с которого идёт сетка битов матча
## (TICKS_PER_BEAT = 15 при 30 Гц и BPM 120). -1 = сетка не запущена
## (оффлайн/LOBBY — NetworkTime не тикает без сети).
var beat_zero_tick: int = -1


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
	nm.match_mode_changed.connect(_on_match_mode_changed)
	nm.peer_joined.connect(_on_peer_joined)
	nm.peer_left.connect(_on_peer_left)
	nm.server_disconnected.connect(_on_server_disconnected)
	# ФИКС 4.2 (06-ответ): leave() хоста тоже сбрасывает матч — раньше состав
	# висел и повторный хост в том же процессе показывал «игроков 0 → 3».
	nm.network_stopped.connect(_on_network_stopped)
	# NetCombat стоит ПОСЛЕ MatchManager в автолоадах — коннект отложенным
	# вызовом, когда все автолоады уже в дереве (Шаг 3.3: смерть закрывает раунд).
	call_deferred("_connect_combat")


## ── Сервер: изменения матча ────────────────────────────────────────────────

func set_mode(new_mode: int) -> void:
	if not _server_may_change() or new_mode == mode:
		return
	print("[Match] mode %s → %s" % [_mode_name(mode), _mode_name(new_mode)])
	mode = new_mode
	_assign_teams()
	_broadcast()


func set_state(new_state: int) -> bool:
	if not _server_may_change():
		return false
	if new_state == state:
		return true
	var allowed: Array = _STATE_TRANSITIONS.get(state, [])
	if not allowed.has(new_state):
		# Шаг 3.1: неизвестный переход — ошибка и отказ, не молчаливая смена.
		push_error("[Match] запрещённый переход состояния %s → %s — отказ"
				% [_state_name(state), _state_name(new_state)])
		return false
	print("[Match] state %s → %s" % [_state_name(state), _state_name(new_state)])
	var old := state
	state = new_state
	# Новый раунд на отсчёте: все живы (Шаг 3.3).
	if new_state == MatchTypes.MatchState.COUNTDOWN:
		_dead_peers.clear()
	state_changed.emit(old, new_state)
	_broadcast()
	return true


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
		"arena_seed": arena_seed,
		"mobs_ignore_duelists": mobs_ignore_duelists,
		"beat_zero_tick": beat_zero_tick,
		"players": pl,
		"score": score.duplicate(),
		"round_wins_limit": round_wins_limit,
	}


## Применить снимок (клиент; локальный менеджер в пробах). Ничего не рассылает.
func apply_snapshot(data: Dictionary) -> void:
	print("[Match] снимок: mode %s → %s, state %s → %s, игроков %d → %d" % [
		_mode_name(mode), _mode_name(int(data.get("mode", mode))),
		_state_name(state), _state_name(int(data.get("state", state))),
		players.size(), (data.get("players", {}) as Dictionary).size()])
	mode = int(data.get("mode", mode))
	arena_seed = int(data.get("arena_seed", arena_seed))
	mobs_ignore_duelists = bool(data.get("mobs_ignore_duelists", mobs_ignore_duelists))
	beat_zero_tick = int(data.get("beat_zero_tick", beat_zero_tick))
	var new_state := int(data.get("state", state))
	if new_state != state:
		var old := state
		state = new_state
		state_changed.emit(old, new_state)
	players.clear()
	var pl: Dictionary = data.get("players", {})
	for id in pl.keys():
		var rec: Dictionary = pl[id]
		players[int(id)] = {
			"team_id": int(rec.get("team_id", 0)),
			"slot_index": int(rec.get("slot_index", -1)),
			"ready": bool(rec.get("ready", false)),
		}
	score = (data.get("score", score) as Dictionary).duplicate()
	round_wins_limit = int(data.get("round_wins_limit", round_wins_limit))
	players_changed.emit()


@rpc("authority", "call_remote", "reliable")
func _rpc_match_state(data: Dictionary) -> void:
	apply_snapshot(data)


## ── Машина состояний: барьер загрузки и раунды (PRP Фаза 3.2/3.3) ─────────

func _process(_delta: float) -> void:
	# Клиентский _process зовёт это каждый кадр: _server_may_change() там
	# push_warning'ит — полчище предупреждений в лог. Роль проверяем молча.
	if not NetRole.is_offline() and not NetRole.is_server():
		return
	if state == MatchTypes.MatchState.LOADING_ARENA:
		_poll_loading()
	elif state == MatchTypes.MatchState.COUNTDOWN:
		_poll_countdown()


## Сервер/хост: LOBBY → LOADING_ARENA. Seed уезжает всем в снимке — генерация
## арены детерминирована; счёт нового матча обнуляется.
func start_loading(seed: int = 0) -> bool:
	if not _server_may_change() or state != MatchTypes.MatchState.LOBBY:
		return false
	arena_seed = seed
	score.clear()
	_arena_ready_peers.clear()
	_loading_deadline_ms = Time.get_ticks_msec() + LOADING_TIMEOUT_MS
	if not set_state(MatchTypes.MatchState.LOADING_ARENA):
		return false
	print("[Match] барьер загрузки: ждём %d игроков (таймаут %d с)"
			% [players.size(), LOADING_TIMEOUT_MS / 1000])
	return true


## Любой пир: арена на моей машине загружена. Оффлайн/сервер — локально,
## клиент шлёт c2s_arena_ready серверу.
func confirm_arena_ready() -> void:
	if NetRole.is_offline() or NetRole.is_server():
		_register_arena_ready(1)
	else:
		_rpc_arena_ready.rpc_id(1)


@rpc("any_peer", "call_remote", "reliable")
func _rpc_arena_ready() -> void:
	if not NetRole.is_server():
		return
	_register_arena_ready(multiplayer.get_remote_sender_id())


## Сервер: раунд сыгран (ROUND_END) — следующий раунд на отсчёте.
func start_next_round() -> bool:
	if not _server_may_change() or state != MatchTypes.MatchState.ROUND_END:
		return false
	return _begin_countdown()


func _register_arena_ready(peer_id: int) -> void:
	if state != MatchTypes.MatchState.LOADING_ARENA:
		return
	_arena_ready_peers[peer_id] = true
	print("[Match] арена готова у пира %d (%d/%d)"
			% [peer_id, _arena_ready_peers.size(), players.size()])
	for pid in players.keys():
		if not _arena_ready_peers.has(int(pid)):
			return
	_begin_countdown()


func _begin_countdown() -> bool:
	if state != MatchTypes.MatchState.LOADING_ARENA \
			and state != MatchTypes.MatchState.ROUND_END:
		return false
	# Отсчёт считает ТОЛЬКО сервер локальным монотонным таймером и объявляет
	# PLAYING снимком — у всех пиров переход один и тот же. NetworkTime
	# (netfox) не тикает без start() и peer'а — оффлайн и пробы им не живут.
	_countdown_deadline_ms = Time.get_ticks_msec() + int(COUNTDOWN_S * 1000.0)
	# Ритм-античит (Фаза 3): якорь сетки битов сервера на старте отсчёта.
	# NetworkTime не тикает оффлайн и в голых пробах — ставим только в сети.
	if not NetRole.is_offline():
		var nt := get_node_or_null("/root/NetworkTime")
		if nt != null:
			beat_zero_tick = int(nt.get("tick"))
	if not set_state(MatchTypes.MatchState.COUNTDOWN):
		return false
	print("[Match] отсчёт %.0f с до боя" % COUNTDOWN_S)
	return true


## Шаг 3.2: опоздавшие (кроме хоста) исключаются из матча по таймауту, старт
## с кем есть. Не хватает только хоста — просто ждём дальше.
func _poll_loading() -> void:
	var now := Time.get_ticks_msec()
	if now < _loading_deadline_ms:
		return
	var stragglers: Array = []
	for pid in players.keys():
		if int(pid) != 1 and not _arena_ready_peers.has(int(pid)):
			stragglers.append(int(pid))
	for pid in stragglers:
		print("[Match] пир %d не подтвердил загрузку за %d с — исключён"
				% [pid, LOADING_TIMEOUT_MS / 1000])
		remove_player(pid)
	if players.is_empty():
		set_state(MatchTypes.MatchState.LOBBY)
		return
	for pid in players.keys():
		if not _arena_ready_peers.has(int(pid)):
			_loading_deadline_ms = Time.get_ticks_msec() + LOADING_TIMEOUT_MS
			return
	_begin_countdown()


func _poll_countdown() -> void:
	if Time.get_ticks_msec() >= _countdown_deadline_ms:
		set_state(MatchTypes.MatchState.PLAYING)


## Шаг 3.3: смерть игрока (NetCombat.player_died, только сервер) — последний
## в команде пал, раунд закрывается. В COOP раундов нет.
func _connect_combat() -> void:
	var nc := get_node_or_null("/root/NetCombat")
	if nc != null and not nc.player_died.is_connected(_on_player_died):
		nc.player_died.connect(_on_player_died)


func _on_player_died(peer_id: int) -> void:
	if not _server_may_change() or state != MatchTypes.MatchState.PLAYING:
		return
	_dead_peers[int(peer_id)] = true
	var winner := _round_winner()
	if winner == 0:
		return
	_end_round(winner)


## 0 = раунд продолжается. Заканчивается, когда ровно одна команда сохранила
## живых, а в матче есть минимум две команды (одиночку/COOP не трогаем).
func _round_winner() -> int:
	if mode == MatchTypes.GameMode.COOP_PVE:
		return 0
	var alive_by_team := {}
	for pid in players.keys():
		var t := int((players[pid] as Dictionary).get("team_id", 0))
		var alive := 0 if _dead_peers.has(int(pid)) else 1
		alive_by_team[t] = int(alive_by_team.get(t, 0)) + alive
	if alive_by_team.size() < 2:
		return 0
	var winners: Array = []
	for t in alive_by_team.keys():
		if int(alive_by_team[t]) > 0:
			winners.append(int(t))
	if winners.size() != 1:
		return 0
	return int(winners[0])


func _end_round(winner_team: int) -> void:
	score[winner_team] = int(score.get(winner_team, 0)) + 1
	print("[Match] раунд за команду %d — счёт %s (лимит %d)"
			% [winner_team, str(score), round_wins_limit])
	# Путь строго по таблице: PLAYING → ROUND_END → (лимит достигнут) MATCH_END.
	set_state(MatchTypes.MatchState.ROUND_END)
	if int(score[winner_team]) >= round_wins_limit:
		set_state(MatchTypes.MatchState.MATCH_END)


## ── Внутреннее ─────────────────────────────────────────────────────────────

## Менять матч может сервер; в оффлайне (пробы, одиночка) — локальный менеджер.
func _server_may_change() -> bool:
	if not NetRole.is_offline() and not NetRole.is_server():
		push_warning("[Match] смена матча не с сервера — игнорирую")
		return false
	return true


## Команды/слоты по режиму: COOP — все ALPHA, слот = порядковый (кольцо
## spawn_offsets); командные — чётный индекс ALPHA, нечётный BRAVO, слот =
## счётчик внутри команды (сторона X = команда, z = чётность слота).
func _assign_teams() -> void:
	var ids := players.keys()
	ids.sort()
	var slot_a := 0
	var slot_b := 0
	for i in range(ids.size()):
		var pid := int(ids[i])
		var team := MatchTypes.TeamId.TEAM_ALPHA
		var slot := i
		if mode != MatchTypes.GameMode.COOP_PVE and i % 2 == 1:
			team = MatchTypes.TeamId.TEAM_BRAVO
			slot = slot_b
			slot_b += 1
		else:
			slot = slot_a
			slot_a += 1
		players[pid] = {
			"team_id": team,
			"slot_index": slot,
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
	# ФИКС 4.1 (06-ответ): повторный хост в том же процессе оставлял мёртвые
	# записи пиров — чистим состав и сбрасываем машину состояний ДО записи хоста.
	players.clear()
	state = MatchTypes.MatchState.LOBBY
	players[1] = {"team_id": MatchTypes.TeamId.TEAM_ALPHA, "slot_index": 0, "ready": false}
	_assign_teams()


func _on_match_mode_changed(new_mode: int) -> void:
	set_mode(new_mode)


func _on_peer_joined(peer_id: int) -> void:
	join_player(peer_id)


func _on_peer_left(peer_id: int) -> void:
	remove_player(peer_id)


func _on_server_disconnected() -> void:
	if NetRole.is_server():
		return
	print("[Match] сервер ушёл — сброс матча к LOBBY/COOP")
	players.clear()
	mode = MatchTypes.GameMode.COOP_PVE
	state = MatchTypes.MatchState.LOBBY
	players_changed.emit()


## ФИКС 4.2 (06-ответ): leave() хоста — тот же полный сброс, что и при
## server_disconnected (единая SSOT-логика сброса матча).
func _on_network_stopped() -> void:
	print("[Match] сеть остановлена — сброс матча к LOBBY/COOP")
	players.clear()
	mode = MatchTypes.GameMode.COOP_PVE
	state = MatchTypes.MatchState.LOBBY
	players_changed.emit()


func _mode_name(m: int) -> String:
	var keys := MatchTypes.GameMode.keys()
	return String(keys[m]) if m >= 0 and m < keys.size() else str(m)


func _state_name(s: int) -> String:
	var keys := MatchTypes.MatchState.keys()
	return String(keys[s]) if s >= 0 and s < keys.size() else str(s)
