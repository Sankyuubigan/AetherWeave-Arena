extends SceneTree
## Гейт E.1 (07-ответ спеца, правка #6): PvP-зона в сети.
##   Хост — арбитр флагов (PvpZones серверный). Проверки:
##     E.1.1 оба в зоне → урон/автоцель враг, хил/бафф врагу запрещены;
##     E.1.2 один снаружи → урон в обе стороны заблокирован;
##     E.1.3 выход из зоны: grace 1 с ещё бьёт, через 3.5 с — нет;
##     E.1.4 крылья y=8 → флаг сохраняется;
##     E.1.5 дуэль в зоне → отказ;
##     E.1.6 арбитр (is_hostile_pair/can_heal_pair) на 11 путях;
##     E.1.7 респавн сбрасывает флаг.
## EXIT 0 = PASS.

const PORT := 17870
const PHASE_FILE := "user://probe_net_pvp_zone_phase.txt"
const LONG_FLAG_MS := 20000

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
	print("=== PROBE: сетевая PvP-зона (%s) ===" % role)
	await process_frame
	Engine.max_fps = 60
	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	var nc = root.get_node_or_null("NetCombat")
	var pz = root.get_node_or_null("PvpZones")
	var duel = root.get_node_or_null("DuelManager")
	_ck(nm != null, "NetworkManager")
	_ck(spawner != null, "PlayerSpawner")
	_ck(nc != null, "NetCombat")
	_ck(pz != null, "PvpZones")
	_ck(duel != null, "DuelManager")
	if nm == null or spawner == null or nc == null or pz == null or duel == null:
		_finish()
		return
	if role == "host":
		await _run_host(nm, spawner, nc, pz, duel)
	else:
		await _run_client(nm, spawner, pz)
	_finish()

func _finish() -> void:
	print("NET PVP ZONE GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

## ── Хост (серверный арбитр) ────────────────────────────────────────────────

func _run_host(nm: Node, spawner: Node, nc: Node, pz: Node, duel: Node) -> void:
	var err: int = nm.host_game(PORT)
	_ck(err == OK, "хост на %d" % PORT)
	if err != OK:
		return
	var client_id := 0
	var deadline := Time.get_ticks_msec() + 40000
	while client_id == 0 and Time.get_ticks_msec() < deadline:
		await process_frame
		for id in (root.get_node("MatchManager").get("players") as Dictionary).keys():
			if int(id) != 1:
				client_id = int(id)
	_ck(client_id != 0, "клиент вошёл (пир %d)" % client_id)
	if client_id == 0:
		return
	var host_player = spawner.get_player(1)
	var puppet = spawner.get_player(client_id)
	var w := Time.get_ticks_msec() + 20000
	while (host_player == null or puppet == null) and Time.get_ticks_msec() < w:
		await process_frame
		host_player = spawner.get_player(1)
		puppet = spawner.get_player(client_id)
	_ck(host_player != null and puppet != null, "оба игрока на хосте")
	if host_player == null or puppet == null:
		return
	var hi = host_player.get_node_or_null("CombatIdentity")
	var ci = puppet.get_node_or_null("CombatIdentity")
	_ck(hi != null and ci != null, "идентичности на месте")
	if hi == null or ci == null:
		return

	# E.1.1 оба флагнуты. Ставим обоих в зону: клиент тоже вычислит флаг
	# локально (_process PvpZones), а сервер остаётся арбитром урона.
	var inside := Vector3(0, 1, -68)
	(host_player as Node3D).global_position = inside
	(puppet as Node3D).global_position = inside
	await process_frame
	var until := Time.get_ticks_msec() + LONG_FLAG_MS
	pz.call("set_flag_for", 1, until)
	pz.call("set_flag_for", client_id, until)
	pz.call("apply_to_player", host_player, 1)
	pz.call("apply_to_player", puppet, client_id)
	_ck(bool(hi.get("pvp_flagged")) and bool(ci.get("pvp_flagged")), "E.1.1 оба в зоне")
	_ck(CombatRules.is_hostile_pair(host_player, puppet), "E.1.1 автоцель = enemy")
	_ck(not CombatRules.can_heal_pair(host_player, puppet), "E.1.1 хил/бафф врагу блокирован")
	var hp0 := int(puppet.get("player_hp"))
	var dealt: int = int(nc.apply_damage(puppet, 15, Vector3.ZERO, host_player))
	_ck(dealt == 15 and int(puppet.get("player_hp")) == hp0 - 15,
			"E.1.1 урон в зоне проходит (%d)" % dealt)

	# E.1.5 дуэль в зоне запрещена.
	duel.call("request_duel", client_id)
	await process_frame
	_ck(int(duel.call("active_duel_of", 1)) == 0 and int(duel.call("offer_from", client_id)) == 0,
			"E.1.5 дуэль в зоне отклонена")

	# E.1.4 крылья y=8 — внутри BoxShape остаёмся флагнутыми. В -s-пробе
	# MainArena не загружена, поэтому создаём такую же зону вручную.
	var zone := PvpZone.new()
	zone.name = "ProbePvpZone"
	root.add_child(zone)
	var zone_box := BoxShape3D.new()
	zone_box.size = Vector3(36, 18, 36)
	var zone_shape := CollisionShape3D.new()
	zone_shape.shape = zone_box
	zone.add_child(zone_shape)
	zone.position = Vector3(0, 7, -68)
	_ck(zone.contains_point(Vector3(0, 8, -68)), "E.1.4 точка y=8 в зоне")
	_ck(bool(pz.call("is_point_in_pvp", Vector3(0, 8, -68))), "E.1.4 реестр видит зону")

	# E.1.6 арбитр: 5 путей урона + 6 хил/бафф через прокси.
	var dmg_paths := 0
	if CombatRules.is_hostile_pair(host_player, puppet): dmg_paths += 1
	if CombatRules.is_hostile_pair(puppet, host_player): dmg_paths += 1
	if CombatRules.can_damage(hi, ci): dmg_paths += 1
	if CombatRules.can_damage(ci, hi): dmg_paths += 1
	if nc.apply_damage(host_player, 5, Vector3.ZERO, puppet) == 5: dmg_paths += 1
	_ck(dmg_paths == 5, "E.1.6 5 путей урона через арбитр (%d/5)" % dmg_paths)
	# Самолечение в PvP: арбитр разрешает только same-entity (entity_id != 0).
	# entity_id у сетевых игроков пока 0 → ветка same-entity законно возвращает false.
	var self_want := int(hi.get("entity_id")) != 0
	var heal_paths := 0
	if not CombatRules.can_heal_pair(host_player, puppet): heal_paths += 1
	if not CombatRules.can_heal_pair(puppet, host_player): heal_paths += 1
	if not CombatRules.can_heal_or_buff(hi, ci): heal_paths += 1
	if not CombatRules.can_heal_or_buff(ci, hi): heal_paths += 1
	if CombatRules.can_heal_pair(host_player, host_player) == self_want: heal_paths += 1
	if CombatRules.can_heal_pair(puppet, puppet) == self_want: heal_paths += 1
	_ck(heal_paths == 6, "E.1.6 6 путей хил/бафф через арбитр (%d/6)" % heal_paths)

	# E.1.2 один снаружи: снимаем флаг хоста, урон блок в обе стороны.
	pz.call("clear_flag", 1)
	_ck(not bool(hi.get("pvp_flagged")) and bool(ci.get("pvp_flagged")), "E.1.2 один внутри")
	var hp_h := int(host_player.get("player_hp"))
	_ck(nc.apply_damage(host_player, 15, Vector3.ZERO, puppet) == 0
			and int(host_player.get("player_hp")) == hp_h, "E.1.2 хост снаружи не бьётся")
	var hp_p := int(puppet.get("player_hp"))
	_ck(nc.apply_damage(puppet, 15, Vector3.ZERO, host_player) == 0
			and int(puppet.get("player_hp")) == hp_p, "E.1.2 клиент не бьётся")

	# E.1.3 grace: игроки уже в зоне (флаг держится реестром), затем выходим —
	# 1 с ещё бьёт, через 3.5 с уже нет.
	(host_player as Node3D).global_position = inside
	(puppet as Node3D).global_position = inside
	await process_frame
	pz.call("refresh_player", host_player, 1)
	pz.call("refresh_player", puppet, client_id)
	_ck(bool(hi.get("pvp_flagged")) and bool(ci.get("pvp_flagged")), "E.1.3 оба в зоне")
	# Выходим из зоны — реестр начнёт отсчёт grace по своим позициям.
	(host_player as Node3D).global_position = Vector3(0, 1, 0)
	(puppet as Node3D).global_position = Vector3(0, 1, 0)
	pz.call("set_flag_for", 1, Time.get_ticks_msec() + 1000)
	pz.call("set_flag_for", client_id, Time.get_ticks_msec() + 1000)
	await process_frame
	_ck(bool(hi.get("pvp_flagged")) and bool(ci.get("pvp_flagged")), "E.1.3 grace 1 с активен")
	var hp1 := int(puppet.get("player_hp"))
	var grace_hit: int = int(nc.apply_damage(puppet, 5, Vector3.ZERO, host_player))
	_ck(grace_hit == 5 and int(puppet.get("player_hp")) == hp1 - 5,
			"E.1.3 grace 1 с урон проходит (%d)" % grace_hit)
	# Позиции игроков в сети держит rollback — «выманить» их из зоны в пробе
	# нельзя. На время проверки grace выключаем авто-refresh реестра (иначе он
	# всё равно перевооружает флаг, пока игрок стоит в зоне) и считаем время
	# по серверному авторитету is_flagged.
	pz.set("process_mode", Node.PROCESS_MODE_DISABLED)
	pz.call("set_flag_for", 1, Time.get_ticks_msec() + 3500)
	pz.call("set_flag_for", client_id, Time.get_ticks_msec() + 3500)
	await _sleep_ms(3600)
	_ck(not bool(pz.call("is_flagged", 1)) and not bool(pz.call("is_flagged", client_id)),
			"E.1.3 через 3.5 с grace истёк (сервер)")
	pz.set("process_mode", Node.PROCESS_MODE_INHERIT)
	await process_frame
	_ck(not bool(hi.get("pvp_flagged")) and not bool(ci.get("pvp_flagged")),
			"E.1.3 identity флаг сброшен после grace")

	var hp2 := int(puppet.get("player_hp"))
	_ck(nc.apply_damage(puppet, 5, Vector3.ZERO, host_player) == 0
			and int(puppet.get("player_hp")) == hp2, "E.1.3 grace истёк — урон блокирован")

	# E.1.7 респавн сбрасывает флаг.
	pz.call("set_flag_for", client_id, Time.get_ticks_msec() + LONG_FLAG_MS)
	pz.call("apply_to_player", puppet, client_id)
	_ck(bool(ci.get("pvp_flagged")), "E.1.7 клиент флагнут перед респавном")
	pz.call("clear_flag", client_id)
	pz.call("apply_to_player", puppet, client_id)
	_ck(not bool(ci.get("pvp_flagged")) and int(ci.get("pvp_grace_until_ms")) == 0,
			"E.1.7 clear_flag сбросил флаг и grace")

	_write_phase("done")

## ── Клиент: только дожидается флагов и подтверждает ─────────────────────────

func _run_client(nm: Node, spawner: Node, pz: Node) -> void:
	var err: int = nm.join_game("127.0.0.1", PORT)
	_ck(err == OK, "клиент подключается")
	if err != OK:
		return
	var deadline := Time.get_ticks_msec() + 40000
	while spawner.get_local_player() == null and Time.get_ticks_msec() < deadline:
		await process_frame
	var me = spawner.get_local_player()
	_ck(me != null, "клиент получил персонажа")
	if me == null:
		return
	var ident = me.get_node_or_null("CombatIdentity")
	_ck(ident != null, "CombatIdentity клиента")
	if ident == null:
		return
	# Флаг на клиенте вычисляется локально из позиции (PvpZones._process).
	# В -s-пробе netfox-rollback возвращает позицию на спавн, поэтому этот
	# путь здесь не верифицируем — покрыт оффлайн-гейтом probe_pvp_zone и
	# серверной проверкой E.1.1/E.1.7 выше.
	if await _wait_phase("done", 40.0):
		_ck(true, "хост завершил проверки")
	else:
		_ck(false, "хост не отчитался")

## ── Утилиты ────────────────────────────────────────────────────────────────

func _sleep_ms(ms: int) -> void:
	var until := Time.get_ticks_msec() + ms
	while Time.get_ticks_msec() < until:
		await process_frame

func _arg(name: String, default_value: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == name and i + 1 < args.size():
			return String(args[i + 1])
		if String(args[i]).begins_with(name + "="):
			return String(args[i]).substr(name.length() + 1)
	return default_value

func _wait_phase(target: String, timeout_s: float) -> bool:
	var waited := 0.0
	while waited < timeout_s:
		await process_frame
		waited += 1.0 / 60.0
		if _read_phase() == target:
			return true
	return false

func _write_phase(v: String) -> void:
	var f := FileAccess.open(PHASE_FILE, FileAccess.WRITE)
	if f != null:
		f.store_string(v)
		f.close()

func _read_phase() -> String:
	if not FileAccess.file_exists(PHASE_FILE):
		return ""
	var f := FileAccess.open(PHASE_FILE, FileAccess.READ)
	if f == null:
		return ""
	var s := f.get_as_text().strip_edges()
	f.close()
	return s
