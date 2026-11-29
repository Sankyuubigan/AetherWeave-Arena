extends Node
## EnemyNetSync (Фаза 4, ССОТ «24.11.26 Кооператив (сеть).md»): сетевые враги.
## Сервер симулирует мобов (спавн server-only в HellArena._add_entities) и
## раз в 20 Гц шлёт КОМПАКТНЫЙ батч всех мобов (NetSnapshotCodec, ~200 Б на
## 13 мобов). Клиенты рисуют EnemyPuppet-марионетки с буфером 2 снапшота —
## без физики и ИИ. ИИ/NavigationAgent3D остаются только на сервере.
##
## Реестр: сервер раздаёт id (u16 с 1) по имени узла моба; новые имена едут
## reliable-спавном ([id, skin_type, name]), позиции — unreliable_ordered
## батчами (устаревший пакет не доехал — следующий свежее, не догоняем).
##
## Автолоады в check_parse по имени не резолвятся — только /root-пути.

const SNAPSHOT_INTERVAL := 0.05  # 20 Гц (ССОТ «батч 20Гц»)
const SKIN_MELEE := 0
const SKIN_RANGED := 1
const SKIN_ELITE := 2
const SKIN_FALLBACK := 3

var _timer: Timer = null
var _next_id := 1
var _id_of_name: Dictionary = {}   # сервер: имя моба → u16 id
var _puppets: Dictionary = {}      # клиент: id → EnemyPuppet
var _sent_log: Array = []          # [msec, bytes] — окно 1 c для гейта
var _server_batch := 0             # телеметрия: сколько батчей отправлено
var _recv_log: Array = []          # клиент: [msec, bytes] — окно 1 c
var batches_recv := 0              # клиент: всего батчей принято
var batches_got := 0               # клиент: RPC исполнен (до decode)

func _ready() -> void:
	var nm := get_node_or_null("/root/NetworkManager")
	if nm != null and not nm.network_stopped.is_connected(_clear_all):
		nm.network_stopped.connect(_clear_all)
	_timer = Timer.new()
	_timer.wait_time = SNAPSHOT_INTERVAL
	_timer.timeout.connect(_on_snapshot_tick)
	add_child(_timer)
	_timer.start()

## ── Сервер: сбор и рассылка ────────────────────────────────────────────────

func _on_snapshot_tick() -> void:
	if not NetRole.is_server() or NetRole.is_offline():
		return
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	var enemies := tree.get_nodes_in_group("net_enemies")
	var spawns: Array = []
	var entries: Array = []
	for e in enemies:
		if e == null or not is_instance_valid(e) or not (e is Node3D):
			continue
		var ename := String(e.name)
		var id := int(_id_of_name.get(ename, 0))
		if id == 0:
			id = _next_id
			_next_id += 1
			_id_of_name[ename] = id
			spawns.append([id, _skin_type_of(ename), ename])
		var hp_frac := 1.0
		var hp_max = e.get("max_health")
		var hp_cur = e.get("current_health")
		if hp_max != null and hp_cur != null and float(hp_max) > 0.0:
			hp_frac = clampf(float(hp_cur) / float(hp_max), 0.0, 1.0)
		var flags := 1 if bool(e.get("is_dead")) else 0
		entries.append([id, (e as Node3D).global_position,
				(e as Node3D).rotation.y, hp_frac, flags])
	if not spawns.is_empty():
		_rpc_spawns.rpc(spawns)
	if not entries.is_empty():
		var bytes := NetSnapshotCodec.encode_batch(_server_batch, entries)
		_log_bytes(bytes.size())
		_server_batch += 1
		_rpc_batch.rpc(bytes)

## Тип скина по имени (имена задаёт HellArena._add_entities: Melee_/Ranged_/EliteBot_).
func _skin_type_of(ename: String) -> int:
	if ename.begins_with("Melee_"):
		return SKIN_MELEE
	if ename.begins_with("Ranged_"):
		return SKIN_RANGED
	if ename.begins_with("EliteBot_"):
		return SKIN_ELITE
	return SKIN_FALLBACK

## Телеметрия гейта N4: байт/с за скользящее окно 1 c.
func get_bytes_per_sec() -> int:
	var now := Time.get_ticks_msec()
	while not _sent_log.is_empty() and now - int(_sent_log[0][0]) > 1000:
		_sent_log.pop_front()
	var total := 0
	for rec in _sent_log:
		total += int(rec[1])
	return total

## Телеметрия КЛИЕНТА: принятых байт/с (окно 1 c) + скорость батчей/с.
func get_recv_bytes_per_sec() -> int:
	var now := Time.get_ticks_msec()
	while not _recv_log.is_empty() and now - int(_recv_log[0][0]) > 1000:
		_recv_log.pop_front()
	var total := 0
	for rec in _recv_log:
		total += int(rec[1])
	return total

func _log_bytes(n: int) -> void:
	_sent_log.append([Time.get_ticks_msec(), n])

## ── Клиент: приём ──────────────────────────────────────────────────────────

@rpc("authority", "call_remote", "reliable")
func _rpc_spawns(spawns: Array) -> void:
	if NetRole.is_server() or NetRole.is_offline():
		return
	var parent := _parent_node()
	for s in spawns:
		var id := int(s[0])
		if _puppets.has(id):
			continue
		var p := EnemyPuppet.new(int(s[1]))
		p.name = "EnemyPuppet_%d" % id
		parent.add_child(p)
		_puppets[id] = p

# Позиции — unreliable_ordered: устаревший пакет не доехал — следующий свежее.
# (История: «0 приёмов» оказался гардом декодера count*15 при факте 12 Б/entry —
# RPC долетал всегда; после фикса кодека unreliable_ordered доставляет.)
@rpc("authority", "call_remote", "unreliable_ordered")
func _rpc_batch(data: PackedByteArray) -> void:
	if NetRole.is_server() or NetRole.is_offline():
		return
	batches_got += 1
	var batch := NetSnapshotCodec.decode_batch(data)
	if batch.is_empty():
		return  # битый/короткий unreliable-пакет — ждём следующий
	batches_recv += 1
	_recv_log.append([Time.get_ticks_msec(), data.size()])
	var now := Time.get_ticks_msec()
	for e in batch["entries"]:
		var id := int(e[0])
		var p: EnemyPuppet = _puppets.get(id)
		if p == null or not is_instance_valid(p):
			continue  # спавн-пакет ещё не доехал (reliable догонит)
		p.push_sample(now, e[1], float(e[2]), int(e[4]))

## Парент пуппетов: current_scene, в -s-пробах — root (паттерн ProjectileManager).
func _parent_node() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.current_scene if tree.current_scene != null else tree.root

func _clear_all() -> void:
	_id_of_name.clear()
	_next_id = 1
	for id in _puppets.keys():
		var p: EnemyPuppet = _puppets[id]
		if p != null and is_instance_valid(p):
			p.queue_free()
	_puppets.clear()
	_sent_log.clear()
	_recv_log.clear()
	batches_recv = 0

## Телеметрия гейта N4: пуппетов на клиенте.
func puppet_count() -> int:
	return _puppets.size()
