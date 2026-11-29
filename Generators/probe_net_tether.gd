extends SceneTree
## Гейт 29.11.26: «эфирный захват» (ether_tether) в СЕТИ — хост и клиент.
## Два процесса: --role host / --role client, порт 17862. Тот же каркас, что
## probe_net_teleport, но метрика — АКТИВНОСТЬ ТРОСА (узел TetherSwing у
## Кастера, mode != NONE) и скорость/позиция тела. В -s-пробе нет пола/арены,
## поэтому якорь ВОЗДУШНЫЙ (allow_air_anchor=true), режим SWING.
## Каст инициируется сетевым путём с ФИКСИРОВАННОЙ точкой: host → server_cast,
## client → request_cast. Гейт ловит запуск троса поллером КАЖДЫЙ кадр.
## EXIT 0 = PASS обе стороны.

const PORT := 17862
const PHASE_FILE := "user://tether_gate_phase.txt"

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

func _run() -> void:
	var role := _arg("--role", "host")
	print("=== PROBE: сетевой эфирный захват (%s) ===" % role)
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
	_ck(_checks >= _min_checks,
			"проба дошла до конца (%d/%d чеков)" % [_checks, _min_checks])
	print("NET TETHER GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

## Поллер троса: КАЖДЫЙ кадр снимает mode/якорь/velocity/позицию —
## SWING живёт 2.2 с, между проверками легко проскочить.
var _poll_done := false
var _poll_active := 0
var _poll_max_speed := 0.0
var _poll_max_delta := 0.0
var _poll_frames := 0
var _client_poll_done := false
var _client_poll_active := 0
var _client_poll_max_speed := 0.0
var _client_poll_frames := 0

## Поллер СВОЕГО тела клиента (отдельные счётчики: серверный поллер крутится
## в том же процессе хоста, в клиенте его нет).
func _poll_client_self(body: Node, seconds: float) -> void:
	var deadline := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < deadline:
		await process_frame
		if not is_instance_valid(body):
			break
		_client_poll_frames += 1
		var t = body.get_node_or_null("TetherSwing")
		if t != null and int(t.get("mode")) != 0:
			_client_poll_active += 1
		var v = body.get("velocity")
		if v is Vector3:
			_client_poll_max_speed = maxf(_client_poll_max_speed, Vector2(v.x, v.z).length())
	_client_poll_done = true

func _poll_tether(puppet: Node, from: Vector3, seconds: float) -> void:
	var deadline := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < deadline:
		await process_frame
		if not is_instance_valid(puppet):
			break
		_poll_frames += 1
		var t = puppet.get_node_or_null("TetherSwing")
		if t != null and int(t.get("mode")) != 0:
			_poll_active += 1
		var v = puppet.get("velocity")
		if v is Vector3:
			_poll_max_speed = maxf(_poll_max_speed, Vector2(v.x, v.z).length())
		_poll_max_delta = maxf(_poll_max_delta, _hz(puppet.global_position, from))
	_poll_done = true

func _hz(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()

func _configure(ps: Node) -> void:
	# Изоляция от реального профиля юзера (грабля probe_net_loadout_resync).
	if ps == null:
		return
	var clean := PlayerRecord.new()
	clean.unlocked_skills = {"fireball": true, "ether_tether": true}
	clean.skill_points = 50
	clean.equipped_bar = ["ether_tether", "fireball"]
	ps.record = clean
	ps.has_state = true
	ps.unlocked_skills = clean.unlocked_skills.duplicate()
	ps.skill_points = clean.skill_points
	ps.bar = clean.equipped_bar.duplicate()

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
		if String(sid) == "ether_tether":
			_confirmed += 1)
	var sc = me.get_node_or_null("SpellCasterComponent")
	if sc != null:
		sc.cast_rejected.connect(func(text: String): _rejected.append(String(text)))
	me.unlocked_skills["ether_tether"] = true
	var puppet_from: Vector3 = puppet.global_position
	_poll_tether(puppet, puppet_from, 18.0)
	var aim: Vector3 = me.global_position + Vector3(0, 20, 12)
	print("  DIAG host aim=%s puppet_from=%s" % [aim, puppet_from])
	var ok: bool = nc.server_cast(me, "ether_tether", aim, Vector3.UP)
	_ck(ok, "хост: server_cast(ether_tether) принят")
	await _wait_ms(1800)
	var t = me.get_node_or_null("TetherSwing")
	var active: bool = (t != null and int(t.get("mode")) != 0)
	_ck(active, "хост: трос активен")
	_ck(_confirmed > 0, "хост: cast_confirmed(ether_tether) получен")
	_ck(_rejected.is_empty(), "хост: каст не отклонён (%s)" % str(_rejected))
	var d_deadline := Time.get_ticks_msec() + 25000
	while not _poll_done and Time.get_ticks_msec() < d_deadline:
		await process_frame
	print("  DIAG poller: кадров=%d active=%d max_speed=%.2f max_Δxz=%.2f"
			% [_poll_frames, _poll_active, _poll_max_speed, _poll_max_delta])
	_ck(_poll_active > 0, "копия: трос стартовал (активные кадры)")
	_ck(_poll_max_speed > 5.0,
			"копия: маятник реально разогнал тело (max|v|xz=%.2f м/с)" % _poll_max_speed)
	var phase: String = "1" if _poll_active > 0 else "0"
	var f := FileAccess.open(PHASE_FILE, FileAccess.WRITE)
	if f != null:
		f.store_line(phase)
		f.close()

func _run_client(nm: Node, spawner: Node, nc: Node) -> void:
	_min_checks = 7
	_configure(root.get_node_or_null("PlayerSession"))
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
		if String(sid) == "ether_tether" and int(peer) == root.get_multiplayer().get_unique_id():
			_confirmed += 1)
	var sc = me.get_node_or_null("SpellCasterComponent")
	if sc != null:
		sc.cast_rejected.connect(func(text: String): _rejected.append(String(text)))
	await _wait_ms(600)
	var aim: Vector3 = me.global_position + Vector3(0, 20, 12)
	# Поллер ДО каста: SWING живёт 2.2 с игрового времени, в headless cadre
	# он проскакивает между редкими проверками.
	_poll_client_self(me, 12.0)
	print("  DIAG client aim=%s" % aim)
	nc.request_cast("ether_tether", aim, Vector3.UP)
	await _wait_ms(3200)
	var d_deadline := Time.get_ticks_msec() + 15000
	while not _client_poll_done and Time.get_ticks_msec() < d_deadline:
		await process_frame
	print("  DIAG client poll: кадров=%d active=%d max_speed=%.2f"
			% [_client_poll_frames, _client_poll_active, _client_poll_max_speed])
	_ck(_client_poll_active > 0, "клиент: трос активен (кадры поллера)")
	_ck(_client_poll_max_speed > 5.0,
			"клиент: маятник разогнал тело (max|v|xz=%.2f м/с)" % _client_poll_max_speed)
	_ck(_confirmed > 0, "клиент: cast_confirmed(ether_tether) получен")
	_ck(_rejected.is_empty(), "клиент: каст не отклонён (%s)" % str(_rejected))
	var phase := ""
	var s_deadline := Time.get_ticks_msec() + 20000
	while Time.get_ticks_msec() < s_deadline:
		if FileAccess.file_exists(PHASE_FILE):
			var f := FileAccess.open(PHASE_FILE, FileAccess.READ)
			if f != null:
				phase = f.get_line()
				f.close()
				break
		await process_frame
	_ck(phase == "1", "сервер: трос копии клиента стартовал (phase=%s)" % phase)

func _arg(name: String, default_value: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == name and i + 1 < args.size():
			return String(args[i + 1])
		if String(args[i]).begins_with(name + "="):
			return String(args[i]).substr(name.length() + 1)
	return default_value
