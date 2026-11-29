extends Node
## Лаг-компенсация хитрега (Фаза 3, ССОТ спеца «24.11.26 Кооператив (сеть).md»).
## Сервер в сети пишет позиции всех игроков в кольцо на 20 тиков; при исполнении
## скилла УДАЛЁННОГО кастера цели отматываются туда, где их видел кастер
## (rewind_ticks = ceil(ping × tickrate), кламп 1..20). Оффлайн-процесс буфер
## не ведёт и откатов не делает — сингл работает как раньше.
##
## Потребители:
##   NetCombat.server_cast — begin_rewind(peer)/end_rewind() вокруг cast_skill;
##   SpellCasterComponent._validate_target — rewound_position() для дистанции;
##   Logic/Skills/AoeDamageEffect.apply — суперсет-хит по rewound-позициям.
##
## Автолоады в check_parse не резолвятся по имени — только через /root-пути.

## Глубина буфера: 20 тиков × 33 мс ≈ 660 мс истории — выше любого честного пинга.
const BUFFER_TICKS := 20
const TICKRATE_FALLBACK := 30

var _history: Dictionary = {}  # instance_id -> {"ticks": Array[int], "pos": Array[Vector3]}
var _active_ticks := 0         # откат текущего каста (0 = откат не активен)
var _rewind_map: Dictionary = {}  # instance_id -> Vector3 «как видел кастер»
var rewinds_done := 0          # телеметрия пробы N3-гейта
var last_rewind_peer := 0
var last_rewind_ticks := 0

func _ready() -> void:
	var nt := get_node_or_null("/root/NetworkTime")
	if nt != null and not nt.after_tick_loop.is_connected(_record_tick):
		nt.after_tick_loop.connect(_record_tick)
	var nm := get_node_or_null("/root/NetworkManager")
	if nm != null and not nm.network_stopped.is_connected(_on_network_stopped):
		nm.network_stopped.connect(_on_network_stopped)

func _exit_tree() -> void:
	var nt := get_node_or_null("/root/NetworkTime")
	if nt != null and nt.after_tick_loop.is_connected(_record_tick):
		nt.after_tick_loop.disconnect(_record_tick)
	_history.clear()
	_rewind_map.clear()
	_active_ticks = 0

## ── Запись истории (сервер, только сеть) ───────────────────────────────────

func _record_tick() -> void:
	if not _server_online():
		return
	var tree := get_tree()
	if tree == null:
		return
	var tick := _current_tick()
	for p in tree.get_nodes_in_group("players"):
		var n3 := p as Node3D
		if n3 == null or not is_instance_valid(n3):
			continue
		var key := n3.get_instance_id()
		var rec: Dictionary = _history.get(key, {})
		if rec.is_empty():
			rec = {"ticks": [], "pos": []}
			_history[key] = rec
		rec["ticks"].append(tick)
		rec["pos"].append(n3.global_position)
		while int(rec["ticks"].size()) > BUFFER_TICKS:
			rec["ticks"].pop_front()
			rec["pos"].pop_front()

## ── Откат на время каста удалённого игрока ─────────────────────────────────

## Вызывается сервером ПЕРЕД исполнением скилла удалённого кастера: строит
## карту «инстанс-ид → позиция, которую кастер видел» из буфера.
func begin_rewind(caster_peer: int) -> void:
	_rewind_map.clear()
	_active_ticks = 0
	if not _server_online():
		return
	var ping_ms := 0
	var nm := get_node_or_null("/root/NetworkManager")
	if nm != null and nm.has_method("get_peer_ping"):
		ping_ms = int(nm.get_peer_ping(caster_peer))
	if ping_ms <= 0:
		return  # пинг не измерен — живые позиции честнее догадки
	var nt := get_node_or_null("/root/NetworkTime")
	var tickrate := TICKRATE_FALLBACK
	if nt != null:
		tickrate = int(nt.get("tickrate"))
	var ticks := ceili(float(ping_ms) / 1000.0 * float(tickrate))
	_active_ticks = clampi(ticks, 1, BUFFER_TICKS)
	var tick_now := _current_tick()
	var target_tick := tick_now - _active_ticks
	var tree := get_tree()
	if tree == null:
		_active_ticks = 0
		return
	for p in tree.get_nodes_in_group("players"):
		var n3 := p as Node3D
		if n3 == null or not is_instance_valid(n3):
			continue
		var rec: Dictionary = _history.get(n3.get_instance_id(), {})
		if rec.is_empty():
			continue
		var best_i := -1
		var best_d := 2147483647
		var ticks_arr: Array = rec["ticks"]
		for i in ticks_arr.size():
			var d: int = absi(int(ticks_arr[i]) - target_tick)
			if d < best_d:
				best_d = d
				best_i = i
		if best_i >= 0:
			_rewind_map[n3.get_instance_id()] = rec["pos"][best_i]
	rewinds_done += 1
	last_rewind_peer = caster_peer
	last_rewind_ticks = _active_ticks

func end_rewind() -> void:
	_active_ticks = 0
	_rewind_map.clear()

## Позиция узла «как её видел кастер». Вне активного отката (или узел не
## tracked) — живая позиция, поведение как раньше.
func rewound_position(node: Node3D) -> Vector3:
	if node == null:
		return Vector3.ZERO
	if _active_ticks > 0:
		var v: Variant = _rewind_map.get(node.get_instance_id())
		if v != null:
			return v
	return node.global_position

## ── Телеметрия для гейта N3 ────────────────────────────────────────────────

## Сколько записей истории у узла (0 = узел не tracked).
func history_size(node: Node3D) -> int:
	if node == null:
		return 0
	var rec: Dictionary = _history.get(node.get_instance_id(), {})
	return int(rec.get("ticks", []).size())

## Самая старая записанная позиция узла (Vector3.ZERO, если нет истории).
func oldest_position(node: Node3D) -> Vector3:
	if node == null:
		return Vector3.ZERO
	var rec: Dictionary = _history.get(node.get_instance_id(), {})
	var pos: Array = rec.get("pos", [])
	return pos[0] if not pos.is_empty() else Vector3.ZERO

## ── Внутреннее ─────────────────────────────────────────────────────────────

func _server_online() -> bool:
	return (not NetRole.is_offline()) and NetRole.is_server()

func _current_tick() -> int:
	var nt := get_node_or_null("/root/NetworkTime")
	if nt == null:
		return 0
	return int(nt.get("tick"))

func _on_network_stopped() -> void:
	_history.clear()
	_rewind_map.clear()
	_active_ticks = 0
