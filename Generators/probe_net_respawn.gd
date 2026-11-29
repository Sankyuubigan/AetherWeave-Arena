extends SceneTree
## Гейт 29.11.26: серверный респавн после смерти в сети.
## Два процесса: --role host / --role client. Убиваем игрока через
## NetCombat.apply_damage → ждём RESPAWN_DELAY_S → проверяем HP/флаг/позицию
## на обеих сторонах. EXIT 0 = PASS.
const PORT := 17814

var _fails := 0
var _target: int = 0
## Хост: позиция в момент события player_respawned (до падения без пола в -s).
var _respawn_event_pos := Vector3.INF
var _respawn_event_hp := -1

func _ck(cond: bool, label: String) -> void:
	if cond:
		print("  PASS  %s" % label)
	else:
		_fails += 1
		print("  FAIL  %s" % label)

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	var role := _arg("--role", "host")
	print("=== PROBE: сетевой респавн (%s) ===" % role)
	await process_frame
	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	var nc = root.get_node_or_null("NetCombat")
	if nm == null or spawner == null or nc == null:
		print("FAIL: нет автолоадов")
		quit(1)
		return
	if role == "host":
		var err: int = nm.host_game(PORT, MatchTypes.GameMode.COOP_PVE)
		_ck(err == OK, "хост поднят")
		if err != OK:
			quit(1); return
		var waited := 0.0
		while spawner.get_roster().size() < 2 and waited < 40.0:
			await process_frame
			waited += 1.0 / 60.0
		_ck(spawner.get_roster().size() >= 2, "клиент подключился")
		_target = 0
		var me = spawner.get_player(1)
		_ck(me != null, "хост-игрок есть")
		if me == null:
			quit(1); return
		nc.player_respawned.connect(func(pid: int, p: Vector3):
			if int(pid) == 1:
				_respawn_event_pos = p
				_respawn_event_hp = int(me.get("player_hp")))
		nc.apply_damage(me, 999)
		_ck(bool(me.get("is_dying")), "сервер: is_dying после фатального урона")
		await _wait(3.5)
		_ck(not bool(me.get("is_dying")), "сервер: респавн снял is_dying")
		_ck(int(me.get("player_hp")) == 100, "сервер: HP восстановлено (100)")
		# В -s-пробе НЕТ арены/пола — после респавна персонаж продолжает
		# свободно падать, поэтому проверяем событие респавна (момент), а не
		# позицию «через 3.5 с» (там уже -54 м по Y — это не баг респавна).
		_ck(_respawn_event_pos != Vector3.INF, "сервер: событие player_respawned пришло")
		_ck(_respawn_event_hp == 100, "сервер: HP=100 в момент респавна")
		_ck(nc.get_hp(1) == 100, "сервер: NetCombat HP=100 после респавна")
		await _wait(0.5)
	else:
		var err: int = nm.join_game("127.0.0.1", PORT)
		_ck(err == OK, "клиент подключился")
		if err != OK:
			quit(1); return
		var waited := 0.0
		while spawner.get_local_player() == null and waited < 40.0:
			await process_frame
			waited += 1.0 / 60.0
		var me = spawner.get_local_player()
		_ck(me != null, "клиент получил игрока")
		if me == null:
			quit(1); return
		await _wait(1.0)
		# HP=0 сервером: клиент играет смерть локально (apply_net_hp — метод игрока).
		me.apply_net_hp(0, 100)
		_ck(bool(me.get("is_dying")), "клиент: is_dying по серверному HP=0")
		await _wait(4.5)
		_ck(not bool(me.get("is_dying")), "клиент: респавн снял is_dying")
		_ck(int(me.get("player_hp")) == 100, "клиент: HP=100 после респавна")
	print("NET RESPAWN GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

func _wait(sec: float) -> void:
	# headless process_frame крутится быстрее реального времени — серверный
	# create_timer(2.5) НЕ успевал истечь за «3.5 кадровых секунд» пробника.
	await create_timer(sec).timeout

func _arg(name: String, default_value: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == name and i + 1 < args.size():
			return String(args[i + 1])
		if String(args[i]).begins_with(name + "="):
			return String(args[i]).substr(name.length() + 1)
	return default_value
