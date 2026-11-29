extends SceneTree
## Гейт ФИКС 3 (06-ответ спеца 28.11.26): лоадаут-ресинк и отказы каста.
## Нужны два реальных ENet-пира: --role host / --role client.
##
## Сценарий (клиент):
##   0) стартовый набор (ФИКС 3.2 «свежий игрок не пустой»): fireball
##      кастуется сразу после спавна, сервер подтверждает;
##   1) ПРЯМОЙ request_cast закрытого meteor (имитация читера мимо локальной
##      unlocked-проверки) — сервер ОТКАЗЫВАЕТ: подтверждения нет, пришёл
##      _rpc_cast_rejected → тост «Навык не изучен (сервер)» (ФИКС 3.6:
##      ноль молчаливых отказов);
##   2) «загрузка пресета» ПОСЛЕ спавна: meteor разблокирован + emit
##      loadout_changed → сервер применяет к копии (ФИКС 3.5);
##   3) каст meteor → cast_executed на сервере + confirmed на клиенте;
##   4) мусорный id hack_skill_x в лоадауте — LoadoutValidator его режет
##      (на копии не появляется), meteor остаётся открытым.
## EXIT 0 = PASS (обе стороны).

const PORT := 17812

var _fails := 0
## Хост: кадровые метки исполнения кастов и разблокировки (для проверки
## «закрытый скилл не исполняется ДО ресинка лоадаута»).
var _host_frame := 0
var _meteor_exec_frames: Array[int] = []
var _unlocked_frame := -1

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
	print("=== PROBE: лоадаут-ресинк и отказы каста — ФИКС 3 (%s) ===" % role)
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

	print("NET LOADOUT RESYNC GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

func _wait_frames(n: int) -> void:
	for i in n:
		await process_frame

## Стеночное ожидание: headless process_frame крутится БЫСТРЕЕ реального времени,
## поэтому «N кадров» ≠ N/60 с. Для RPC-раундтрипов и CAST_GUARD_MS (120 мс)
## ждём реальные миллисекунды.
func _wait_ms(ms: int) -> void:
	var deadline := Time.get_ticks_msec() + ms
	while Time.get_ticks_msec() < deadline:
		await process_frame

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
	_ck(puppet != null, "копия клиента на сервере")
	if puppet == null:
		return
	var nc = root.get_node_or_null("NetCombat")
	if nc == null:
		_ck(false, "NetCombat есть")
		return
	# Кадровые метки: каждый cast_executed запоминаем кадром, момент
	# разблокировки meteor на копии — тоже. Проверка античита: НИ ОДНОГО
	# исполнения meteor ДО переворота unlocked (раньше окно было слепым —
	# «meteor исполнен» в общем таймауте ловил и легальный каст после пресета).
	nc.cast_executed.connect(func(_peer, sid):
		if String(sid) == "meteor":
			_meteor_exec_frames.append(_host_frame))

	var w_deadline := Time.get_ticks_msec() + 30000
	while Time.get_ticks_msec() < w_deadline \
			and not (_unlocked_frame > 0 and not _meteor_exec_frames.is_empty()):
		await process_frame
		_host_frame += 1
		if _unlocked_frame < 0 and is_instance_valid(puppet):
			var un = puppet.get("unlocked_skills")
			if un != null and bool(un.get("meteor", false)):
				_unlocked_frame = _host_frame

	_ck(_unlocked_frame > 0, "loadout_changed доехал: meteor открыт на серверной копии (кадр %d)" % _unlocked_frame)
	var before_unlock := false
	for f in _meteor_exec_frames:
		if f < _unlocked_frame:
			before_unlock = true
	_ck(not before_unlock, "закрытый meteor ДО ресинка НЕ исполнен (античит)")
	_ck(not _meteor_exec_frames.is_empty(),
			"каст meteor после «пресета» исполнен сервером (cast_executed)")

	# 4) Мусорный id: клиент шлёт hack_skill_x — валидатор режет.
	# Ждём СТЕНОЧНО: headless-кадры быстрее реального времени, а клиент
	# отправляет мусорный лоадаут через ~1.5 с после meteor.
	await _wait_ms(2500)
	if not is_instance_valid(puppet):
		_ck(false, "копия жива к проверке валидатора")
		return
	var un2 = puppet.get("unlocked_skills")
	_ck(un2 != null and not bool(un2.get("hack_skill_x", false)),
			"мусорный id НЕ протащен (LoadoutValidator)")
	_ck(un2 != null and bool(un2.get("meteor", false)),
			"валидный id переживает валидацию")

## ── Клиент ─────────────────────────────────────────────────────────────────

func _run_client(nm: Node, spawner: Node) -> void:
	# ИЗОЛЯЦИЯ ОТ РЕАЛЬНОГО ПРОФИЛЯ (флейк 29.11.26): PlayerSession._ready грузит
	# user://profiles/offline_profile.json даже в -s-пробе (save_enabled глушит
	# только запись). В профиле юзера meteor=true → клиент при спавне слал его
	# серверу, «закрытый» meteor исполнялся, гейт ловил ложные FAIL. Ставим
	# ЧИСТОГО «нового игрока»: has_state=true с одним стартовым набором —
	# restore применит его в _ready, а _ensure_local_loadout (там ещё и
	# user://skill_presets.json с meteor) ранний return по has_state.
	var ps = root.get_node_or_null("PlayerSession")
	if ps != null:
		var clean := PlayerRecord.new()
		clean.unlocked_skills = {"fireball": true, "thunderclap": true}
		clean.skill_points = 50
		clean.equipped_bar = ["fireball", "thunderclap"]
		ps.record = clean
		ps.has_state = true
		ps.unlocked_skills = clean.unlocked_skills.duplicate()
		ps.skill_points = clean.skill_points
		ps.bar = clean.equipped_bar.duplicate()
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
	var nc = root.get_node_or_null("NetCombat")
	var ab = me.get_node_or_null("ActionBar")
	if nc == null:
		_ck(false, "NetCombat есть")
		return
	var confirmed: Array = []
	var my_id := root.get_multiplayer().get_unique_id()
	nc.cast_confirmed.connect(func(peer, sid):
		if int(peer) == my_id:
			confirmed.append(String(sid)))

	# Прогрев: deferred send_loadout уезжает, соединение стабилизируется.
	await _wait_ms(500)

	# 0) Стартовый набор: свежий игрок не пуст (ФИКС 3.2).
	var ok_fire: bool = me.use_skill("fireball")
	_ck(ok_fire, "стартовый fireball ушёл в request_cast")
	var got_fire := false
	var deadline := Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < deadline and not got_fire:
		await process_frame
		got_fire = confirmed.has("fireball")
	_ck(got_fire, "сервер подтвердил fireball (cast_confirmed)")

	# 1) Читерский запрос закрытого meteor (мимо локальной unlocked-проверки).
	await _wait_ms(200)  # CAST_GUARD_MS=120 с запасом
	nc.request_cast("meteor", me.global_position + Vector3(0, 1.2, 0),
			-me.global_transform.basis.z)
	var toast_text := ""
	deadline = Time.get_ticks_msec() + 2000
	while Time.get_ticks_msec() < deadline and toast_text == "":
		await process_frame
		if ab != null:
			var t = ab.get("_toast")
			if t != null and is_instance_valid(t) and t.visible:
				toast_text = String(t.text)
	_ck(toast_text == "Навык не изучен (сервер)",
			"пришёл _rpc_cast_rejected → тост (получили: «%s»)" % toast_text)
	_ck(not confirmed.has("meteor"), "подтверждения закрытого meteor НЕТ")

	# 2) «Загрузка пресета» ПОСЛЕ спавна + ресинк лоадаута.
	me.unlocked_skills["meteor"] = true
	if me.has_signal("loadout_changed"):
		me.loadout_changed.emit()
	await _wait_ms(500)

	# 3) Каст meteor — теперь сервер обязан подтвердить.
	var ok_m: bool = me.use_skill("meteor")
	_ck(ok_m, "meteor: use_skill отправил запрос (разблокирован)")
	var got_m := false
	deadline = Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < deadline and not got_m:
		await process_frame
		got_m = confirmed.has("meteor")
	_ck(got_m, "сервер подтвердил meteor после ресинка лоадаута")

	# 4) Мусорный id в лоадауте (проверка копии — на хосте).
	await _wait_ms(500)
	me.unlocked_skills["hack_skill_x"] = true
	if me.has_signal("loadout_changed"):
		me.loadout_changed.emit()
	# Держим соединение, пока хост проверит валидатор на копии.
	await _wait_ms(4000)

## ── Аргументы ──────────────────────────────────────────────────────────────

func _arg(name: String, default_value: String) -> String:
	var args := OS.get_cmdline_user_args()
	for i in range(args.size()):
		if String(args[i]) == name and i + 1 < args.size():
			return String(args[i + 1])
		if String(args[i]).begins_with(name + "="):
			return String(args[i]).substr(name.length() + 1)
	return default_value
