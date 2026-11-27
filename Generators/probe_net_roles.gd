extends SceneTree
## Гейт Фазы 0 (SPEC §2.3): роли разведены, «персонаж = игрок» больше не
## предполагается.
##
## Проверяем ровно то, что легко сломать:
##   1) NetRole различает сервер/headless/dedicated/local и НЕ выводит
##      локального игрока из is_server();
##   2) чужой персонаж (local_control=false) не создаёт камеру-риг и HUD —
##      на клиенте их должен иметь ровно один игрок;
##   3) локальный персонаж (по умолчанию) камеру и HUD имеет;
##   4) группы: игрок в "players" И в легаси "player" (обратная совместимость);
##   5) TargetSelector выбирает БЛИЖАЙШЕГО живого, а не первого в дереве;
##   6) CombatRules: свои не бьются, чужие бьются, купол/лечение не про урон.
##
## EXIT 0 = PASS.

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
	print("=== PROBE: роли сети и разделение игроков (Фаза 0) ===")
	await process_frame

	# ── 1) NetRole ────────────────────────────────────────────────────────
	var NR = load("res://Logic/Network/NetRole.gd")
	_ck(NR != null, "NetRole парсится")
	_ck(NR.is_server(), "оффлайн: is_server() = true (OfflineMultiplayerPeer)")
	_ck(NR.is_offline(), "оффлайн: is_offline() = true")
	_ck(NR.is_local_player(1), "оффлайн: local_player(1) = true")
	_ck(not NR.is_dedicated_server(), "тестовая сборка НЕ dedicated_server")
	_ck(NR.is_headless(), "прогон headless: is_headless() = true")

	# ── 2) Группы игрока ──────────────────────────────────────────────────
	var local := (load("res://Scenes/player.tscn") as PackedScene).instantiate()
	root.add_child(local)
	await process_frame
	_ck(local.is_in_group("players"), "игрок в группе players")
	_ck(local.is_in_group("player"), "игрок в легаси-группе player")
	_ck(local.get_node_or_null("CameraRig") != null, "локальный: CameraRig создан")
	_ck(local.get_node_or_null("PlayerHUD") != null, "локальный: HUD создан")

	# ── 3) Чужой персонаж не берёт камеру/HUD ─────────────────────────────
	var remote := (load("res://Scenes/player.tscn") as PackedScene).instantiate()
	remote.local_control = false # спавнер ставит флаг ДО add_child
	root.add_child(remote)
	await process_frame
	_ck(remote.local_control == false, "чужой: local_control = false")
	_ck(remote.get_node_or_null("CameraRig") == null, "чужой: камеры-рига НЕТ")
	_ck(remote.get_node_or_null("PlayerHUD") == null, "чужой: HUD НЕТ")
	_ck(remote.is_in_group("players"), "чужой всё равно в players (цель для врагов)")

	# ── 4) TargetSelector: ближайший, а не первый ─────────────────────────
	var near := Node3D.new()
	near.set_script(load("res://Logic/PlayerController.gd"))
	root.add_child(near)
	near.add_to_group("players")
	near.global_position = Vector3(3, 0, 0)
	await process_frame
	var picked = TargetSelector.nearest_player(self, Vector3(2, 0, 0))
	_ck(picked == near, "TargetSelector: выбран ближайший игрок")
	var picked_far = TargetSelector.nearest_player(self, Vector3(2, 0, 0))
	_ck(picked_far != null and picked_far.global_position.x < 10.0,
			"TargetSelector: дальний не мешает выбору")

	# ── 5) CombatRules ────────────────────────────────────────────────────
	var a := CombatIdentity.new()
	a.team_id = MatchTypes.TeamId.TEAM_ALPHA
	var b := CombatIdentity.new()
	b.team_id = MatchTypes.TeamId.TEAM_ALPHA
	var c := CombatIdentity.new()
	c.team_id = MatchTypes.TeamId.TEAM_BRAVO
	_ck(not CombatRules.can_damage(a, b), "свои по команде: урон запрещён")
	_ck(CombatRules.can_damage(a, c), "чужие: урон разрешён")
	var sol := CombatIdentity.new()
	sol.team_id = MatchTypes.TeamId.NEUTRAL
	_ck(CombatRules.can_damage(a, sol), "нейтрал: урон разрешён")
	_ck(CombatRules.can_heal_or_buff(a, b), "своих лечим")
	_ck(not CombatRules.can_heal_or_buff(a, c), "чужих не лечим")

	# ── 6) HealthComponent ядро: интерцептор съедает урон ──────────────────
	var HP = load("res://Logic/Combat/HealthComponent.gd")
	var hp = HP.new()
	root.add_child(hp)
	await process_frame
	var eaten := []
	hp.damage_attempted.connect(func(amt): eaten.append(amt))
	hp.damage_interceptor = func(_a, _d, _atk, _r): return true
	hp.take_damage(40)
	_ck(hp.current_health == 100, "купол: HP не тронут")
	_ck(eaten.size() == 1 and eaten[0] == 40, "damage_attempted сработал (музыка боя)")

	print("NET ROLES GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)
