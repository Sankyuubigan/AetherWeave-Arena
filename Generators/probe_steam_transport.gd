extends SceneTree
## Гейты PRP Фаза 6, Шаг 6.2 (Steam-транспорт, спец п.10):
##   1) Steam-инициализация ТОЛЬКО при запущенном Steam: без клиента
##      Steam host()/join() = ERR_UNAVAILABLE, ничего не падает;
##   2) ENet-путь через интерфейс работает как раньше (NetworkManager
##      host_game → transport_id "enet" → leave);
##   3) join с мусорным lobby_id → ERR_INVALID_PARAMETER без краша;
##   4) если клиент Steam ЗАПУЩЕН — лобби реально создаётся (id != 0).
## Второй клиент по lobby_id двумя машинами — вручную, вне автоматики
## (PRP Шаг 6.2: «Реальный Steam-тест — вручную»).
## EXIT 0 = ALL PASS.

var _fails := 0

func _ck(cond: bool, label: String) -> void:
	if cond:
		print("  PASS  %s" % label)
	else:
		_fails += 1
		print("  FAIL  %s" % label)

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	Engine.max_fps = 60
	print("=== PROBE: Steam-транспорт (PRP Шаг 6.2) ===")
	await process_frame

	var steam_running := false
	if Engine.has_singleton("Steam"):
		steam_running = bool(Engine.get_singleton("Steam").isSteamRunning())
	var headless := DisplayServer.get_name() == "headless"
	print("Steam-клиент запущен: %s; headless: %s" % [steam_running, headless])

	var st: NetworkTransport = load("res://Logic/Network/SteamTransport.gd").new()
	_ck(st != null, "SteamTransport создаётся")
	_ck(st.transport_id() == "steam", "transport_id() = steam")
	_ck(not st.is_active(), "до host: is_active() = false")

	if headless:
		# Клиентский GodotSteam в headless зависает в steamInit (init ждёт
		# main loop) — транспорт обязан отказать МЯГКО, не падать.
		var err: int = st.host(7777)
		_ck(err == ERR_UNAVAILABLE, "headless: host() = ERR_UNAVAILABLE (не падаем, не висим)")
		var err2: int = st.join("10977524123456789", 0)
		_ck(err2 == ERR_UNAVAILABLE, "headless: join() = ERR_UNAVAILABLE")
		_ck(not st.is_active(), "headless: is_active() = false")
		st.close()
	elif steam_running:
		var err: int = st.host(7777)
		_ck(err == OK, "Steam запущен: host() = OK (лобби создаётся)")
		if err == OK:
			var lobby: int = await st.wait_lobby(12000)
			_ck(lobby > 0, "лобби создано (id=%d)" % lobby)
			_ck(String(st.get_lobby_id()) != "", "get_lobby_id() отдаёт id")
			_ck(st.is_active(), "после лобби: is_active() = true")
			_ck(st.get_peer() != null, "get_peer() готов для multiplayer")
			st.close()
			await process_frame
			_ck(not st.is_active(), "close(): транспорт не активен")
	else:
		var err: int = st.host(7777)
		_ck(err == ERR_UNAVAILABLE, "без Steam: host() = ERR_UNAVAILABLE (не падаем)")
		var err2: int = st.join("10977524123456789", 0)
		_ck(err2 == ERR_UNAVAILABLE, "без Steam: join() = ERR_UNAVAILABLE")
		_ck(not st.is_active(), "без Steam: is_active() = false")
		st.close()

	# Мусорный lobby_id: при запущенном Steam _ensure_steam пройдёт,
	# но некорректный id — ERR_INVALID_PARAMETER без краша.
	if steam_running and not headless:
		var st2: NetworkTransport = load("res://Logic/Network/SteamTransport.gd").new()
		_ck(int(st2.join("мусор", 0)) == ERR_INVALID_PARAMETER,
				"join(«мусор») → ERR_INVALID_PARAMETER")

	# ENet через тот же интерфейс + NetworkManager (поведение не изменилось).
	var et: NetworkTransport = load("res://Logic/Network/ENetTransport.gd").new()
	_ck(et.transport_id() == "enet", "ENetTransport.transport_id() = enet")
	_ck(int(et.host(17851)) == OK, "ENetTransport.host() = OK")
	_ck(et.is_active(), "ENetTransport.is_active()")
	et.close()
	_ck(not et.is_active(), "ENetTransport.close() → не активен")
	var ej: NetworkTransport = load("res://Logic/Network/ENetTransport.gd").new()
	_ck(int(ej.join("127.0.0.1", 17851)) == OK, "ENetTransport.join() = OK")
	ej.close()

	var nm = root.get_node_or_null("NetworkManager")
	_ck(nm != null, "автолоад NetworkManager поднят")
	if nm != null:
		var e3: int = nm.host_game(17851, MatchTypes.GameMode.COOP_PVE)
		_ck(e3 == OK, "host_game() через интерфейс = OK")
		_ck(nm.transport_id() == "enet", "транспорт enet активен")
		_ck(String(nm.get_lobby_id()) == "", "lobby_id в ENet пуст")
		nm.leave()
		_ck(nm.transport_id() == "", "после leave транспорт сброшен")
		_ck(NetRole.is_offline(), "после leave: оффлайн")

	print("STEAM TRANSPORT GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)
