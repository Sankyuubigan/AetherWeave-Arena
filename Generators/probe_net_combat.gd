extends SceneTree
## Гейт Ф1.2: БОЁВКА по сети (касты, урон, HP).
##
## Два реальных ENet-пира: --role=host и --role=client, порт общий.
## Доказываем:
##   1) клиент: локальный урон ВЫКЛЮЧЕН (take_damage не меняет HP);
##   2) сервер: урон применяется и HP цели падает;
##   3) серверный HP доезжает до клиента и совпадает;
##   4) каст клиента принимается сервером и выполняется ПО-НАСТОЯЩЕМУ
##      (на серверной копии стартовал кулдаун — значит use_skill не отклонил).
##
## Роли синхронизируются через файл-фазу в user://, а не таймингом:
## иначе гонка на старте (клиент может не успеть подключиться).
##
## EXIT 0 = PASS.

const PORT := 17821
const PHASE_FILE := "user://probe_net_combat_phase.txt"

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
	print("=== PROBE: боёвка по сети (%s) ===" % role)
	await process_frame

	var nm = root.get_node_or_null("NetworkManager")
	var spawner = root.get_node_or_null("PlayerSpawner")
	var nc = root.get_node_or_null("NetCombat")
	_ck(nm != null, "автолоад NetworkManager")
	_ck(spawner != null, "автолоад PlayerSpawner")
	_ck(nc != null, "автолоад NetCombat")
	if nm == null or spawner == null or nc == null:
		print("NET COMBAT GATE: FAIL (нет автолоадов)")
		quit(1)
		return

	if role == "host":
		await _run_host(nm, spawner, nc)
	else:
		await _run_client(nm, spawner, nc)

	print("NET COMBAT GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

## ── Хост ───────────────────────────────────────────────────────────────────

func _run_host(nm: Node, spawner: Node, nc: Node) -> void:
	_write_phase("starting")
	var err: int = nm.host_game(PORT, MatchTypes.GameMode.COOP_PVE)
	_ck(err == OK, "хост поднят на %d" % PORT)
	if err != OK:
		return

	var waited := 0.0
	while spawner.get_roster().size() < 2 and waited < 40.0:
		await process_frame
		waited += 1.0 / 60.0
	_ck(spawner.get_roster().size() >= 2, "клиент подключился")
	if spawner.get_roster().size() < 2:
		return

	var client_id := 0
	for id in spawner.get_roster():
		if int(id) != 1:
			client_id = int(id)
	var puppet = spawner.get_player(client_id)
	_ck(puppet != null, "сервер видит копию клиента")
	if puppet == null:
		return

	_ck(NetCombatAPI.damage_enabled(), "сервер: урон разрешён")

	# Ждём, пока клиент сделает свои локальные проверки: иначе урон долетит
	# ДО того, как он зафиксирует исходный HP, и сравнение станет бессмысленным
	# (гонка ловилась: 85→85 вместо 100→85).
	_write_phase("wait_client_ready")
	_ck(await _wait_phase("client_ready", 45.0), "клиент готов к проверке урона")

	var hp_before: int = int(puppet.get("player_hp"))
	_ck(hp_before > 0, "сервер: у клиента есть HP (%d)" % hp_before)

	nc.apply_damage(puppet, 15, Vector3.ZERO, null)
	await process_frame
	var hp_after: int = int(puppet.get("player_hp"))
	_ck(hp_after == hp_before - 15,
			"сервер: урон применён (%d → %d)" % [hp_before, hp_after])
	_ck(nc.get_hp(client_id) == hp_after,
			"сервер: HP записан в реестр NetCombat (%d)" % nc.get_hp(client_id))

	_write_phase("damaged")
	_ck(await _wait_phase("client_checked", 25.0), "клиент принял серверный HP")

	# cast_executed — сервер реально вызвал use_skill (не отклонил как
	# «не изучен»). Кулдаун для проверки не годится: у fireball его нет.
	var executed := [false]
	nc.cast_executed.connect(func(pid, sid):
		if int(pid) == client_id and String(sid) == "fireball":
			executed[0] = true
	)
	_write_phase("cast_now")
	_ck(await _wait_phase("cast_done", 30.0), "клиент выполнил каст по сети")
	_ck(executed[0], "сервер: каст клиента реально выполнен (use_skill вызван)")

	_write_phase("finish")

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

## ── Клиент ─────────────────────────────────────────────────────────────────

func _run_client(nm: Node, spawner: Node, nc: Node) -> void:
	var err: int = nm.join_game("127.0.0.1", PORT)
	_ck(err == OK, "клиент подключается")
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

	_ck(not NetCombatAPI.damage_enabled(), "клиент: локальный урон ВЫКЛЮЧЕН")
	var hp_before: int = int(me.get("player_hp"))
	me.take_damage(50, null)
	await process_frame
	_ck(int(me.get("player_hp")) == hp_before,
			"клиент: take_damage не изменил HP локально (%d)" % hp_before)

	# Готовность объявляем ТОЛЬКО теперь: хост начнёт бить после этого, и
	# сравнение hp_before/hp_now будет честным (без гонки).
	_write_phase("client_ready")

	if not await _wait_phase("damaged", 45.0):
		_ck(false, "дождались серверного урона")
		return
	var hp_now: int = int(me.get("player_hp"))
	_ck(hp_now < hp_before, "клиент: серверный урон применился (%d → %d)" % [hp_before, hp_now])
	_ck(nc.get_hp(_my_id()) == hp_now,
			"клиент: HP в реестре совпадает с персонажем")
	_write_phase("client_checked")

	if not await _wait_phase("cast_now", 45.0):
		_ck(false, "дождались команды на каст")
		return
	var got_confirm := [false]
	nc.cast_confirmed.connect(func(caster_id, _sid):
		if int(caster_id) == _my_id():
			got_confirm[0] = true
	)
	# fireball открываем принудительно: гейт не должен зависеть от профиля.
	var unlocked: Dictionary = me.get("unlocked_skills")
	unlocked["fireball"] = true
	nc.send_loadout()
	await process_frame
	me.use_skill("fireball")

	var waited2 := 0.0
	while waited2 < 25.0 and not got_confirm[0]:
		await process_frame
		waited2 += 1.0 / 60.0
	_ck(got_confirm[0], "клиент: сервер подтвердил каст")
	if got_confirm[0]:
		_write_phase("cast_done")

## ── Аргументы ──────────────────────────────────────────────────────────────

## Свой peer_id. В -s-скрипте `multiplayer` — не глобальный идентификатор,
## берём его у дерева.
func _my_id() -> int:
	return root.multiplayer.get_unique_id()

func _arg(name: String, default_value: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == name and i + 1 < args.size():
			return String(args[i + 1])
		if String(args[i]).begins_with(name + "="):
			return String(args[i]).substr(name.length() + 1)
	return default_value
