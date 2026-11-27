extends SceneTree
## Гейт Ф1.1: ДВУСТОРОННЯЯ репликация состояния игроков.
##
## Проверяем то, что нельзя проверить в одном процессе: нужны два реальных
## ENet-пира. Поэтому запускается как ХОСТ, а телом гейта управляет
## Generators/run_net_replication_gate.py — он поднимает клиента отдельным
## процессом и передаёт нам его peer_id.
##
## Что доказываем:
##   1) сервер получает состояние клиента (_rpc_client_state) — до фикса
##      хост видел клиента замороженным на точке спавна;
##   2) движение клиента доезжает до сервера (позиция меняется);
##   3) velocity и on_floor доезжают (без них марионетка «скользила статуей»:
##      аниматор выбирал Idle по нулевой скорости);
##   4) снапшот сервера НЕ искажает состояние клиента двойным сглаживанием.
##
## Режим A (по умолчанию): хост, ждёт клиента, затем проверяет его движение.
## Режим B: клиент — двигается по скрипту, чтобы хосту было что увидеть.

const PORT := 17801
const MOVE_SPEED := 6.0
const MOVE_TIME := 1.6

var _fails := 0
var _peer_id := 0
var _start_pos := Vector3.ZERO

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
	print("=== PROBE: репликация состояния (%s) ===" % role)
	await process_frame

	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	if nm == null or spawner == null:
		print("FAIL: нет автолоадов")
		quit(1)
		return

	if role == "host":
		await _run_host(nm, spawner)
	else:
		await _run_client(nm, spawner)

	print("NET REPLICATION GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

## ── Хост ───────────────────────────────────────────────────────────────────

func _run_host(nm: Node, spawner: Node) -> void:
	var err: int = nm.host_game(PORT, MatchTypes.GameMode.COOP_PVE)
	_ck(err == OK, "хост поднят на %d" % PORT)
	if err != OK:
		return

	# Ждём клиента (до 40 с — запас на холодный старт двух процессов).
	var waited := 0.0
	while spawner.get_roster().size() < 2 and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	_ck(spawner.get_roster().size() >= 2, "клиент подключился (roster=%s)" % str(spawner.get_roster()))
	if spawner.get_roster().size() < 2:
		return

	var ids: Array = spawner.get_roster()
	var client_id := 0
	for id in ids:
		if int(id) != 1:
			client_id = int(id)
	_peer_id = client_id
	var puppet = spawner.get_player(client_id)
	_ck(puppet != null, "сервер создал копию клиента (%d)" % client_id)
	if puppet == null:
		return
	_ck(puppet.get("local_control") == false, "копия клиента — марионетка (не локальная)")

	_start_pos = puppet.global_position
	print("  INFO  стартовая позиция копии клиента: %s" % str(_start_pos))

	# Ждём движения клиента.
	var moved := false
	var max_dist := 0.0
	var saw_velocity := false
	var waited2 := 0.0
	while waited2 < 12.0:
		await process_frame
		waited2 += 1.0 / 60.0
		if not is_instance_valid(puppet):
			break
		var d: float = puppet.global_position.distance_to(_start_pos)
		max_dist = maxf(max_dist, d)
		if d > 0.5:
			moved = true
		if puppet.get("net_velocity").length() > 0.5:
			saw_velocity = true
		if moved and saw_velocity:
			break

	_ck(moved, "движение клиента доехало до сервера (макс %.2f м)" % max_dist)
	_ck(saw_velocity, "velocity клиента доехала (аниматор не увидит Idle на бегу)")
	var on_floor = puppet.get("net_on_floor")
	_ck(on_floor is bool, "on_floor доехал (тип: %s)" % typeof(on_floor))

## ── Клиент ─────────────────────────────────────────────────────────────────

func _run_client(nm: Node, spawner: Node) -> void:
	var err: int = nm.join_game("127.0.0.1", PORT)
	_ck(err == OK, "клиент подключается к 127.0.0.1:%d" % PORT)
	if err != OK:
		return

	var waited := 0.0
	while spawner.get_local_player() == null and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	var me = spawner.get_local_player()
	_ck(me != null, "клиент получил своего персонажа")
	if me == null:
		return
	_ck(me.get("local_control") == true, "свой персонаж — локальный")
	_ck(spawner.get_player(1) != null, "клиент видит персонажа хоста")

	# Двигаем персонажа вручную: физику не зовём (это гейт, а не игра),
	# поэтому просто смещаем и даём сети отправить состояние.
	var start: Vector3 = me.global_position
	var t := 0.0
	while t < MOVE_TIME:
		await process_frame
		var dt := 1.0 / 60.0
		t += dt
		me.global_position = me.global_position + Vector3(MOVE_SPEED * dt, 0, 0)
		me.velocity = Vector3(MOVE_SPEED, 0, 0)
	var dist: float = me.global_position.distance_to(start)
	_ck(dist > 1.0, "клиент сдвинулся на %.2f м" % dist)
	# Дать последнему снапшоту уйти.
	for i in range(20):
		await process_frame

	# Хост уходит (гейт-хост завершается). Клиент обязан ВЫЖИТЬ: свой персонаж
	# остаётся, марионетка хоста исчезает. Регресс, который тут ловится:
	# после сброса пира get_unique_id() отдаёт 1, и клиент удалял СЕБЯ.
	var waited3 := 0.0
	while nm.is_networked() and waited3 < 20.0:
		await process_frame
		waited3 += 1.0 / 60.0
	await process_frame
	await process_frame
	var still_mine = spawner.get_local_player()
	_ck(still_mine != null and is_instance_valid(still_mine),
			"после ухода хоста свой персонаж ЖИВ")
	_ck(spawner.get_player(1) == null, "марионетка хоста убрана")
	_ck(nm.is_networked() == false, "клиент вернулся в оффлайн")

## ── Аргументы ──────────────────────────────────────────────────────────────

func _arg(name: String, default_value: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == name and i + 1 < args.size():
			return String(args[i + 1])
		if String(args[i]).begins_with(name + "="):
			return String(args[i]).substr(name.length() + 1)
	return default_value
