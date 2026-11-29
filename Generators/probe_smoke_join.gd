extends SceneTree
## Smoke-клиент для ЭКСПОРТИРОВАННОго сервера (гейт Фазы 5: <150 МБ дедик
## режет текстуры — проверяем, что сервер с обрезанным pck жив):
##   godot --headless -s res://Generators/probe_smoke_join.gd -- --port=17851
## Сервер (экспорт «Windows Server Smoke»):
##   build/smoke/ArenaSmoke.exe --headless -- --server --port=17851
## Проверки: коннект → свой персонаж → fireball подтверждён сервером →
## leave чист. EXIT 0 = PASS.

const JOIN_TIMEOUT := 15.0
const CAST_TIMEOUT := 8.0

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
	var port := int(_arg("--port", "17851"))
	print("=== SMOKE: клиент против экспортированного сервера :%d ===" % port)
	await process_frame

	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	var nc = root.get_node_or_null("NetCombat")
	if nm == null or spawner == null or nc == null:
		print("FAIL: нет автолоадов")
		quit(1)
		return

	var err: int = nm.join_game("127.0.0.1", port)
	_ck(err == OK, "join_game err=%d" % err)

	var w := 0.0
	while spawner.get_local_player() == null and w < JOIN_TIMEOUT:
		await process_frame
		w += 1.0 / 60.0
	_ck(spawner.get_local_player() != null, "свой персонаж заспавнен (стрип текстур не сломал player.tscn)")
	if spawner.get_local_player() == null:
		quit(1)
		return

	# Стартовый каст: fireball (STARTER_SKILLS) — сервер валидирует лоадаут.
	var confirmed := [false]
	nc.cast_confirmed.connect(func(_peer: int, _skill: String) -> void: confirmed[0] = true)
	nc.request_cast("fireball", Vector3.ZERO, Vector3.FORWARD)
	w = 0.0
	while not confirmed[0] and w < CAST_TIMEOUT:
		await process_frame
		w += 1.0 / 60.0
	_ck(confirmed[0], "fireball подтверждён сервером (боевка на стрип-сборке)")

	# Пинг одним срезом ловит окно таймаут-цикла (потеря unreliable-понга
	# пишет -1) — опрашиваем, как в probe_net_duel_lag (N1).
	var ping := -1
	w = 0.0
	while ping < 0 and w < 5.0:
		await process_frame
		w += 1.0 / 60.0
		ping = int(nm.get_peer_ping(1))
	_ck(ping >= 0 and ping < 200, "пинг до сервера %d мс (<200, локально)" % ping)

	nm.leave()
	await process_frame
	await process_frame
	_ck(not nm.is_networked(), "leave() чист")

	print("SMOKE GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

func _arg(name: String, default_value: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == name and i + 1 < args.size():
			return String(args[i + 1])
		if String(args[i]).begins_with(name + "="):
			return String(args[i]).substr(name.length() + 1)
	return default_value
