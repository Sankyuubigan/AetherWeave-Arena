extends SceneTree
## Гейт C-блока: СЕРВЕРНО-АВТОРИТЕТНОЕ движение на netfox-rollback.
## (Заменяет probe_net_replication — 20 Гц снапшоты _rpc_client_state удалены.)
##
## Нужны два реальных ENet-пира: запуск ДВУМЯ процессами
##   godot --headless -s res://Generators/probe_net_rollback.gd -- --role host   (фон)
##   godot --headless -s res://Generators/probe_net_rollback.gd -- --role client
## (одиночный запуск = FAIL «клиент подключился (roster=[1])» — это НЕ регресс).
##
## Что доказываем:
##   1) обвязка на месте у обеих копий: RollbackSynchronizer (state=position/
##      rotation/velocity/net_on_floor, ввод ТОЛЬКО серверу), NetInputProxy с
##      authority владельца; у корня authority = сервер;
##   2) клиент предсказывает своего: ввод через NetInputProxy двигает локального
##      игрока (синтетический W — _capture_input пишет прокси честно);
##   3) сервер симулирует марионетку из сетевого ввода клиента: копия клиента
##      на хосте движется (сервер-авторитет);
##   4) у марионетки на клиенте TickInterpolator, у локального — нет;
##   5) уход хоста клиент переживает (перенесено из probe_net_replication).
##
## EXIT 0 = PASS (обе стороны).

const PORT := 17803
const MOVE_TIME := 1.6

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
	var role := _arg("--role", "host")
	print("=== PROBE: netfox-rollback движение (%s) ===" % role)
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

	print("NET ROLLBACK GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

## ── Общая проверка обвязки одной копии игрока ──────────────────────────────

func _check_rig(p: Node, owner_id: int, is_local: bool) -> void:
	var rs = p.get_node_or_null("RollbackSynchronizer")
	_ck(rs != null, "RollbackSynchronizer есть")
	if rs == null:
		return
	var states: Array = rs.get("state_properties")
	var inputs: Array = rs.get("input_properties")
	_ck(states.has(".:position") and states.has(".:net_on_floor"),
			"state_properties: position+net_on_floor (%s)" % str(states))
	_ck(inputs.has("NetInputProxy:move_dir"), "input_properties: move_dir")
	_ck(rs.get("enable_input_broadcast") == false, "ввод идёт ТОЛЬКО серверу")
	_ck(rs.get("enable_prediction") == true, "предсказание включено")
	var proxy = p.get_node_or_null("NetInputProxy")
	_ck(proxy != null, "NetInputProxy есть")
	if proxy != null:
		_ck(proxy.get_multiplayer_authority() == owner_id,
				"authority прокси = владелец (%d)" % owner_id)
	# У корня authority = 1 (сервер) — state-owned сервером на всех машинах.
	_ck(p.get_multiplayer_authority() == 1, "authority корня = сервер")
	# TickInterpolator: марионетка на клиенте — ДА, остальным — НЕТ.
	var ti = p.get_node_or_null("TickInterpolator")
	if not is_local and not NetRole.is_server():
		_ck(ti != null, "марионетка на клиенте: TickInterpolator есть")
	else:
		_ck(ti == null, "TickInterpolator не нужен (%s)" % ("локальный" if is_local else "сервер"))

## ── Хост ───────────────────────────────────────────────────────────────────

func _run_host(nm: Node, spawner: Node) -> void:
	var err: int = nm.host_game(PORT, MatchTypes.GameMode.COOP_PVE)
	_ck(err == OK, "хост поднят на %d" % PORT)
	if err != OK:
		return
	var waited := 0.0
	while spawner.get_roster().size() < 2 and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	_ck(spawner.get_roster().size() >= 2, "клиент подключился (roster=%s)" % str(spawner.get_roster()))
	if spawner.get_roster().size() < 2:
		return

	var client_id := 0
	for id in spawner.get_roster():
		if int(id) != 1:
			client_id = int(id)
	var puppet = spawner.get_player(client_id)
	_ck(puppet != null, "сервер создал копию клиента (%d)" % client_id)
	if puppet == null:
		return
	_check_rig(puppet, client_id, false)
	var ntime = root.get_node_or_null("NetworkTime")
	_ck(ntime != null and int(ntime.get("tick")) > 0, "NetworkTime тикает после старта сети")

	# Ждём движения марионетки: клиент жмёт W, сервер симулирует её из ввода.
	var start: Vector3 = puppet.global_position
	var moved := false
	var saw_velocity := false
	var max_dist := 0.0
	var waited2 := 0.0
	while waited2 < 15.0:
		await process_frame
		waited2 += 1.0 / 60.0
		if not is_instance_valid(puppet):
			break
		# Метрика ГОРИЗОНТАЛЬНАЯ (x/z): падение со спавна y=1 давало 3D-дистанции
		# ~0.5-1 м и ложный PASS «сервер двигает».
		var d: float = Vector2(puppet.global_position.x - start.x,
				puppet.global_position.z - start.z).length()
		max_dist = maxf(max_dist, d)
		if d > 0.5:
			moved = true
		if puppet.velocity.length() > 0.5:
			saw_velocity = true
		if moved and saw_velocity:
			break
	_ck(moved, "сервер двигает марионетку из ввода клиента (макс %.2f м)" % max_dist)
	_ck(saw_velocity, "velocity марионки реплицируется (анимация не Idle-статуя)")
	var on_floor = puppet.get("net_on_floor")
	_ck(on_floor is bool, "net_on_floor — state-свойство (тип: %s)" % typeof(on_floor))
	# Хост остаётся жив, пока клиент не пройдёт свои проверки и не дождётся
	# разрыва (клиентская часть сама увидит уход).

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
	_check_rig(me, root.get_multiplayer().get_unique_id(), true)
	var host_copy = spawner.get_player(1)
	_ck(host_copy != null, "клиент видит персонажа хоста")
	if host_copy != null:
		_check_rig(host_copy, 1, false)

	# Синтетический W: _capture_input читает Input.is_key_pressed и пишет
	# прокси — предсказание двигает локального игрока по штатному коду.
	_press(KEY_W, true)
	var start: Vector3 = me.global_position
	var t := 0.0
	var moved_local := false
	while t < MOVE_TIME and not moved_local:
		await process_frame
		t += 1.0 / 60.0
		if Vector2(me.global_position.x - start.x,
				me.global_position.z - start.z).length() > 0.5:
			moved_local = true
	_press(KEY_W, false)
	_ck(moved_local, "предсказание: ввод через прокси двигает локального")
	for i in range(30):
		await process_frame

	# Хост уходит — клиент обязан ВЫЖИТЬ (регресс «клиент удалял себя»,
	# перенесено из probe_net_replication).
	var waited3 := 0.0
	while nm.is_networked() and waited3 < 25.0:
		await process_frame
		waited3 += 1.0 / 60.0
	await process_frame
	await process_frame
	var still_mine = spawner.get_local_player()
	_ck(still_mine != null and is_instance_valid(still_mine),
			"после ухода хоста свой персонаж ЖИВ")
	_ck(spawner.get_player(1) == null, "марионетка хоста убрана")
	_ck(nm.is_networked() == false, "клиент вернулся в оффлайн")

## ── Синтетические клавиши / аргументы ──────────────────────────────────────

func _press(key: Key, down: bool) -> void:
	var ev := InputEventKey.new()
	ev.keycode = key
	ev.physical_keycode = key
	ev.pressed = down
	Input.parse_input_event(ev)
	Input.flush_buffered_events()

func _arg(name: String, default_value: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == name and i + 1 < args.size():
			return String(args[i + 1])
		if String(args[i]).begins_with(name + "="):
			return String(args[i]).substr(name.length() + 1)
	return default_value
