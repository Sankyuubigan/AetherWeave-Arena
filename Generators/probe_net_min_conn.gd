extends SceneTree
## Диагностическая проба-минимум: host_game/join_game на 17813 БЕЗ фазы A
## (без оффлайн-эталона). Отделяет «порт не работает» от «фаза A ломает сеть».
## Хост ждёт входящий пир 25 с, клиент ждёт спавна 25 с. EXIT 0 = подключение.

const PORT := 17812
var _port := PORT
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
	var role := "host"
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == "--role" and i + 1 < args.size():
			role = String(args[i + 1])
	print("=== MIN CONN PROBE (%s) t=%.2f ===" % [role, Time.get_ticks_msec() / 1000.0])
	await process_frame
	# Опциональная фаза A (как в probe_net_no_double_sim): оффлайн-эталон —
	# заспавнить player.tscn, подержать W 2 с, отпустить, освободить.
	# Нужна, чтобы понять, какая СТОРОНА своей фазой A ломает подключение.
	var phase_a := false
	for i in range(args.size()):
		if String(args[i]) == "--phase-a":
			phase_a = true
	if phase_a:
		var rp := (load("res://Scenes/player.tscn") as PackedScene).instantiate()
		rp.name = "RefPlayer"
		root.add_child(rp)
		await process_frame
		var ev := InputEventKey.new()
		ev.keycode = KEY_W
		ev.physical_keycode = KEY_W
		ev.pressed = true
		Input.parse_input_event(ev)
		Input.flush_buffered_events()
		var wa := 0.0
		while wa < 2.0:
			await process_frame
			wa += 1.0 / 60.0
		var ev2 := InputEventKey.new()
		ev2.keycode = KEY_W
		ev2.physical_keycode = KEY_W
		ev2.pressed = false
		Input.parse_input_event(ev2)
		Input.flush_buffered_events()
		rp.queue_free()
		await process_frame
		print("  [phase A done t=%.2f]" % (Time.get_ticks_msec() / 1000.0))
	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	if nm == null or spawner == null:
		print("FAIL: нет автолоадов")
		quit(1)
		return
	var t0 := Time.get_ticks_msec() / 1000.0
	for i in range(args.size()):
		if String(args[i]) == "--port" and i + 1 < args.size():
			_port = int(String(args[i + 1]))
	if role == "host":
		var err: int = nm.host_game(_port, MatchTypes.GameMode.COOP_PVE)
		_ck(err == OK, "хост поднят на %d (t=%.2f)" % [_port, t0])
		var w := 0.0
		while spawner.get_roster().size() < 2 and w < 25.0:
			await process_frame
			w += 1.0 / 60.0
		_ck(spawner.get_roster().size() >= 2, "входящий пир есть (t=%.2f, roster=%s)"
				% [t0 + w, str(spawner.get_roster())])
	else:
		var err: int = nm.join_game("127.0.0.1", _port)
		_ck(err == OK, "join отправлен (t=%.2f)" % t0)
		var w := 0.0
		while spawner.get_local_player() == null and w < 25.0:
			await process_frame
			w += 1.0 / 60.0
		var peer = root.get_multiplayer().multiplayer_peer
		var status := "нет" if peer == null else str(peer.get_connection_status())
		_ck(spawner.get_local_player() != null,
				"свой персонаж есть (t=%.2f, peer_status=%s)" % [t0 + w, status])
	print("MIN CONN GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)
