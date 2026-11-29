extends Node
## Единая точка сетевой жизни (SPEC §2.7): хост/коннект/дисконнект, режим
## матча, реестр игроков. Транспорт за интерфейсом (PRP Шаг 6.1): ENet/IP —
## ENetTransport, Steam-лобби — SteamTransport (Шаг 6.2). Меню и спавнер
## о конкретном транспорте не знают.
##
## Инвариант ролей: этот узел НЕ решает «кто локальный игрок» — это делает
## NetRole по peer_id. Здесь только транспорт и состояние матча.
##
## Оффлайн (сингл) — валидное состояние: peer == OfflineMultiplayerPeer,
## is_server() == true, режим COOP_PVE. Игра не должна замечать разницы.

signal server_started(port: int)
signal joined_server(peer_id: int)
signal connection_failed()
signal server_disconnected()
signal peer_joined(peer_id: int)
signal peer_left(peer_id: int)
signal match_mode_changed(mode: int)
## ФИКС 4.2 (06-ответ): сеть полностью остановлена (leave() хоста). Слушатели
## (MatchManager, PlayerSpawner) чистят состояние матча и переспавнивают
## оффлайн-персонажа. server_disconnected — отдельный сигнал для клиента.
signal network_stopped()
## В3 (ССОТ «24.11.26 Кооператив (сеть).md»): запись игрока обновлена
## (регистрация/лоадаут/статистика). UI может перерисовать список.
signal profile_updated(peer_id: int)

const DEFAULT_PORT := 7777
const MAX_CLIENTS := 8
const SERVER_PEER_ID := 1
const TRANSPORT_ENET := "enet"
const TRANSPORT_STEAM := "steam"

## Режим текущего матча. В оффлайне — кооп.
var match_mode: int = MatchTypes.GameMode.COOP_PVE
## Порт, который слушает хост (для UI и логов).
var host_port: int = DEFAULT_PORT
## Адрес, к которому подключились (клиентская сторона).
var server_address: String = ""
## id пира, который нас хостит (на клиенте), иначе 0.
var host_peer_id: int = 0

var _is_hosting := false
## Активный транспорт (PRP Шаг 6.1): ENet или Steam. null = оффлайн.
var _transport: NetworkTransport = null
## Пинг: peer_id -> мс (RTT). -1 = ещё не измерен.
var _pings: Dictionary = {}
var _ping_sent: Dictionary = {}
var _last_ping_at: int = 0
const PING_INTERVAL_MS := 1000
const PING_TIMEOUT_MS := 5000

## В3: рантайм-реестр записей по peer_id (SSOT профиля). Геймплей читает
## get_player_record() — без «if offline» по коду; оффлайн-фолбэк —
## PlayerSession.record (наш профиль). Наполняют: сервер после валидации
## лоадаута (NetCombat._rpc_loadout) и PlayerSession (свой, оффлайн).
var _records: Dictionary = {}

func _ready() -> void:
	# Автолоад: переживает смену сцен, поэтому сигналы дерева подписываем один раз.
	if not multiplayer.peer_connected.is_connected(_on_peer_connected):
		multiplayer.peer_connected.connect(_on_peer_connected)
	if not multiplayer.peer_disconnected.is_connected(_on_peer_disconnected):
		multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	if not multiplayer.connected_to_server.is_connected(_on_connected_to_server):
		multiplayer.connected_to_server.connect(_on_connected_to_server)
	if not multiplayer.connection_failed.is_connected(_on_connection_failed):
		multiplayer.connection_failed.connect(_on_connection_failed)
	if not multiplayer.server_disconnected.is_connected(_on_server_disconnected):
		multiplayer.server_disconnected.connect(_on_server_disconnected)
	_apply_cli_args()

## CLI (тест пинга без UI): `-- --server --port=7777 [--mode=coop|1v1|2v2|pvpve]`
## или `-- --connect=1.2.3.4 --port=7777`. Аргументы берём ПОСЛЕ `--`,
## чтобы не конфликтовать с флагами движка (--headless и т.п.).
func _apply_cli_args() -> void:
	var args := OS.get_cmdline_user_args()
	if args.is_empty():
		return
	var port := DEFAULT_PORT
	var mode := MatchTypes.GameMode.COOP_PVE
	var address := ""
	var want_server := false
	for a in args:
		var arg := String(a)
		if arg == "--server" or arg == "--host":
			want_server = true
		elif arg.begins_with("--port="):
			port = int(arg.substr(7))
		elif arg.begins_with("--connect="):
			address = arg.substr(10)
		elif arg.begins_with("--mode="):
			mode = _parse_mode(arg.substr(7))
	if want_server:
		# Отложенно: на момент _ready автолоады-соседи ещё не готовы.
		host_game.call_deferred(port, mode)
	elif address != "":
		join_game.call_deferred(address, port)

static func _parse_mode(name: String) -> int:
	match name.to_lower():
		"coop", "coop_pve", "pve": return MatchTypes.GameMode.COOP_PVE
		"1v1", "pvp_1v1": return MatchTypes.GameMode.PVP_1V1
		"2v2", "pvp_2v2": return MatchTypes.GameMode.PVP_2V2
		"pvpve", "pvpe", "pvpve_teams": return MatchTypes.GameMode.PVPVE_TEAMS
	return MatchTypes.GameMode.COOP_PVE

var _diag_at: int = 0

func _process(_delta: float) -> void:
	_pump_ping()
	# Диагностика для CLI-теста пинга: раз в 3 с печатаем состояние.
	if not is_networked():
		return
	var now := Time.get_ticks_msec()
	if now - _diag_at < 3000:
		return
	_diag_at = now
	var pings: Array[String] = []
	for id in get_peer_ids():
		pings.append("%d=%dms" % [id, get_peer_ping(id)])
	print("[NetDiag] %s mode=%s peers=%d ping[%s]" % [
		"HOST" if is_hosting() else "CLIENT", _mode_name(match_mode),
		get_peer_ids().size(), ", ".join(pings)])

## ── Хостинг ────────────────────────────────────────────────────────────────

## Поднять сервер по ENet/IP (listen-сервер: хост сам тоже играет).
func host_game(port: int = DEFAULT_PORT, mode: int = MatchTypes.GameMode.COOP_PVE) -> Error:
	if not NetRole.is_offline():
		push_warning("[Net] host_game: уже в сети, сначала leave()")
		return ERR_ALREADY_IN_USE
	var t := _make_transport(TRANSPORT_ENET)
	return _adopt_host(t, t.host(port), port, mode)


## Поднять сервер через Steam-лобби (PRP Шаг 6.2). Лобби создаётся
## АСИНХРОННО (сигнал lobby_created), поэтому это корутина — меню ждёт.
## Возвращает OK, когда peer привязан к лобби; id лобби — get_lobby_id().
func host_game_steam(mode: int = MatchTypes.GameMode.COOP_PVE) -> Error:
	if not NetRole.is_offline():
		push_warning("[Net] host_game_steam: уже в сети, сначала leave()")
		return ERR_ALREADY_IN_USE
	var t := _make_transport(TRANSPORT_STEAM)
	var err := t.host(DEFAULT_PORT)
	if err != OK:
		return err
	# Корутина транспорта: готовность лобби или отказ (таймаут).
	var lobby: int = await t.wait_lobby()
	if lobby <= 0:
		push_error("[Net] Steam-лобби не создалось (таймаут/отказ)")
		return ERR_CANT_CREATE
	return _adopt_host(t, OK, 0, mode)


## Подключиться к хосту по IP (тест пинга между городами — проброс порта/VPN).
func join_game(address: String, port: int = DEFAULT_PORT) -> Error:
	if not NetRole.is_offline():
		push_warning("[Net] join_game: уже в сети, сначала leave()")
		return ERR_ALREADY_IN_USE
	var t := _make_transport(TRANSPORT_ENET)
	return _adopt_join(t, t.join(address, port), address, port)


## Подключиться к Steam-лобби по id (address = lobby_id, PRP Шаг 6.2).
func join_game_steam(lobby_id: String) -> Error:
	if not NetRole.is_offline():
		push_warning("[Net] join_game_steam: уже в сети, сначала leave()")
		return ERR_ALREADY_IN_USE
	var t := _make_transport(TRANSPORT_STEAM)
	return _adopt_join(t, t.join(lobby_id, 0), lobby_id, 0)


## Выйти в оффлайн (закрыть сервер/отключиться).
func leave() -> void:
	if NetRole.is_offline():
		return
	_drop_transport()
	multiplayer.multiplayer_peer = null
	_is_hosting = false
	host_peer_id = 0
	server_address = ""
	_records.clear()  # В3: записи сессии не переживают выход в оффлайн
	# ФИКС 4.2 (06-ответ): сигнал ПОСЛЕ сброса пира — слушатели видят оффлайн.
	network_stopped.emit()
	print("[Net] вышли в оффлайн")

## ── Состояние ──────────────────────────────────────────────────────────────

## id активного транспорта ("enet"/"steam"), оффлайн — "".
func transport_id() -> String:
	return _transport.transport_id() if _transport != null else ""


## id лобби текущего матча (Steam-хост передаёт его другу), не в Steam — "".
func get_lobby_id() -> String:
	return _transport.get_lobby_id() if _transport != null else ""

func is_hosting() -> bool:
	return _is_hosting

## Идёт ли реальная сетевая сессия (не оффлайн-сингл).
func is_networked() -> bool:
	return not NetRole.is_offline()

## В3: запись игрока по peer_id (SSOT профиля). Порядок: реестр сессии →
## свой профиль (PlayerSession, оффлайн/локальный хост). null = незнакомый
## peer — вызывающий решает сам (обычно берёт дефолт PlayerRecord.new()).
func get_player_record(peer_id: int) -> PlayerRecord:
	if _records.has(peer_id):
		return _records[peer_id]
	var ps := get_node_or_null("/root/PlayerSession")
	if ps != null and int(ps.record.peer_id) == peer_id:
		return ps.record
	return null

## В3: зарегистрировать/обновить запись пира (сервер после валидации
## лоадаута; PlayerSession — свой оффлайн-профиль).
func set_player_record(peer_id: int, rec: PlayerRecord) -> void:
	_records[peer_id] = rec
	profile_updated.emit(peer_id)

## Список peer_id всех подключённых (на сервере — включая себя).
func get_peer_ids() -> Array[int]:
	var out: Array[int] = []
	if not is_networked():
		return out
	if NetRole.is_server():
		out.append(SERVER_PEER_ID)
		for id in multiplayer.get_peers():
			out.append(id)
	else:
		if host_peer_id != 0:
			out.append(host_peer_id)
		out.append(multiplayer.get_unique_id())
	return out

## Задержка до пира (мс, полный RTT). ENetConnection в Godot 4.8 НЕ отдаёт
## per-peer RTT (есть только HOST_TOTAL_*), поэтому пинг меряем сами:
## _rpc_ping(отправка) → сервер мгновенно отвечает _rpc_pong(эхо) → RTT.
## Возвращает -1, пока измерение не пришло (первый кадр), 0 в оффлайне.
func get_peer_ping(peer_id: int) -> int:
	if not is_networked():
		return 0
	# Свой пир не измеряем: пинг до себя — ноль по определению.
	if peer_id == multiplayer.get_unique_id():
		return 0
	return int(_pings.get(peer_id, -1))

## Периодический замер пинга (зовётся из _process автолоада).
func _pump_ping() -> void:
	if not is_networked():
		return
	# ФИКС 5.2 (06-ответ): пир в процессе подключения/сброса — RPC по нему
	# шумел «No multiplayer peer is assigned» в логе.
	var peer := multiplayer.multiplayer_peer
	if peer == null or peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		return
	var now := Time.get_ticks_msec()
	for id in _ping_sent.keys():
		if now - int(_ping_sent[id]) > PING_TIMEOUT_MS:
			_pings[id] = -1
			_ping_sent.erase(id)
	if now - _last_ping_at < PING_INTERVAL_MS:
		return
	_last_ping_at = now
	if NetRole.is_server():
		# Сервер опрашивает всех клиентов.
		for id in multiplayer.get_peers():
			_ping_sent[id] = now
			_rpc_ping.rpc_id(id, now)
	else:
		# Клиент опрашивает сервер.
		_ping_sent[SERVER_PEER_ID] = now
		_rpc_ping.rpc_id(SERVER_PEER_ID, now)

@rpc("any_peer", "call_remote", "unreliable")
func _rpc_ping(sent_at: int) -> void:
	# Эхо: возвращаем ровно то, что прислали (никакой логики — только замер).
	if NetRole.is_server():
		_rpc_pong.rpc_id(multiplayer.get_remote_sender_id(), sent_at)
	else:
		_rpc_pong.rpc_id(SERVER_PEER_ID, sent_at)

# any_peer: отвечает ОБЕ стороны (сервер шлёт пинг клиенту, клиент отвечает).
# С "authority" клиент не мог ответить → пинг у хоста всегда был -1.
@rpc("any_peer", "call_remote", "unreliable")
func _rpc_pong(sent_at: int) -> void:
	var sender := multiplayer.get_remote_sender_id()
	if sender == 0:
		sender = SERVER_PEER_ID
	_pings[sender] = Time.get_ticks_msec() - sent_at
	_ping_sent.erase(sender)

## Сводка по соединению для HUD/лога теста пинга.
func get_net_stats() -> Dictionary:
	var stats := {
		"networked": is_networked(),
		"hosting": _is_hosting,
		"mode": match_mode,
		"mode_name": _mode_name(match_mode),
		"transport": transport_id(),
		"peers": get_peer_ids(),
		"port": host_port,
		"address": server_address,
		"lobby_id": get_lobby_id(),
	}
	if is_networked():
		var pings := {}
		for id in get_peer_ids():
			pings[id] = get_peer_ping(id)
		stats["pings"] = pings
	return stats

## ── Внутреннее ─────────────────────────────────────────────────────────────

## Фабрика транспорта (PRP Шаг 6.1): NetworkManager знает только интерфейс.
func _make_transport(id: String) -> NetworkTransport:
	if id == TRANSPORT_STEAM:
		return SteamTransport.new()
	return ENetTransport.new()


## Общая «приёмка» хоста: peer готов, назначаем и включаем состояние.
func _adopt_host(t: NetworkTransport, err: int, port: int, mode: int) -> Error:
	if err != OK:
		return err
	multiplayer.multiplayer_peer = t.get_peer()
	_transport = t
	_is_hosting = true
	host_port = port
	host_peer_id = SERVER_PEER_ID
	_set_mode(mode)
	print("[Net] сервер поднят (%s), порт %d, режим %s" % [t.transport_id(), port, _mode_name(mode)])
	server_started.emit(port)
	return OK


## Общая «приёмка» подключения клиента.
func _adopt_join(t: NetworkTransport, err: int, address: String, port: int) -> Error:
	if err != OK:
		return err
	multiplayer.multiplayer_peer = t.get_peer()
	_transport = t
	server_address = address
	host_port = port
	_is_hosting = false
	print("[Net] подключаюсь (%s): %s" % [t.transport_id(), address])
	return OK


func _drop_transport() -> void:
	if _transport != null:
		_transport.close()
		_transport = null


func _set_mode(mode: int) -> void:
	if match_mode == mode:
		return
	match_mode = mode
	match_mode_changed.emit(mode)

static func _mode_name(mode: int) -> String:
	match mode:
		MatchTypes.GameMode.COOP_PVE: return "COOP_PVE"
		MatchTypes.GameMode.PVP_1V1: return "PVP_1V1"
		MatchTypes.GameMode.PVP_2V2: return "PVP_2V2"
		MatchTypes.GameMode.PVPVE_TEAMS: return "PVPVE_TEAMS"
	return "?"

func _on_peer_connected(peer_id: int) -> void:
	print("[Net] подключился пир %d" % peer_id)
	peer_joined.emit(peer_id)

func _on_peer_disconnected(peer_id: int) -> void:
	print("[Net] отключился пир %d" % peer_id)
	_records.erase(peer_id)  # В3: запись пира сессии больше не нужна
	peer_left.emit(peer_id)

func _on_connected_to_server() -> void:
	var my_id := multiplayer.get_unique_id()
	host_peer_id = SERVER_PEER_ID
	print("[Net] подключены к серверу, наш peer_id=%d" % my_id)
	joined_server.emit(my_id)

func _on_connection_failed() -> void:
	print("[Net] НЕ удалось подключиться к %s:%d" % [server_address, host_port])
	_drop_transport()
	multiplayer.multiplayer_peer = null
	connection_failed.emit()

func _on_server_disconnected() -> void:
	print("[Net] сервер закрыл соединение")
	_drop_transport()
	multiplayer.multiplayer_peer = null
	_is_hosting = false
	server_disconnected.emit()
