extends Node
## Сетевой спавн игроков (Фаза 1).
##
## Модель — ROSTER (список peer_id), а не per-peer RPC-спагетти:
##   * сервер — авторитет: держит список участников;
##   * после каждого изменения рассылает _rpc_set_roster всем;
##   * каждый пир сам создаёт ВСЕХ игроков, но local_control = true только
##     у своего (чужие — марионетки без камеры/HUD).
##
## Почему так: roster идемпотентен (повторный вызов ничего не ломает),
## переживает реконнект и не зависит от порядка прихода RPC.
##
## КРИТИЧНО: local_control ставится ДО add_child — иначе _ready() успеет
## создать камеру и перехватить мышь у настоящего локального игрока.

const PLAYER_SCENE := "res://Scenes/player.tscn"
## ФИКС 3.2 (06-ответ): стартовый набор навыков берём из статического реестра.
const SkillDBScript := preload("res://Logic/Skills/SkillDB.gd")
const SPAWN_GROUP := "net_spawned_players"
const BUILTIN_PLAYER_NAME := "Player"
## id хоста в ENet (он же единственный серверный пир).
const SERVER_PEER_ID := 1
## Свой peer_id, запомненный пока соединение живо. После разрыва
## get_unique_id() отдаёт 1 (серверный id), и «не я» превращается в «удалить
## себя» — клиент терял собственного персонажа при выходе хоста.
var _local_peer_id: int = 0

var _players: Dictionary = {}  # peer_id -> Node
var _roster: Array[int] = []
## Сцена, в которой roster применён последний раз. Смена сцены (меню → арена)
## убивает игроков вместе со старой сценой, а сетевых сигналов при этом нет —
## поэтому roster переприменяем сами (см. _process).
var _last_scene: Node = null


## Автолоад по пути, не по имени: прямая ссылка компилируется только при
## загруженном реестре автолоадов (check_parse грузит скрипты поодиночке).
func _net() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.root.get_node_or_null("NetworkManager")

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	var nm := _net()
	if nm == null:
		return
	nm.server_started.connect(_on_server_started)
	nm.joined_server.connect(_on_joined_server)
	nm.peer_joined.connect(_on_peer_joined)
	nm.peer_left.connect(_on_peer_left)
	nm.server_disconnected.connect(_on_server_disconnected)
	# ФИКС 4.4 (06-ответ): teardown сети — чистим марионеток и переспавниваем
	# оффлайн-персонажа, иначе после leave() лог засорялся «No multiplayer peer».
	nm.network_stopped.connect(_on_network_stopped)
	# Матч (PRP Фаза 2): команды/слоты читаем из MatchManager, при смене
	# режима/состава обновляем team_id в CombatIdentity уже заспавненных.
	var mm := get_node_or_null("/root/MatchManager")
	if mm != null:
		mm.connect("players_changed", _on_match_players_changed)

func _process(delta: float) -> void:
	# Смена сцены (MainMenu → CharacterSelect → MainArena): персонажи старой
	# сцены умерли вместе с ней, сигналов сети нет — roster применяем заново.
	# ТОЛЬКО в игровой 3D-сцене: в меню (Control) спавнить некуда, а в окне
	# смены сцены current_scene == null — спавн туда утёк бы в root и пережил
	# смену сцены (игрок оставался висеть вне арены).
	var tree := get_tree()
	if tree != null and tree.current_scene != _last_scene:
		_last_scene = tree.current_scene
		if not _roster.is_empty() and tree.current_scene is Node3D:
			_apply_roster(_roster)
	var nm := _net()

	if nm == null or not nm.is_networked():
		return
	# Пока сеть жива — помним, кто мы. После разрыва get_unique_id() уже
	# бесполезен (см. _local_peer_id).
	_local_peer_id = multiplayer.get_unique_id()
	# Движение (C-блок): 20 Гц снапшоты УДАЛЕНЫ — их заменил netfox
	# RollbackSynchronizer на каждом игроке (сервер-авторитет): ввод клиентов
	# идёт через NetInputProxy, состояние рассылает сервер, клиент
	# предсказывает своего. Никакой ручной пересылки состояний здесь нет.

## ── Публичное ──────────────────────────────────────────────────────────────

func get_player(peer_id: int) -> Node:
	var p = _players.get(peer_id)
	return p if is_instance_valid(p) else null

func get_all_players() -> Array:
	var out: Array = []
	for id in _players.keys():
		var p = _players[id]
		if is_instance_valid(p):
			out.append(p)
	return out

func get_local_player() -> Node:
	return get_player(_my_id())

## Кто «я». Пока соединение живо — get_unique_id(). После разрыва он отдаёт
## серверный id (1), и поиск «своего» персонажа промахивался: игрок жив, но
## get_local_player() возвращал null (ловилось гейтом репликации).
func _my_id() -> int:
	if _local_peer_id != 0:
		return _local_peer_id
	return multiplayer.get_unique_id()

func get_roster() -> Array[int]:
	return _roster.duplicate()

## ── Серверная часть ────────────────────────────────────────────────────────

func _on_server_started(_port: int) -> void:
	_local_peer_id = SERVER_PEER_ID
	_rebuild_roster()

func _on_peer_joined(peer_id: int) -> void:
	if not NetRole.is_server():
		return
	print("[Spawner] пир %d вошёл — обновляю roster" % peer_id)
	_rebuild_roster()

func _on_peer_left(peer_id: int) -> void:
	if not NetRole.is_server():
		# На клиенте roster обновит сервер.
		_despawn(peer_id)
		return
	print("[Spawner] пир %d вышел — обновляю roster" % peer_id)
	_rebuild_roster()

## Сервер: собрать список участников и разослать всем (включая себя).
func _rebuild_roster() -> void:
	if not NetRole.is_server():
		return
	var ids: Array[int] = [1]
	for id in multiplayer.get_peers():
		ids.append(id)
	ids.sort()
	_roster = ids
	_apply_roster(ids)
	_rpc_set_roster.rpc(ids)

## ── Клиентская часть ───────────────────────────────────────────────────────

func _on_joined_server(my_id: int) -> void:
	# Клиент ничего не создаёт сам: ждёт roster от сервера.
	_local_peer_id = my_id
	print("[Spawner] подключились, ждём roster от сервера")

func _on_server_disconnected() -> void:
	# Сервер ушёл — чистим марионеток, локальный остаётся играть один.
	# ВАЖНО: identity берём ДО сброса пира. NetworkManager обнуляет
	# multiplayer_peer в этом же сигнале, после чего get_unique_id() отдаёт 1
	# (серверный id), и «не я» превращалось в «удалить себя»: клиент терял
	# собственного персонажа при выходе хоста.
	var my_id := _local_peer_id
	if my_id == 0:
		my_id = multiplayer.get_unique_id()
	for id in _players.keys():
		if int(id) != my_id:
			_despawn(id)
	_roster.clear()

@rpc("authority", "call_remote", "reliable")
func _rpc_set_roster(ids: Array) -> void:
	var typed: Array[int] = []
	for i in ids:
		typed.append(int(i))
	_roster = typed
	_apply_roster(typed)

## ── Создание/удаление ──────────────────────────────────────────────────────

func _apply_roster(ids: Array[int]) -> void:
	# Встроенный в арену Player не нужен никому: игроков создаём мы.
	# Убираем ОДИН раз за применение roster (иначе на каждого пира — лишний вызов).
	_remove_builtin_player(get_tree())
	# 1. Убрать тех, кого больше нет в roster.
	for id in _players.keys():
		if not ids.has(id):
			_despawn(id)
	# 2. Создать недостающих.
	var slot := 0
	for id in ids:
		_spawn_for_peer(id, slot)
		slot += 1

func _spawn_for_peer(peer_id: int, slot: int) -> void:
	if _players.has(peer_id) and is_instance_valid(_players[peer_id]):
		return
	var tree := get_tree()
	if tree == null:
		return
	# В обычной игре персонажей кладём в текущую сцену. В -s-прогонах
	# (гейты) current_scene == null — тогда корень дерева: иначе спавн
	# молча не работает и гейт не может проверить роли.
	var host: Node = tree.current_scene if tree.current_scene != null else tree.root
	if host == null:
		return
	# Меню (MainMenu/CharacterSelect) — Control-сцена, не игровая: персонажей
	# туда не кладём. В -s-прогонах current_scene == null → host = root, гейты
	# продолжают работать.
	if tree.current_scene != null and not (tree.current_scene is Node3D):
		return

	var scene := load(PLAYER_SCENE) as PackedScene
	if scene == null:
		push_error("[Spawner] не загрузился %s" % PLAYER_SCENE)
		return

	var player: Node = scene.instantiate()
	player.name = "Player_%d" % peer_id
	# Флаг ДО add_child (см. шапку).
	player.set("local_control", peer_id == multiplayer.get_unique_id())
	if player.has_method("set_net_peer_id"):
		player.set_net_peer_id(peer_id)

	host.add_child(player)
	var mode: int = MatchTypes.GameMode.OPEN_WORLD
	# Команда/слот — из матча: всегда одно кольцо r=4, все игроки ALPHA.
	# Матч-менеджер не знает пира (гонка RPC) — видимый фолбэк слота, не тихий.
	var mm := get_node_or_null("/root/MatchManager")
	var team: int = MatchTypes.TeamId.TEAM_ALPHA
	var slot_mm := slot
	if mm != null:
		team = int(mm.call("get_team_of", peer_id))
		var s := int(mm.call("get_slot_of", peer_id))
		if s < 0:
			push_warning("[Spawner] MatchManager не знает пира %d — фолбэк слота %d" % [peer_id, slot])
		else:
			slot_mm = s
	var offset := MatchTypes.spawn_offsets(mode, team, slot_mm)
	player.global_position = Vector3(0, 1, 0) + offset
	# Идентичность бойца (SPEC §4.2): команда из матча — арбитр CombatRules
	# различает своих/чужих в PvP. entity_id = 0 (выдача id — отдельная система).
	if player.get_node_or_null("CombatIdentity") == null:
		var ident := CombatIdentity.new()
		ident.name = "CombatIdentity"
		ident.team_id = team
		ident.peer_id = peer_id
		player.add_child(ident)
	player.add_to_group(SPAWN_GROUP)
	_players[peer_id] = player
	print("[Spawner] пир %d → %s (%s)" % [peer_id, player.name,
			"локальный" if peer_id == multiplayer.get_unique_id() else "марионетка"])
	# Боевка: сервер должен знать, какие скиллы открыты у клиента, иначе его
	# касты отклоняются как «не изучен» (копия персонажа — свежий player.tscn).
	if NetRole.is_server():
		var nc = get_node_or_null("/root/NetCombat")
		if nc != null and nc.has_method("on_puppet_spawned"):
			nc.on_puppet_spawned(peer_id)
	elif peer_id == multiplayer.get_unique_id():
		# ФИКС 3.2 (06-ответ): свежий игрок НИКОГДА не спавнится пустым.
		# _ready уже восстановил PlayerSession, если та жива (персист между
		# картами); если сессия пуста (новый процесс) — дефолт-пресет или
		# стартовый набор SkillDB.
		_ensure_local_loadout(player)
		var nc2 = get_node_or_null("/root/NetCombat")
		if nc2 != null:
			# ФИКС 3.5 (06-ответ): NetCombat подписывается на loadout_changed —
			# любое изменение лоадаута (пресет/покупка) немедленно уезжает серверу.
			if nc2.has_method("bind_local_player"):
				nc2.call("bind_local_player", player)
			if nc2.has_method("send_loadout"):
				# Кадр задержки: _ready() персонажа ещё заполняет unlocked_skills.
				nc2.call_deferred("send_loadout")

func _despawn(peer_id: int) -> void:
	var p = _players.get(peer_id)
	if p != null and is_instance_valid(p):
		p.queue_free()
	_players.erase(peer_id)
	var nc = get_node_or_null("/root/NetCombat")
	if nc != null and nc.has_method("forget_peer"):
		nc.forget_peer(peer_id)

## ФИКС 3.2 (06-ответ спеца): локальный игрок в сети не должен быть пустым.
## PlayerSession пуста (новый процесс) → автозагрузка первого пресета из
## user://skill_presets.json; файла нет → стартовый набор SkillDB + слоты
## ActionBar. Вызывается ПОСЛЕ _ready игрока (restore сессии уже случился),
## ДО send_loadout. В оффлайне не вызывается — поведение одиночки прежнее.
func _ensure_local_loadout(player: Node) -> void:
	var session = get_node_or_null("/root/PlayerSession")
	if session != null and bool(session.get("has_state")):
		return  # персист между картами — восстановление уже случилось в _ready
	var f := FileAccess.open("user://skill_presets.json", FileAccess.READ)
	if f != null:
		var data = JSON.parse_string(f.get_as_text())
		f.close()
		if data is Array and not (data as Array).is_empty():
			var preset: Dictionary = data[0]
			for sid in preset.get("skills", []):
				var key := String(sid)
				if player.unlocked_skills.has(key):
					player.unlocked_skills[key] = true
			player.skill_points = int(preset.get("sp", player.skill_points))
			var bar: Array = preset.get("bar", [])
			var ab = player.get_node_or_null("ActionBar")
			if ab != null:
				for i in ab.slots.size():
					var sid: String = bar[i] if i < bar.size() else ""
					ab.slots[i].set_skill(str(sid))
			if player.has_method("update_hud"):
				player.update_hud()
			print("[Spawner] лоадаут восстановлен из дефолт-пресета")
			return
	# Пресетов нет — базовый стартовый набор (игрок НИКОГДА не пустой).
	for sid in SkillDBScript.STARTER_SKILLS:
		if player.unlocked_skills.has(sid):
			player.unlocked_skills[sid] = true
	var ab2 = player.get_node_or_null("ActionBar")
	if ab2 != null:
		var i := 0
		for sid in SkillDBScript.STARTER_BAR:
			if i < ab2.slots.size():
				ab2.slots[i].set_skill(String(sid))
			i += 1
	if player.has_method("update_hud"):
		player.update_hud()
	print("[Spawner] применён стартовый набор навыков (%d)" % SkillDBScript.STARTER_SKILLS.size())

## Место воскрешения игрока: сервер держит актуальную точку спавна из матча,
## клиент получает её RPC-ом (своя сцена у каждого пира, change_scene тут не годится).
func respawn_point_for(peer_id: int) -> Vector3:
	var offset := Vector3.ZERO
	var mm := get_node_or_null("/root/MatchManager")
	if mm != null:
		var slot := int(mm.call("get_slot_of", peer_id))
		if slot >= 0:
			offset = MatchTypes.spawn_offsets(MatchTypes.GameMode.OPEN_WORLD,
					MatchTypes.TeamId.TEAM_ALPHA, slot)
	return Vector3(0, 1, 0) + offset

## Сервер: поднять игрока после смерти (HP/визуал/позиция), затем разослать
## всем клиентам respawn-событие. Вызывается из NetCombat по таймеру.
func respawn_peer(peer_id: int) -> void:
	if not NetRole.is_server():
		return
	var player := get_player(peer_id)
	if player == null or not is_instance_valid(player):
		return
	var point := respawn_point_for(peer_id)
	_respawn_player_node(player, point)
	var nc := get_node_or_null("/root/NetCombat")
	if nc != null and nc.has_method("broadcast_respawn"):
		nc.call("broadcast_respawn", peer_id, point)

func _respawn_player_node(player: Node, point: Vector3) -> void:
	if player.has_method("respawn"):
		player.call("respawn")
	# 29.11.26 (07-ответ спеца, решение 9): респавн сбрасывает PvP-флаг —
	# возрождённый игрок не должен «донашивать» grace и получать урон на
	# спавне. clear_flag идемпотентен и безопасен на клиенте (флаг там же).
	var pz := get_node_or_null("/root/PvpZones")
	if pz != null and pz.has_method("clear_flag"):
		var pid: Variant = player.get("net_peer_id")
		if pid != null:
			pz.call("clear_flag", int(pid))
	# Позицию пишем ДВАжды: physics-интерполяция и netfox-ролбэк на сервере
	# могут перезаписать её в следующем тике — отложенный повтор страхует.
	(player as Node3D).global_position = point
	call_deferred("_defer_respawn_position", player, point)
	var rag := player.get_node_or_null("Ragdoll")
	if rag != null and rag.has_method("clear"):
		rag.call("clear")
	elif rag != null and rag.has_method("deactivate"):
		rag.call("deactivate")
	var wrapper = player.get("graphics_wrapper")
	if wrapper is Node3D:
		(wrapper as Node3D).show()
	var col = player.get_node_or_null("CollisionShape3D")
	if col is CollisionShape3D:
		col.set_deferred("disabled", false)

func _defer_respawn_position(player: Node, point: Vector3) -> void:
	if is_instance_valid(player):
		(player as Node3D).global_position = point

## Клиент: применить серверный респавн к своей копии (у марионеток тоже
## надо снять труп/вернуть коллайдер — иначе чужой игрок остаётся мёртвым).
func apply_net_respawn(peer_id: int, point: Vector3) -> void:
	var player := get_player(peer_id)
	if player == null or not is_instance_valid(player):
		return
	_respawn_player_node(player, point)
	#peer_id серверный (ENet) — у клиента свой игрок лежит под local_peer_id,
	#а не под peer_id (это чужой id пира в оффлайн-спавнере). Страховка:
	#воскрешаем ВСЕХ игроков с is_dying — локального в том числе.
	var local := get_local_player()
	if local != null and local != player and is_instance_valid(local) \
			and bool(local.get("is_dying")):
		_respawn_player_node(local, point)

## ФИКС 4.4 (06-ответ): полный teardown при выходе из сети (leave() хоста).
## Сетевые игроки удаляются (вместе с их RollbackSynchronizer/TickInterpolator),
## спавнится чистый оффлайн-Player — PlayerBuilder при is_offline rollback-
## обвязку не ставит. Иначе узлы с rollback ссылались на мёртвый пир:
## «No multiplayer peer is assigned» в логе.
func _on_network_stopped() -> void:
	for id in _players.keys().duplicate():
		_despawn(id)
	_roster.clear()
	_local_peer_id = 0
	_respawn_offline_player()

## Переспавн встроенного оффлайн-персонажа (ФИКС 4.4): чистый player.tscn,
## local_control = true (дефолт), без сетевой обвязки.
func _respawn_offline_player() -> void:
	var tree := get_tree()
	if tree == null:
		return
	var host: Node = tree.current_scene if tree.current_scene != null else tree.root
	if host == null:
		return
	# Меню (Control-сцена) — не игровая сцена: оффлайн-персонажа туда не кладём.
	if tree.current_scene != null and not (tree.current_scene is Node3D):
		return
	var scene := load(PLAYER_SCENE) as PackedScene
	if scene == null:
		return
	var player: Node = scene.instantiate()
	player.name = BUILTIN_PLAYER_NAME
	host.add_child(player)
	player.global_position = Vector3(0, 1, 0)
	print("[Spawner] оффлайн-персонаж пересоздан после выхода из сети")

## Встроенный в арену Player (из .tscn) в сети не нужен: игроков создаёт
## спавнер. Иначе на арене окажется лишний неуправляемый персонаж.
func _remove_builtin_player(tree: SceneTree) -> void:
	var scene: Node = tree.current_scene if tree.current_scene != null else tree.root
	if scene == null:
		return
	var builtin := scene.get_node_or_null(BUILTIN_PLAYER_NAME)
	if builtin != null:
		print("[Spawner] убираю встроенного Player из сцены (сетевая игра)")
		# ФИКС 3.1 (06-ответ): сессию снимаем ДО queue_free. Удаление отложено
		# до конца кадра и случится РАНЬШЕ _ready спавненых игроков: без
		# capture они бы восстановили ПУСТОЕ состояние — сетевые персонажи
		# рождались без навыков и с пустым ActionBar («скиллы не работают»).
		# Автолоад по пути, не по имени (check_parse грузит скрипты поодиночке).
		var session := get_node_or_null("/root/PlayerSession")
		if session != null:
			session.capture(builtin)
		builtin.queue_free()

## Один общий сервер: все игроки в одной команде (PvP решает зона).
func _team_of(_peer_id: int) -> int:
	return MatchTypes.TeamId.TEAM_ALPHA

## Смена состава матча: синхронизируем team_id в идентичностях уже заспавненных
## игроков (иначе арбитр бьёт по старым командам до респавна).
func _on_match_players_changed() -> void:
	var mm := get_node_or_null("/root/MatchManager")
	if mm == null:
		return
	for id in _players.keys():
		var p = _players[id]
		if not is_instance_valid(p):
			continue
		var ident := p.get_node_or_null("CombatIdentity") as CombatIdentity
		if ident != null:
			ident.team_id = int(mm.call("get_team_of", int(id)))
