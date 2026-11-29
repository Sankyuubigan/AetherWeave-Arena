extends NetworkTransport
class_name SteamTransport
## Steam-реализация транспорта (PRP Фаза 6, Шаг 6.2) на SteamMultiplayerPeer.
##
## Хост: Steam.createLobby → лобби создаётся АСИНХРОННО (сигнал
## lobby_created) → host_with_lobby(lobby_id). Поэтому host() возвращает OK
## сразу после createLobby, а завершение ждёт NetworkManager через
## wait_lobby() (корутина). Клиент: connect_to_lobby(lobby_id) синхронно
## возвращает Error, соединение доезжает само — как create_client у ENet.
##
## Инициализация Steam ТОЛЬКО если клиент Steam запущен (isSteamRunning),
## иначе ERR_UNAVAILABLE — меню показывает «Steam недоступен» и остаётся
## на ENet (PRP Шаг 6.2). Для разработки appid 480 (steam_appid.txt рядом
## с exe). Steam — синглтон GDExtension (не Node): достаём через Engine,
## чтобы скрипт парсился в любом контексте (-s, check_parse).

const DEV_APP_ID := 480
const LOBBY_TYPE_PUBLIC := 2
const MAX_LOBBY_MEMBERS := 8
const LOBBY_WAIT_MS := 10000
## lobby_created.connect == 1 (k_EChatRoomEnterResponseSuccess).
const ENTER_RESPONSE_SUCCESS := 1

var _steam: Object = null
var _peer: SteamMultiplayerPeer = null
var _lobby_id: int = 0
var _steam_ready := false
var _failed := false


func host(_port: int) -> Error:
	# port для Steam не используется: лобби вместо адреса (PRP Шаг 6.2).
	if not _ensure_steam():
		return ERR_UNAVAILABLE
	_failed = false
	_lobby_id = 0
	_steam.lobby_created.connect(_on_lobby_created)
	_steam.createLobby(LOBBY_TYPE_PUBLIC, MAX_LOBBY_MEMBERS)
	return OK


## Корутина: ждёт lobby_created → host_with_lobby → peer готов.
## Возвращает id лобби (0 = не создалось за таймаут / отказ Steam).
func wait_lobby(timeout_ms: int = LOBBY_WAIT_MS) -> int:
	var tree := Engine.get_main_loop() as SceneTree
	var deadline := Time.get_ticks_msec() + timeout_ms
	while _lobby_id == 0 and not _failed and Time.get_ticks_msec() < deadline:
		if tree == null:
			return 0
		await tree.process_frame
	if _lobby_id == 0:
		return 0
	return _lobby_id


func join(address: String, _port: int) -> Error:
	if not _ensure_steam():
		return ERR_UNAVAILABLE
	var lobby := int(address.strip_edges())
	if lobby <= 0:
		push_error("[Steam] join: некорректный lobby_id: «%s»" % address)
		return ERR_INVALID_PARAMETER
	var peer := SteamMultiplayerPeer.new()
	var err := peer.connect_to_lobby(lobby)
	if err != OK:
		push_error("[Steam] connect_to_lobby(%d) → %s" % [lobby, error_string(err)])
		return err
	_peer = peer
	_lobby_id = lobby
	return OK


func close() -> void:
	if _peer != null:
		_peer.close()
	_peer = null
	if _steam != null:
		if _lobby_id != 0:
			_steam.leaveLobby(_lobby_id)
		if _steam.lobby_created.is_connected(_on_lobby_created):
			_steam.lobby_created.disconnect(_on_lobby_created)
	_lobby_id = 0


func is_active() -> bool:
	return _peer != null


func get_peer() -> MultiplayerPeer:
	return _peer


func transport_id() -> String:
	return "steam"


func get_lobby_id() -> String:
	return str(_lobby_id) if _lobby_id != 0 else ""


## Инициализация только при запущенном клиенте Steam (PRP Шаг 6.2).
func _ensure_steam() -> bool:
	if _steam_ready:
		return true
	if not Engine.has_singleton("Steam"):
		push_warning("[Steam] синглтон Steam не зарегистрирован (GodotSteam не загружен)")
		return false
	# В headless Steam НЕ инициализируем: клиентский GodotSteam в -s/headless
	# зависает в steamInit (init ждёт main loop/Steam-клиент — проверено
	# 28.11.26: rc=124 на всех вариантах). Выделенному серверу и пробам
	# Steam-транспорт не нужен; реальный Steam-тест — окно игры.
	if DisplayServer.get_name() == "headless":
		push_warning("[Steam] headless: Steam-транспорт отключён (ENet доступен)")
		return false
	_steam = Engine.get_singleton("Steam")
	if not _steam.isSteamRunning():
		push_warning("[Steam] клиент Steam не запущен — транспорт недоступен (остаёмся на ENet)")
		return false
	# appid 480 для разработки (steam_appid.txt рядом с exe);
	# embed_callbacks=true — обязательный флаг GDExtension-сборки GodotSteam.
	# Контракт этой сборки (проверено ClassDB 28.11.26): steamInit -> bool,
	# get_steam_init_result() -> Dictionary (детали, НЕ int — не путать).
	var ok := bool(_steam.steamInit(DEV_APP_ID, true))
	if not ok:
		push_error("[Steam] steamInit вернул false — Steam-транспорт недоступен")
		return false
	_steam_ready = true
	return true


func _on_lobby_created(connect: int, lobby_id: int) -> void:
	# Одноразовый листенер: убираем сразу, чтобы транспорт не держал подписку.
	if _steam != null and _steam.lobby_created.is_connected(_on_lobby_created):
		_steam.lobby_created.disconnect(_on_lobby_created)
	if connect != ENTER_RESPONSE_SUCCESS:
		push_error("[Steam] createLobby → connect=%d (успех=%d)" % [connect, ENTER_RESPONSE_SUCCESS])
		_failed = true
		return
	var peer := SteamMultiplayerPeer.new()
	var err := peer.host_with_lobby(lobby_id)
	if err != OK:
		push_error("[Steam] host_with_lobby(%d) → %s" % [lobby_id, error_string(err)])
		_failed = true
		return
	_peer = peer
	_lobby_id = lobby_id
