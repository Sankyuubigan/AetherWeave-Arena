extends SceneTree
## Гейт Фазы B (29.11.26, 07-ответ спеца): правила PvP-зоны офлайн.
## Запуск: Godot --headless -s res://Generators/probe_pvp_zone.gd
## Проверки: 3с grace, оба флагнуты, хил симметричен, 5 точек через арбитр.

var _checks := 0
var _fails: Array[String] = []

func _init() -> void:
	call_deferred("_run")

func _ok(cond: bool, name: String) -> void:
	_checks += 1
	if not cond:
		_fails.append(name)
		print("[PVP] FAIL: %s" % name)

func _make_zone(center: Vector3, size: Vector3) -> PvpZone:
	var z := PvpZone.new()
	z.name = "ProbePvpZone"
	var cs := CollisionShape3D.new()
	cs.name = "Shape"
	cs.shape = BoxShape3D.new()
	(cs.shape as BoxShape3D).size = size
	z.add_child(cs)
	root.add_child(z)
	z.global_position = center
	return z

func _make_fighter(name: String, peer: int, team: int, pos: Vector3) -> Node3D:
	var p := Node3D.new()
	p.name = name
	var ident := CombatIdentity.new()
	ident.name = "CombatIdentity"
	ident.entity_id = peer
	ident.peer_id = peer
	ident.team_id = team
	p.add_child(ident)
	root.add_child(p)
	p.global_position = pos
	return p

func _run() -> void:
	print("[PVP] старт гейта правил PvP-зоны")
	var reg := root.get_node_or_null("PvpZones")
	_ok(reg != null, "автолоад PvpZones доступен")
	if reg == null:
		_finish()
		return
	var zone := _make_zone(Vector3(0, 7, -68), Vector3(36, 18, 36))
	_ok(zone.contains_point(Vector3(0, 0, -68)), "зона покрывает y=0")
	_ok(zone.contains_point(Vector3(0, 8, -68)), "зона покрывает крылья y=8")
	_ok(not zone.contains_point(Vector3(0, 20, -68)), "зона НЕ покрывает y=20")
	_ok(not zone.contains_point(Vector3(0, 0, -40)), "зона НЕ покрывает центр карты")

	var a := _make_fighter("A", 2, MatchTypes.TeamId.TEAM_ALPHA, Vector3(0, 1, -68))
	var b := _make_fighter("B", 3, MatchTypes.TeamId.TEAM_ALPHA, Vector3(2, 1, -68))
	var ia := a.get_node("CombatIdentity") as CombatIdentity
	var ib := b.get_node("CombatIdentity") as CombatIdentity
	_ok(not CombatRules.can_damage(ia, ib), "вне зоне свои не бьют")
	_ok(CombatRules.can_heal_or_buff(ia, ib), "вне зоны свой лечится")

	# Оба в зоне: refresh_player ставит флаг через реестр.
	_ok(reg.call("refresh_player", a, 2), "A флагнут в зоне")
	_ok(reg.call("refresh_player", b, 3), "B флагнут в зоне")
	_ok(ia.pvp_flagged and ib.pvp_flagged, "флаг скопирован в CombatIdentity")
	_ok(CombatRules.can_damage(ia, ib), "в зоне урон проходит")
	_ok(not CombatRules.can_heal_or_buff(ia, ib), "в зоне хил заблокирован")
	_ok(CombatRules.is_hostile_pair(a, b), "is_hostile_pair видит врага в зоне")
	_ok(not CombatRules.can_heal_pair(a, b), "can_heal_pair блокирует врага в зоне")

	# Grace: A вышел, но флаг ещё держится.
	reg.call("set_flag_for", 2, Time.get_ticks_msec() + 1000)
	_ok(bool(reg.call("is_flagged", 2)), "grace 1с: флаг ещё жив")
	_ok(CombatRules.can_damage(ia, ib), "grace 1с: урон проходит")
	reg.call("set_flag_for", 2, Time.get_ticks_msec() - 500)
	_ok(not bool(reg.call("is_flagged", 2)), "через grace: флаг сброшен")
	_ok(not CombatRules.can_damage(ia, ib), "через grace: урон заблокирован")

	# Один снаружи: B вне зоны, A в зоне — урон НЕ проходит ни в одну сторону.
	reg.call("set_flag_for", 2, Time.get_ticks_msec() + 3000)
	ib.pvp_flagged = false
	_ok(not CombatRules.can_damage(ia, ib), "один снаружи: A → B блок")
	_ok(not CombatRules.can_damage(ib, ia), "один снаружи: B → A блок")

	# Крылья: точка y=8 всё ещё в зоне.
	var flyer := _make_fighter("Flyer", 4, MatchTypes.TeamId.TEAM_ALPHA, Vector3(0, 8, -68))
	_ok(bool(reg.call("refresh_player", flyer, 4)), "крылья y=8 флагнуты")

	# Респавн: clear_flag снимает флаг и в identity.
	reg.call("clear_flag", 2)
	_ok(not ia.pvp_flagged and ia.pvp_grace_until_ms == 0, "респавн сбрасывает флаг")
	_finish()

func _finish() -> void:
	print("[PVP] итого %d проверок, провалов %d" % [_checks, _fails.size()])
	for f in _fails:
		print("[PVP]  - %s" % f)
	quit(1 if not _fails.is_empty() else 0)
