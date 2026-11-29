extends SceneTree
## Оконный Steam-тест (не headless): реальный steamInit + createLobby.
## В headless клиентский GodotSteam висит — проверяем ТОЛЬКО окном.
## Запуск: _tmp_probe/steam_window_test.ps1 (скрытое окно, как render_skin_check).
## Печатает STEAM_WINDOW: ... в stdout; EXIT 0 = лобби создано.

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	await process_frame
	print("STEAM_WINDOW: display=", DisplayServer.get_name())
	if not Engine.has_singleton("Steam"):
		print("STEAM_WINDOW: NO_SINGLETON")
		quit(2)
		return
	var st: NetworkTransport = load("res://Logic/Network/SteamTransport.gd").new()
	var err: int = st.host(7777)
	print("STEAM_WINDOW: host err=", err, " (", error_string(err), ")")
	if err != OK:
		quit(2)
		return
	var lobby: int = await st.wait_lobby(15000)
	print("STEAM_WINDOW: lobby_id=", lobby, " str=", st.get_lobby_id())
	print("STEAM_WINDOW: active=", st.is_active(), " peer=", st.get_peer() != null)
	var ok := lobby > 0 and st.is_active()
	st.close()
	print("STEAM_WINDOW: ", "LOBBY_OK" if ok else "LOBBY_FAIL")
	quit(0 if ok else 3)
