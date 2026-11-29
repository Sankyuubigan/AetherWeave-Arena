extends Node
## Сетевой боевой слой (Ф1, SPEC §Вопрос 4): касты, урон, HP, смерть.
##
## МОДЕЛЬ АВТОРИТЕТА (спец 05-ответ, В5): урон и HP считает ТОЛЬКО сервер,
## презентация каста — ровно ОДИН раз на каждой машине, по подтверждению.
##   * Клиент при нажатии скилла НЕ предсказывает: шлёт `_rpc_cast_request`.
##   * Сервер валидирует (лоадаут/is_dying/кулдаун), исполняет каст
##     по-настоящему (server_cast → skill.execute → урон), выдаёт cast_seq_id
##     и рассылает `_rpc_cast_confirmed` ВСЕМ (call_local; сервер свой
##     отыгрыш скипает — он уже сыграл полный cast_skill).
##   * Каждый клиент по подтверждению играет ПОЛНУЮ презентацию (анимация +
##     VFX + снаряды) на копии кастера — раньше чужие фаерболы были невидимы.
##   * Дедуп по cast_seq_id: повторов нет ни у кого.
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
signal player_respawned(peer_id: int, point: Vector3)
## Сколько секунд труп лежит до серверного воскрешения (как в оффлайне — 2.5 с).
const RESPAWN_DELAY_S := 2.5

## Минимальный интервал между кастами одного пира (антиспам-щит от читов
## и от двойного клика). Реальные кулдауны — в SkillDB, сервер их уважает.
const CAST_GUARD_MS := 120
## Валидатор лоадаута — через preload, не через class_name: check_parse
## грузит скрипты поодиночке, глобальный реестр классов может быть неосвежён.
const LoadoutValidatorScript := preload("res://Logic/Network/LoadoutValidator.gd")
## id хоста в ENet — единственный серверный пир (см. PlayerSpawner).
const SERVER_PEER_ID := 1

var _last_cast_ms: Dictionary = {}   # peer_id -> Time.get_ticks_msec()
var _hp: Dictionary = {}             # peer_id -> int
var _max_hp: Dictionary = {}         # peer_id -> int
## peer_id -> Array[String] открытых скиллов. Нужен на случай, когда лоадаут
## пришёл РАНЬШЕ, чем сервер создал копию персонажа (roster опаздывает на кадр).
var _loadout_cache: Dictionary = {}
## СЕРВЕР: peer_id -> последний выданный порядковый номер каста (cast_seq_id).
var _cast_seq: Dictionary = {}
## КЛИЕНТ: peer_id -> последний ОТОГРАННЫЙ seq (дедуп confirmed).
var _played_seq: Dictionary = {}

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
	# Командный фильтр (PRP Фаза 2.3): оба с идентичностью — урон через арбитр
	# CombatRules (в COOP свои не бьют друг друга, в PvP бьют). Сам-в-себя не
	# фильтруем (пути самоурона не меняются); нет идентичностей (мобы,
	# attacker=null в гейтах) — как раньше.
	if attacker != null and attacker != target:
		var tgt_ident := _identity_of(target)
		var atk_ident := _identity_of(attacker)
		if tgt_ident != null and atk_ident != null \
				and not CombatRules.can_damage(atk_ident, tgt_ident):
			print("[NetCombat] урон запрещён арбитром (team %d → %d)"
					% [atk_ident.team_id, tgt_ident.team_id])
			return 0
		# Дуэль non-lethal (Фаза 3): урон в дуэлянта клампится так, чтобы у
		# цели остался 1 HP — финал «положил», а не убил; победитель — атакующий.
		if tgt_ident != null and atk_ident != null \
				and int(tgt_ident.active_duel_id) != 0 \
				and int(tgt_ident.active_duel_id) == int(atk_ident.active_duel_id):
			var hp_now := _hp_of(target)
			if hp_now <= 1:
				amount = 0  # уже на полу 1 HP — урона нет, дуэль завершается
			elif hp_now - amount < 1:
				amount = hp_now - 1
			if amount > 0 and hp_now - amount <= 1:
				var dm := get_node_or_null("/root/DuelManager")
				if dm != null and dm.has_method("report_downed"):
					dm.call_deferred("report_downed", target, attacker)
	# СИГНАТУРЫ РАЗНЫЕ (поймано гейтом): у игрока take_damage(amount, attacker:
	# Node), у врагов (amount, impulse_dir: Vector3). Явный контракт вместо
	# угадывания — иначе Vector3 улетал в параметр-Node и урон падал с ошибкой.
	if target.has_method("take_combat_hit"):
		target.call("take_combat_hit", amount, impulse, attacker)
	else:
		target.call("take_damage", amount, impulse)
	return amount

## Сервер: объявить смерть игрока (рэгдолл каждый клиент играет локально).
## Плюс отложенный респавн — раньше сервер рассылал только смерть, и игрок
## навсегда застывал трупом (баг юзера 29.11.26).
func notify_player_death(peer_id: int) -> void:
	if not NetRole.is_server():
		return
	player_died.emit(peer_id)
	_rpc_player_died.rpc(peer_id)
	await get_tree().create_timer(RESPAWN_DELAY_S).timeout
	_respawn_peer(peer_id)

func _respawn_peer(peer_id: int) -> void:
	if not NetRole.is_server():
		return
	var spawner = _spawner()
	if spawner == null or not spawner.has_method("respawn_peer"):
		return
	spawner.call("respawn_peer", peer_id)
	var point: Vector3 = spawner.call("respawn_point_for", peer_id)
	player_respawned.emit(peer_id, point)
	_rpc_respawn.rpc(peer_id, point)
	# HP после воскрешения — серверный authoritative канал (HUD без дыр).
	var player = spawner.call("get_player", peer_id)
	if player != null and is_instance_valid(player):
		_broadcast_hp_for(player)

@rpc("authority", "call_remote", "reliable")
func _rpc_respawn(peer_id: int, point: Vector3) -> void:
	var spawner = _spawner()
	if spawner != null and spawner.has_method("apply_net_respawn"):
		spawner.call("apply_net_respawn", peer_id, point)
	player_respawned.emit(peer_id, point)

func broadcast_respawn(peer_id: int, point: Vector3) -> void:
	if NetRole.is_server():
		_rpc_respawn.rpc(peer_id, point)

## Идентичность бойца для арбитра: на самом узле, ребёнком или на родителе
## (те же правила поиска, что в TargetSelector._identity_of).
func _identity_of(n: Node) -> CombatIdentity:
	if n == null:
		return null
	if n is CombatIdentity:
		return n as CombatIdentity
	var ident := n.get_node_or_null("CombatIdentity") as CombatIdentity
	if ident == null and n.get_parent() != null:
		ident = n.get_parent().get_node_or_null("CombatIdentity") as CombatIdentity
	return ident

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

	# Полное авторитетное исполнение: unlock-проверка по лоадауту, set_net_aim,
	# cast_skill, seq++, confirmed всем (см. server_cast).
	server_cast(caster, skill_id, aim_point, aim_dir)

## Сервер: авторитетное исполнение каста ЛЮБОГО игрока — запрос клиента через
## _rpc_cast_request и СВОЙ каст хоста напрямую из use_skill. Возвращает
## успех (нужно use_skill хоста). Клиенту каст не дублируем: предсказания
## нет, презентация приходит по confirmed.
func server_cast(caster: Node, skill_id: String, aim_point: Vector3,
		aim_dir: Vector3) -> bool:
	if not NetRole.is_server():
		return false
	if caster == null or not is_instance_valid(caster):
		return false
	if bool(caster.get("is_dying")):
		_reject_cast(caster, skill_id, "dying")
		return false
	# Античит: сервер проверяет изученность по синхронизированному лоадауту
	# (хост проверяется тем же кодом — его unlocked заполняет _ready).
	var unlocked = caster.get("unlocked_skills")
	if unlocked == null or not bool(unlocked.get(skill_id, false)):
		_reject_cast(caster, skill_id, "not_unlocked")
		return false
	var sc = caster.get_node_or_null("SpellCasterComponent")
	if sc == null or not sc.has_method("cast_skill"):
		return false
	# Прицел: у серверной копии НЕТ камеры — только сетевой (см. _aim_context).
	if sc.has_method("set_net_aim"):
		sc.set_net_aim(aim_point, aim_dir)
	var peer := _peer_of(caster)
	if peer == 0:
		peer = SERVER_PEER_ID
	# Лаг-компенсация (Фаза 3, ССОТ): пока сервер исполняет скилл УДАЛЁННОГО
	# кастера, цели-игроки отматываются туда, где их видел кастер (кольцо
	# 20 тиков, rewind = ping × tickrate). Эффекты с отложенным спавном
	# (await внутри apply) продолжают после end_rewind — их хит-тесты идут
	# по живым позициям (честнее догадки, отмечено в плане N3.1).
	var lag := get_node_or_null("/root/LagCompensation")
	var rewound: bool = lag != null and peer != SERVER_PEER_ID
	if rewound:
		lag.begin_rewind(peer)
	var ok := false
	if sc.has_method("cast_with_result"):
		ok = bool(sc.cast_with_result(skill_id))
	else:
		sc.cast_skill(skill_id)
		ok = true
	if rewound:
		lag.end_rewind()
	if not ok:
		_reject_cast(caster, skill_id, "cooldown")
		return false
	var seq := int(_cast_seq.get(peer, 0)) + 1
	_cast_seq[peer] = seq
	cast_executed.emit(peer, skill_id)
	# call_local: сервер получает своё же RPC и скипает (cast_skill уже
	# отыгран выше); клиенты играют полную презентацию (см. ниже).
	_rpc_cast_confirmed.rpc(peer, seq, skill_id, aim_point, aim_dir)
	return true

## ФИКС 3.6 (06-ответ): НИ ОДНОГО молчаливого отказа. Причина едет владельцу
## RPC-ом (call_local — отказ хосту своему тоже доходит) и показывается тостом.
func _reject_cast(caster: Node, skill_id: String, reason: String) -> void:
	var peer := _peer_of(caster)
	if peer == 0:
		peer = SERVER_PEER_ID
	_rpc_cast_rejected.rpc_id(peer, StringName(skill_id), StringName(reason))

@rpc("authority", "call_local", "reliable")
func _rpc_cast_rejected(skill_id: StringName, reason: StringName) -> void:
	var sid := String(skill_id)
	print("[NetCombat] каст отклонён: %s (%s)" % [sid, String(reason)])
	var spawner = _spawner()
	var caster = spawner.get_local_player() if spawner != null else null
	if caster == null or not is_instance_valid(caster):
		return
	var ab = caster.get_node_or_null("ActionBar")
	if ab != null and ab.has_method("show_toast"):
		match String(reason):
			"not_unlocked":
				ab.show_toast("Навык не изучен (сервер)")
			"cooldown":
				ab.show_toast("Перезарядка")
			"no_sp":
				ab.show_toast("Мало SP")
			"dying":
				ab.show_toast("Нельзя кастовать: вы мертвы")
			"spam_guard":
				ab.show_toast("Слишком часто")
			_:
				ab.show_toast("Каст отклонён: %s" % sid)

## ── Клиентская сторона ─────────────────────────────────────────────────────

## Подтверждённый каст: ПОЛНАЯ презентация на копии кастера БЕЗ урона
## (NetCombatAPI.visual_only). Приходит ВСЕМ, включая машину кастера:
## клиент не предсказывает, поэтому здесь его единственный отыгрыш. Раньше
## чужие фаерболы были невидимы: confirmed играл только анимацию, снаряды —
## никогда (репликации снарядов нет).
@rpc("authority", "call_local", "reliable")
func _rpc_cast_confirmed(caster_peer_id: int, seq: int, skill_id: String,
		aim_point: Vector3, aim_dir: Vector3) -> void:
	cast_confirmed.emit(caster_peer_id, skill_id)
	# Сервер свой полный cast_skill уже отыграл — не дублируем.
	if NetRole.is_server():
		return
	# Дедуп по seq: reliable-канал не дублирует, но гард от переигрывания
	# старых seq при переподключении того же peer_id.
	var last := int(_played_seq.get(caster_peer_id, 0))
	if seq <= last:
		return
	_played_seq[caster_peer_id] = seq
	var spawner = _spawner()
	if spawner == null:
		return
	var caster = spawner.get_player(caster_peer_id)
	if caster == null or not is_instance_valid(caster):
		return
	if bool(caster.get("is_dying")):
		return
	var sc = caster.get_node_or_null("SpellCasterComponent")
	if sc == null:
		return
	# Прицел кастера: у копий камер нет — только сетевой (один каст = один прицел).
	if sc.has_method("set_net_aim"):
		sc.set_net_aim(aim_point, aim_dir)
	sc.cast_skill(skill_id)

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

## ФИКС 3.5 (06-ответ): подписка на loadout_changed локального игрока.
## Раньше send_loadout уходил ОДИН раз при спавне (пустым списком), сервер
## не узнавал про пресеты и покупки — каждый каст клиента отклонялся.
var _bound_player: Node = null

func bind_local_player(player: Node) -> void:
	if _bound_player != null and is_instance_valid(_bound_player) \
			and _bound_player.loadout_changed.is_connected(_on_local_loadout_changed):
		_bound_player.loadout_changed.disconnect(_on_local_loadout_changed)
	_bound_player = player
	if player == null or not is_instance_valid(player):
		return
	if player.has_signal("loadout_changed") \
			and not player.loadout_changed.is_connected(_on_local_loadout_changed):
		player.loadout_changed.connect(_on_local_loadout_changed)

func _on_local_loadout_changed() -> void:
	send_loadout()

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
	# ФИКС 3.5 (06-ответ): сервер валидирует id по SkillDB (LoadoutValidator) —
	# клиент не протащит неизвестные/мусорные id.
	var keys = puppet.get("unlocked_skills")
	if keys == null:
		return
	unlocked_ids = LoadoutValidatorScript.validate(unlocked_ids, keys)
	_apply_loadout_to(puppet, unlocked_ids)
	_loadout_cache[sender] = unlocked_ids.duplicate()
	# В3 (ССОТ «24.11.26 Кооператив (сеть).md»): сервер фиксирует PlayerRecord
	# клиента ПОСЛЕ валидации лоадаута — геймплей читает его через
	# NetworkManager.get_player_record(sender), без «if offline» по коду.
	var nm := get_node_or_null("/root/NetworkManager")
	if nm != null:
		var rec := PlayerRecord.new()
		rec.capture_from(puppet, sender)
		nm.set_player_record(sender, rec)
		# В3 s2c_profile_updated: валидированный профиль едет клиентам —
		# их NetworkManager._records единый источник для UI/геймплея.
		_rpc_profile_updated.rpc(rec.to_dict())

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
	# В3: лоадаут долит после спавна — регистрируем PlayerRecord и тут.
	var nm2 := get_node_or_null("/root/NetworkManager")
	if nm2 != null:
		var rec2 := PlayerRecord.new()
		rec2.capture_from(puppet, peer_id)
		nm2.set_player_record(peer_id, rec2)
		_rpc_profile_updated.rpc(rec2.to_dict())

## В3 s2c_profile_updated: сервер разослал валидированный профиль —
## клиент кладёт его в свой реестр NetworkManager (сигнал profile_updated).
@rpc("authority", "call_remote", "reliable")
func _rpc_profile_updated(rec_dict: Dictionary) -> void:
	if NetRole.is_server():
		return  # сервер уже положил запись у себя (set_player_record выше)
	var nm := get_node_or_null("/root/NetworkManager")
	if nm == null:
		return
	nm.set_player_record(int(rec_dict.get("peer_id", 0)), PlayerRecord.from_dict(rec_dict))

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
	_cast_seq.erase(peer_id)
	_played_seq.erase(peer_id)
	_last_beat.erase(peer_id)
	_last_beat_ms.erase(peer_id)
	_beat_violations.erase(peer_id)

## ── Ритм-античит (Фаза 3, ССОТ) ────────────────────────────────────────────
## Честный клиент шлёт счётчик битов (RhythmConductor, bar×4+beat) на каждый
## засчитанный удар в Потоке. Сервер валидирует БЕЗ кросс-машинной синхронизации
## аудио-часов: монотонность (не убывает), прыжок ≤ BEAT_JUMP_MAX (нет спама
## вперёд), темп ≥ BEAT_MIN_INTERVAL_MS на бит (нельзя заявить 10 битов за
## 100 мс). beat_zero_tick (MatchManager, сетка сервера, в снапшоте) — якорь
## для будущего абсолютного окна, когда будет синхронизация аудио-часов.
const BEAT_MIN_INTERVAL_MS := 250  # 120 BPM честно = 500 мс/бит; кламп ×2
const BEAT_JUMP_MAX := 4

var _last_beat: Dictionary = {}       # peer → последний валидный бит
var _last_beat_ms: Dictionary = {}    # peer → мс последнего валидного бита
var _beat_violations: Dictionary = {} # peer → счётчик нарушений

## Клиент: отчёт бита из Потока Барда (сервер валидирует).
@rpc("any_peer", "call_remote", "reliable")
func report_beat(beat_index: int) -> void:
	if not NetRole.is_server():
		return
	var peer := multiplayer.get_remote_sender_id()
	var last := int(_last_beat.get(peer, 0))
	var last_ms := int(_last_beat_ms.get(peer, 0))
	var now := Time.get_ticks_msec()
	var claimed := int(beat_index) - last
	var ok := beat_index > last and claimed <= BEAT_JUMP_MAX
	if ok and last_ms > 0 and claimed > 0:
		var elapsed := now - last_ms
		if elapsed < claimed * BEAT_MIN_INTERVAL_MS:
			ok = false  # биты заявлены быстрее физически возможного темпа
	if ok:
		_last_beat[peer] = int(beat_index)
		_last_beat_ms[peer] = now
	else:
		_beat_violations[peer] = int(_beat_violations.get(peer, 0)) + 1
		print("[NetCombat] ритм-античит: пир %d заявил бит %d (последний %d) — нарушение №%d"
				% [peer, int(beat_index), last, _beat_violations[peer]])

## Телеметрия гейта N3: сколько ритм-нарушений накопил пир.
func get_beat_violations(peer_id: int) -> int:
	return int(_beat_violations.get(peer_id, 0))
