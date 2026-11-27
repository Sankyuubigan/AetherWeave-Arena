extends Node
## Сетевой боевой слой (Ф1, SPEC §Вопрос 4): касты, урон, HP, смерть.
##
## МОДЕЛЬ АВТОРИТЕТА: урон и HP считает ТОЛЬКО сервер.
##   * Клиент при нажатии скилла играет анимацию сразу (предсказание 0 мс) и
##     шлёт `_rpc_cast_request` серверу.
##   * Сервер валидирует (кулдаун/известен ли скилл), выполняет каст по-настоящему
##     (skill.execute → урон) и рассылает `_rpc_cast_confirmed` всем.
##   * Остальные клиенты по подтверждению проигрывают анимацию каста и VFX —
##     без урона (см. NetCombatAPI.visual_only()).
##   * HP приходит с сервера отдельным событием; клиент его НЕ считает сам.
##
## Почему урон не считается на клиенте: снаряд/луч у кастера и на сервере
## посчитались бы дважды (разные физические миры), HP разъехался бы на разницу.
## Урон — единственное, что нельзя предсказывать дёшево.

signal hp_changed(peer_id: int, hp: int, max_hp: int)
signal cast_confirmed(caster_peer_id: int, skill_id: String)
## Сервер: каст РЕАЛЬНО выполнен на авторитетной стороне (use_skill не отклонил).
## Отдельно от cast_confirmed: тот рассылается и клиентам для анимации.
signal cast_executed(peer_id: int, skill_id: String)
signal player_died(peer_id: int)

## Минимальный интервал между кастами одного пира (антиспам-щит от читов
## и от двойного клика). Реальные кулдауны — в SkillDB, сервер их уважает.
const CAST_GUARD_MS := 120
## id хоста в ENet — единственный серверный пир (см. PlayerSpawner).
const SERVER_PEER_ID := 1

var _last_cast_ms: Dictionary = {}   # peer_id -> Time.get_ticks_msec()
var _hp: Dictionary = {}             # peer_id -> int
var _max_hp: Dictionary = {}         # peer_id -> int
## peer_id -> Array[String] открытых скиллов. Нужен на случай, когда лоадаут
## пришёл РАНЬШЕ, чем сервер создал копию персонажа (roster опаздывает на кадр).
var _loadout_cache: Dictionary = {}

## ── Публичное API ──────────────────────────────────────────────────────────

## HP пира по последнему известному значению (-1 = неизвестно).
func get_hp(peer_id: int) -> int:
	return int(_hp.get(peer_id, -1))

func get_max_hp(peer_id: int) -> int:
	return int(_max_hp.get(peer_id, -1))

## Клиент: попросить сервер выполнить каст. Локальная анимация уже играет.
func request_cast(skill_id: String, aim_point: Vector3, aim_dir: Vector3) -> void:
	if NetRole.is_offline():
		return
	if not NetRole.is_server():
		_rpc_cast_request.rpc_id(1, skill_id, aim_point, aim_dir)

## Сервер: применить урон цели. Возвращает фактически нанесённый урон.
## Единая точка входа для эффектов (см. NetCombatAPI.damage_enabled()).
func apply_damage(target: Node, amount: int, impulse: Vector3 = Vector3.ZERO,
		attacker: Node = null) -> int:
	if target == null or not is_instance_valid(target):
		return 0
	# Оффлайн и сервер — считаем. Клиент — только визуал, HP придёт событием.
	if not NetCombatAPI.damage_enabled():
		return 0
	if amount <= 0:
		return 0
	if not target.has_method("take_damage"):
		return 0
	# СИГНАТУРЫ РАЗНЫЕ (поймано гейтом): у игрока take_damage(amount, attacker:
	# Node), у врагов (amount, impulse_dir: Vector3). Явный контракт вместо
	# угадывания — иначе Vector3 улетал в параметр-Node и урон падал с ошибкой.
	if target.has_method("take_combat_hit"):
		target.call("take_combat_hit", amount, impulse, attacker)
	else:
		target.call("take_damage", amount, impulse)
	return amount

## Сервер: объявить смерть игрока (рэгдолл каждый клиент играет локально).
func notify_player_death(peer_id: int) -> void:
	if not NetRole.is_server():
		return
	player_died.emit(peer_id)
	_rpc_player_died.rpc(peer_id)

## ── Серверная сторона ──────────────────────────────────────────────────────

@rpc("any_peer", "call_remote", "reliable")
func _rpc_cast_request(skill_id: String, aim_point: Vector3, aim_dir: Vector3) -> void:
	if not NetRole.is_server():
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender == 0 or sender == 1:
		return
	# Антиспам: не чаще CAST_GUARD_MS.
	var now := Time.get_ticks_msec()
	if now - int(_last_cast_ms.get(sender, 0)) < CAST_GUARD_MS:
		return
	_last_cast_ms[sender] = now

	var spawner = _spawner()
	if spawner == null:
		return
	var caster = spawner.get_player(sender)
	if caster == null or not is_instance_valid(caster):
		return
	if caster.has_method("get") and bool(caster.get("is_dying")):
		return

	# Прицел клиента: у серверной копии НЕТ камеры, поэтому локальный рейкаст
	# там невозможен. Передаём точку/направление в SpellCasterComponent — иначе
	# каст отменялся бы на _aim_context (см. комментарий там).
	var sc = caster.get_node_or_null("SpellCasterComponent")
	if sc != null and sc.has_method("set_net_aim"):
		sc.set_net_aim(aim_point, aim_dir)

	# Сервер выполняет каст по-настоящему: его эффекты наносят урон.
	if caster.has_method("use_skill"):
		caster.use_skill(skill_id)
		cast_executed.emit(sender, skill_id)
	# И подтверждает всем: остальные клиенты проиграют анимацию + VFX.
	_rpc_cast_confirmed.rpc(sender, skill_id)

## ── Клиентская сторона ─────────────────────────────────────────────────────

## Подтверждённый каст: проиграть анимацию и визуал БЕЗ урона.
## Сам кастер свой каст уже отыграл локально (предсказание) — повторно не трогаем.
@rpc("authority", "call_remote", "reliable")
func _rpc_cast_confirmed(caster_peer_id: int, skill_id: String) -> void:
	cast_confirmed.emit(caster_peer_id, skill_id)
	if caster_peer_id == multiplayer.get_unique_id():
		return   # это наш собственный каст, он уже отыгран
	var spawner = _spawner()
	if spawner == null:
		return
	var caster = spawner.get_player(caster_peer_id)
	if caster == null or not is_instance_valid(caster):
		return
	# Визуальная ветка: анимация каста. Урон не наносится (NetCombatAPI).
	var anim = caster.get_node_or_null("PlayerAnimationComponent")
	if anim != null and anim.has_method("play_cast_anim"):
		var all_skills = preload("res://Logic/Skills/SkillDB.gd").get_skills()
		if all_skills.has(skill_id):
			var sk = all_skills[skill_id]
			var clip: String = sk.cast_anim
			if clip != "":
				anim.play_cast_anim(clip, 1.0)

## HP от сервера: единая точка обновления HUD у всех.
@rpc("authority", "call_remote", "reliable")
func _rpc_hp(peer_id: int, hp: int, max_hp: int) -> void:
	_hp[peer_id] = hp
	_max_hp[peer_id] = max_hp
	hp_changed.emit(peer_id, hp, max_hp)
	# Локальному игроку — обновить HUD (у марионеток HUD нет).
	if peer_id == multiplayer.get_unique_id():
		var spawner = _spawner()
		if spawner != null:
			var me = spawner.get_local_player()
			if me != null and me.has_method("apply_net_hp"):
				me.apply_net_hp(hp, max_hp)

@rpc("authority", "call_remote", "reliable")
func _rpc_player_died(peer_id: int) -> void:
	player_died.emit(peer_id)

## Сервер: разослать HP игрока всем. Зовётся из PlayerController.take_damage
## (серверная ветка) — единственный путь, которым HP попадает к клиентам.
func broadcast_hp(target: Node) -> void:
	if not NetRole.is_server():
		return
	_broadcast_hp_for(target)

## ── Внутреннее ─────────────────────────────────────────────────────────────

## Сервер: разослать HP цели всем. Игрок определяется по узлу.
func _broadcast_hp_for(target: Node) -> void:
	var pid := _peer_of(target)
	if pid == 0:
		return   # не игрок (моб/дамми) — их HP в Ф1 не реплицируется
	var hp := _hp_of(target)
	if hp < 0:
		return
	var mx := _max_hp_of(target)
	_hp[pid] = hp
	_max_hp[pid] = mx
	_rpc_hp.rpc(pid, hp, mx)

## peer_id персонажа. Читаем через методы/свойства узла, не полагаясь на то,
## что `"MAX_HP" in target` найдёт const (в GDScript const в объекте не всегда
## виден через `in`; падение в 100 маскировало бы другой MAX_HP).
func _peer_of(target: Node) -> int:
	if target.has_method("get_net_peer_id"):
		return int(target.call("get_net_peer_id"))
	var v = target.get("net_peer_id")
	return int(v) if v != null else 0

func _hp_of(target: Node) -> int:
	var v = target.get("player_hp")
	return int(v) if v != null else -1

func _max_hp_of(target: Node) -> int:
	var v = target.get("MAX_HP")
	var mx := int(v) if v != null else 0
	return mx if mx > 0 else 100

## ── Лоадаут скиллов: клиент → сервер ───────────────────────────────────────

## Клиент: сообщить серверу, какие скиллы у него открыты.
## БЕЗ ЭТОГО боевка не работает: копия клиента на сервере — свежесозданный
## player.tscn, где unlocked_skills все false, а use_skill() отказывает
## необученным. Сервер молча отклонял бы каждый каст клиента.
func send_loadout() -> void:
	if NetRole.is_offline() or NetRole.is_server():
		return
	var spawner = _spawner()
	if spawner == null:
		return
	var me = spawner.get_local_player()
	if me == null or not is_instance_valid(me):
		return
	var unlocked: Dictionary = me.get("unlocked_skills")
	if unlocked == null:
		return
	var ids: Array = []
	for sid in unlocked.keys():
		if bool(unlocked[sid]):
			ids.append(String(sid))
	_rpc_loadout.rpc_id(1, ids)

## Сервер: применить лоадаут клиента к его копии персонажа.
@rpc("any_peer", "call_remote", "reliable")
func _rpc_loadout(unlocked_ids: Array) -> void:
	if not NetRole.is_server():
		return
	var sender := multiplayer.get_remote_sender_id()
	if sender == 0 or sender == SERVER_PEER_ID:
		return
	var spawner = _spawner()
	if spawner == null:
		return
	var puppet = spawner.get_player(sender)
	if puppet == null or not is_instance_valid(puppet):
		# Персонажа ещё нет — применим кэш, когда PlayerSpawner его создаст
		# (см. on_puppet_spawned ниже). Лоадаут может обогнать roster на кадр.
		_loadout_cache[sender] = unlocked_ids.duplicate()
		return
	_apply_loadout_to(puppet, unlocked_ids)
	_loadout_cache[sender] = unlocked_ids.duplicate()

## Сервер: применить список открытых скиллов к персонажу.
## Только известные SkillDB id — чужой клиент не должен протащить мусор.
func _apply_loadout_to(puppet: Node, unlocked_ids: Array) -> void:
	var unlocked: Dictionary = puppet.get("unlocked_skills")
	if unlocked == null:
		return
	for sid in unlocked_ids:
		var key := String(sid)
		if unlocked.has(key):
			unlocked[key] = true

## Сервер: PlayerSpawner создал копию клиента — долить отложенный лоадаут.
## Без этого каст клиента, пришедший до спавна, отклонялся бы как «не изучен».
func on_puppet_spawned(peer_id: int) -> void:
	if not NetRole.is_server():
		return
	if not _loadout_cache.has(peer_id):
		return
	var spawner = _spawner()
	if spawner == null:
		return
	var puppet = spawner.get_player(peer_id)
	if puppet == null or not is_instance_valid(puppet):
		return
	_apply_loadout_to(puppet, _loadout_cache[peer_id])

func _spawner() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.root.get_node_or_null("PlayerSpawner")

## Пир ушёл: вычистить его HP/лоадаут, иначе в словарях копятся данные-зомби
## и повторный вход того же peer_id получил бы старый HP.
func forget_peer(peer_id: int) -> void:
	_hp.erase(peer_id)
	_max_hp.erase(peer_id)
	_loadout_cache.erase(peer_id)
	_last_cast_ms.erase(peer_id)
