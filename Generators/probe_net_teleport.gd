extends SceneTree
## Гейт 29.11.26: телепорт v1 ("teleport") в СЕТИ — хост и клиент.
## Два процесса: --role host / --role client, порт 17860.
## Каст инициируется сетевым путём с ФИКСИРОВАННОЙ точкой (в -s-пробе нет
## камеры/арены): host → NetCombat.server_cast, client → request_cast.
## Метрика ГОРИЗОНТАЛЬНАЯ (x/z): пола в -s-пробе нет, после свипа тело падает.
## Клиент дополнительно сверяет СЕРВЕРНУЮ копию своего тела (файл-фаза от
## хоста): различаем «сервер не сдвинул» и «сдвиг не доехал до клиента».
## EXIT 0 = PASS обе стороны.

const PORT := 17861
const MOVE := 12.0
const PHASE_FILE := "user://tel_gate_phase.txt"

var _fails := 0
var _checks := 0
var _min_checks := 0
var _confirmed := 0
var _rejected: Array[String] = []

func _ck(cond: bool, label: String) -> void:
	_checks += 1
	if cond:
		print("  PASS  %s" % label)
	else:
		_fails += 1
		print("  FAIL  %s" % label)

func _init() -> void:
	call_deferred("_run")

func _wait_ms(ms: int) -> void:
	var deadline := Time.get_ticks_msec() + ms
	while Time.get_ticks_msec() < deadline:
		await process_frame

func _hz(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()

func _run() -> void:
	var role := _arg("--role", "host")
	print("=== PROBE: сетевой телепорт v1 (%s) ===" % role)
	await process_frame
	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	var nc = root.get_node_or_null("NetCombat")
	if nm == null or spawner == null or nc == null:
		print("FAIL: нет автолоадов")
		quit(1)
		return
	if role == "host":
		await _run_host(nm, spawner, nc)
	else:
		await _run_client(nm, spawner, nc)
	# Защита от тихого false-pass: ошибка внутри корутины обрывает её, но
	# вызывающий продолжает — без этого счётчика гейт печатал ALL PASS
	# после SCRIPT ERROR (поймано 29.11.26).
	_ck(_checks >= _min_checks,
			"проба дошла до конца (%d/%d чеков)" % [_checks, _min_checks])
	print("NET TELEPORT GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

var _poll_done := false
var _poll_locks := 0
var _poll_warps := 0
var _poll_max_delta := 0.0
var _poll_exec := 0
var _poll_frames := 0

## Фоновый поллер серверной копии клиента: снимает input_locked/warp/дельту
## КАЖДЫЙ кадр с момента спавна — иначе свип (0.6 с) проскакивает между
## проверками и «эффект не стартовал» неотличим от «уже закончился».
func _poll_puppet(puppet: Node, from: Vector3, seconds: float) -> void:
	var deadline := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < deadline:
		await process_frame
		if not is_instance_valid(puppet):
			break
		_poll_frames += 1
		if bool(puppet.get("input_locked")):
			_poll_locks += 1
		var wp = puppet.get("_warp_pending")
		if wp != null and wp is Vector3 and wp != Vector3.INF:
			_poll_warps += 1
		_poll_max_delta = maxf(_poll_max_delta, _hz(puppet.global_position, from))
	_poll_done = true

func _run_host(nm: Node, spawner: Node, nc: Node) -> void:
	_min_checks = 8
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PHASE_FILE))
	var err: int = nm.host_game(PORT, MatchTypes.GameMode.COOP_PVE)
	_ck(err == OK, "хост поднят на %d" % PORT)
	if err != OK:
		return
	var w_deadline := Time.get_ticks_msec() + 40000
	while spawner.get_roster().size() < 2 and Time.get_ticks_msec() < w_deadline:
		await process_frame
	_ck(spawner.get_roster().size() >= 2, "клиент подключился (roster=%s)" % str(spawner.get_roster()))
	if spawner.get_roster().size() < 2:
		return
	var client_id := 0
	for id in spawner.get_roster():
		if int(id) != 1:
			client_id = int(id)
	var me = spawner.get_player(1)
	var puppet = spawner.get_player(client_id)
	_ck(me != null, "хост-игрок есть")
	_ck(puppet != null, "копия клиента на сервере")
	if me == null or puppet == null:
		return
	nc.cast_confirmed.connect(func(_peer: int, sid: String):
		if String(sid) == "teleport":
			_confirmed += 1)
	nc.cast_executed.connect(func(_peer: int, sid: String):
		if String(sid) == "teleport":
			_poll_exec += 1)
	var sc = me.get_node_or_null("SpellCasterComponent")
	if sc != null:
		sc.cast_rejected.connect(func(text: String): _rejected.append(String(text)))
	me.unlocked_skills["teleport"] = true
	var puppet_from: Vector3 = puppet.global_position
	# Поллер стартует СРАЗУ (без await — корутина идёт фоном): окно каста
	# клиента (~0.6 с после его спавна) попадает в выборку целиком.
	_poll_puppet(puppet, puppet_from, 18.0)
	var from: Vector3 = me.global_position
	var target: Vector3 = from + Vector3(MOVE, 0, 0)
	print("  DIAG host from=%s target=%s puppet_from=%s" % [from, target, puppet_from])
	var ok: bool = nc.server_cast(me, "teleport", target, Vector3.UP)
	_ck(ok, "хост: server_cast(teleport) принят")
	await _wait_ms(2200)
	var after: Vector3 = me.global_position
	_ck(_hz(after, target) < 3.0,
			"хост: СВОЁ тело доехало (Δxz=%.2f м, pos=%s)" % [_hz(after, target), after])
	_ck(_confirmed > 0, "хост: cast_confirmed(teleport) получен")
	_ck(_rejected.is_empty(), "хост: каст не отклонён (%s)" % str(_rejected))
	# Дожидаемся поллера: он покрывает и каст клиента.
	var d_deadline := Time.get_ticks_msec() + 25000
	while not _poll_done and Time.get_ticks_msec() < d_deadline:
		await process_frame
	print("  DIAG poller: кадров=%d input_locked=%d warp!=INF=%d max_Δxz=%.2f exec_teleport=%d"
			% [_poll_frames, _poll_locks, _poll_warps, _poll_max_delta, _poll_exec])
	_ck(_poll_locks > 0, "копия: свип стартовал (input_locked в кадрах)")
	_ck(_poll_max_delta > 5.0,
			"копия: тело реально сдвинулось (max Δxz=%.2f м)" % _poll_max_delta)
	var ppos: Vector3 = puppet.global_position if is_instance_valid(puppet) else Vector3.INF
	var f := FileAccess.open(PHASE_FILE, FileAccess.WRITE)
	if f != null:
		f.store_line("%f,%f,%f" % [ppos.x, ppos.y, ppos.z])
		f.close()
	print("  DIAG host puppet final=%s" % ppos)

func _run_client(nm: Node, spawner: Node, nc: Node) -> void:
	_min_checks = 7
	# Изоляция от реального профиля юзера (грабля probe_net_loadout_resync):
	# PlayerSession грузит user://profiles даже в -s-пробе. Чистый «новый
	# игрок» с открытым teleport — restore применит его в _ready, а
	# _ensure_local_loadout ранний return по has_state.
	var ps = root.get_node_or_null("PlayerSession")
	if ps != null:
		var clean := PlayerRecord.new()
		clean.unlocked_skills = {"fireball": true, "teleport": true}
		clean.skill_points = 50
		clean.equipped_bar = ["teleport", "fireball"]
		ps.record = clean
		ps.has_state = true
		ps.unlocked_skills = clean.unlocked_skills.duplicate()
		ps.skill_points = clean.skill_points
		ps.bar = clean.equipped_bar.duplicate()
	var err: int = nm.join_game("127.0.0.1", PORT)
	_ck(err == OK, "клиент подключается к :%d" % PORT)
	if err != OK:
		return
	var w_deadline := Time.get_ticks_msec() + 40000
	while spawner.get_local_player() == null and Time.get_ticks_msec() < w_deadline:
		await process_frame
	var me = spawner.get_local_player()
	_ck(me != null, "клиент получил своего персонажа")
	if me == null:
		return
	nc.cast_confirmed.connect(func(peer: int, sid: String):
		if String(sid) == "teleport" and int(peer) == root.get_multiplayer().get_unique_id():
			_confirmed += 1)
	var sc = me.get_node_or_null("SpellCasterComponent")
	if sc != null:
		sc.cast_rejected.connect(func(text: String): _rejected.append(String(text)))
	# Прогрев: deferred send_loadout (teleport открыт) доезжает до сервера.
	await _wait_ms(600)
	var from: Vector3 = me.global_position
	var target: Vector3 = from + Vector3(MOVE, 0, 0)
	print("  DIAG client from=%s target=%s authority=%s local=%s"
			% [from, target, me.is_multiplayer_authority(), me.get("local_control")])
	nc.request_cast("teleport", target, Vector3.UP)
	await _wait_ms(2600)
	var after: Vector3 = me.global_position
	print("  DIAG client after=%s" % after)
	_ck(_hz(after, target) < 3.0,
			"клиент: СВОЁ тело доехало (Δxz=%.2f м)" % _hz(after, target))
	_ck(_confirmed > 0, "клиент: cast_confirmed(teleport) получен")
	_ck(_rejected.is_empty(), "клиент: каст не отклонён (%s)" % str(_rejected))
	# Серверная копия: фаза пишется хостом после его каста и нашего.
	var srv := Vector3.INF
	var s_deadline := Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < s_deadline:
		if FileAccess.file_exists(PHASE_FILE):
			var f := FileAccess.open(PHASE_FILE, FileAccess.READ)
			if f != null:
				var line := f.get_line()
				f.close()
				var parts := line.split(",")
				if parts.size() == 3:
					srv = Vector3(float(parts[0]), float(parts[1]), float(parts[2]))
					break
		await process_frame
	_ck(srv != Vector3.INF, "сервер прислал позицию копии")
	if srv != Vector3.INF:
		print("  DIAG server sees client at %s" % srv)
		_ck(_hz(srv, target) < 3.0,
				"сервер: копия клиента доехала (Δxz=%.2f м)" % _hz(srv, target))

func _arg(name: String, default_value: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == name and i + 1 < args.size():
			return String(args[i + 1])
		if String(args[i]).begins_with(name + "="):
			return String(args[i]).substr(name.length() + 1)
	return default_value
