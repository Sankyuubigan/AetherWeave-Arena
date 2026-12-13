extends CanvasLayer
## Меню сети (Фаза 1): хост / подключение по IP, статус, пинг.
##
## UI-правила (docs/ui_input_rules.md): окно держит is_open, при открытии
## мышь VISIBLE, при закрытии CAPTURED. Флаг добавлен в
## PlayerController._gui_blocks_capture(). Клавиша — F3 через _unhandled_input.
##
## Процедурная сборка: .tscn руками не правим (правило проекта).

signal closed()

const W := 460
## Главное меню — тот же путь, что у кнопки «В меню» на экране выбора
## персонажа (CharacterSelect._on_back_pressed, MAIN_MENU там же).
const MAIN_MENU := "res://Scenes/MainMenu.tscn"

var is_open := false
var _panel: PanelContainer
var _status: Label
var _ip_edit: LineEdit
var _port_edit: LineEdit
var _host_btn: Button
var _join_btn: Button
var _leave_btn: Button
## Транспорт (PRP Шаг 6.3): переключатель «IP / Steam» + поле lobby_id
## вместо адреса в Steam-режиме. Процедурно, без .tscn.
var _transport_option: OptionButton
var _ip_lbl: Label
var _port_lbl: Label
var _lobby_lbl: Label
var _lobby_edit: LineEdit

## Дуэли (Фаза 3): выбор пира + «Вызвать», входящий оффер — принять/отклонить.
var _duel_target: OptionButton
var _duel_btn: Button
var _duel_offer_row: HBoxContainer
var _duel_offer_lbl: Label

## Автолоад достаём по пути: прямая ссылка на имя компилируется только при
## загруженном реестре автолоадов (check_parse грузит скрипты по одному).
func _net() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.root.get_node_or_null("NetworkManager")

func _ready() -> void:
	layer = 20
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build()
	panel_hide()
	var nm := _net()
	if nm != null:
		nm.server_started.connect(func(_p): _refresh())
		nm.joined_server.connect(func(_id): _refresh())
		nm.connection_failed.connect(func(): _refresh(); _set_status("Не удалось подключиться", Color(1, 0.4, 0.4)))
		nm.server_disconnected.connect(func(): _refresh(); _set_status("Сервер закрыл соединение", Color(1, 0.4, 0.4)))
		nm.peer_joined.connect(func(id): _refresh_duel_targets(); _set_status("Подключился игрок %d" % id, Color(0.6, 1, 0.6)))
		nm.peer_left.connect(func(id): _refresh_duel_targets(); _set_status("Отключился игрок %d" % id, Color(1, 0.8, 0.4)))
	var dm := _duel()
	if dm != null:
		dm.duel_offer_received.connect(_on_duel_offer)
		dm.duel_started.connect(_on_duel_started)
		dm.duel_ended.connect(_on_duel_ended)

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_F3:
			toggle()
			get_viewport().set_input_as_handled()

func _process(_delta: float) -> void:
	# Страховка (правило §4 ui_input_rules): пока моё окно открыто — мышь VISIBLE.
	if is_open and Input.get_mouse_mode() != Input.MOUSE_MODE_VISIBLE:
		Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	if is_open:
		_update_ping()

func toggle() -> void:
	if is_open:
		close()
	else:
		open()

func open() -> void:
	is_open = true
	_panel.show()
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	_refresh()

func close() -> void:
	is_open = false
	_panel.hide()
	# Правило §1: закрытие UI возвращает захват в игру.
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	closed.emit()

func panel_hide() -> void:
	_panel.hide()
	is_open = false

## ── Сборка UI ──────────────────────────────────────────────────────────────

func _build() -> void:
	_panel = PanelContainer.new()
	_panel.name = "NetMenuPanel"
	_panel.set_anchors_preset(Control.PRESET_CENTER)
	_panel.custom_minimum_size = Vector2(W, 0)
	_panel.offset_left = -W / 2.0
	_panel.offset_right = W / 2.0
	_panel.offset_top = -180
	_panel.offset_bottom = 180
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_panel)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 18)
	margin.add_theme_constant_override("margin_right", 18)
	margin.add_theme_constant_override("margin_top", 14)
	margin.add_theme_constant_override("margin_bottom", 14)
	_panel.add_child(margin)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	margin.add_child(box)

	var title := Label.new()
	title.text = "СЕТЕВАЯ ИГРА  (F3 — закрыть)"
	title.add_theme_font_size_override("font_size", 18)
	box.add_child(title)

	# ── Транспорт: IP / Steam (PRP Шаг 6.3) ──
	var t_row := HBoxContainer.new()
	t_row.add_theme_constant_override("separation", 8)
	box.add_child(t_row)

	var t_lbl := Label.new()
	t_lbl.text = "Транспорт:"
	t_row.add_child(t_lbl)

	_transport_option = OptionButton.new()
	_transport_option.add_item("IP (ENet)", 0)
	_transport_option.add_item("Steam", 1)
	_transport_option.custom_minimum_size = Vector2(150, 32)
	_transport_option.item_selected.connect(_on_transport_selected)
	t_row.add_child(_transport_option)

	# ── Хост ──
	var host_row := HBoxContainer.new()
	host_row.add_theme_constant_override("separation", 8)
	box.add_child(host_row)

	_host_btn = Button.new()
	_host_btn.text = "Создать игру (хост)"
	_host_btn.custom_minimum_size = Vector2(200, 32)
	_host_btn.pressed.connect(_on_host_pressed)
	host_row.add_child(_host_btn)

	_port_lbl = Label.new()
	_port_lbl.text = "Порт:"
	host_row.add_child(_port_lbl)

	_port_edit = LineEdit.new()
	_port_edit.text = "7777"
	_port_edit.custom_minimum_size = Vector2(80, 32)
	host_row.add_child(_port_edit)

	# ── Один общий сервер ──
	# Режимов нет: PvP включается пространством (арена на севере карты).
	var mode_row := HBoxContainer.new()
	mode_row.add_theme_constant_override("separation", 8)
	box.add_child(mode_row)

	var mode_lbl := Label.new()
	mode_lbl.text = "Режим: один общий сервер · PvP — в арене на севере"
	mode_row.add_child(mode_lbl)

	box.add_child(HSeparator.new())

	# ── Подключение ──
	var join_row := HBoxContainer.new()
	join_row.add_theme_constant_override("separation", 8)
	box.add_child(join_row)

	var ip_lbl := Label.new()
	ip_lbl.text = "IP друга:"
	_ip_lbl = ip_lbl
	join_row.add_child(ip_lbl)

	_ip_edit = LineEdit.new()
	_ip_edit.placeholder_text = "127.0.0.1"
	_ip_edit.text = "127.0.0.1"
	_ip_edit.custom_minimum_size = Vector2(150, 32)
	join_row.add_child(_ip_edit)

	# Steam-режим: вместо адреса — id лобби (PRP Шаг 6.3).
	_lobby_lbl = Label.new()
	_lobby_lbl.text = "Лобби:"
	join_row.add_child(_lobby_lbl)

	_lobby_edit = LineEdit.new()
	_lobby_edit.placeholder_text = "ID лобби друга"
	_lobby_edit.custom_minimum_size = Vector2(150, 32)
	_lobby_edit.text_changed.connect(_on_lobby_text_changed)
	join_row.add_child(_lobby_edit)

	_join_btn = Button.new()
	_join_btn.text = "Подключиться"
	_join_btn.custom_minimum_size = Vector2(140, 32)
	_join_btn.pressed.connect(_on_join_pressed)
	join_row.add_child(_join_btn)

	_leave_btn = Button.new()
	_leave_btn.text = "Выйти в меню"
	_leave_btn.custom_minimum_size = Vector2(0, 30)
	_leave_btn.pressed.connect(_on_leave_pressed)
	box.add_child(_leave_btn)

	# ── Дуэли (Фаза 3): вызов пира + входящий оффер ──
	var duel_row := HBoxContainer.new()
	duel_row.add_theme_constant_override("separation", 8)
	box.add_child(duel_row)

	_duel_target = OptionButton.new()
	_duel_target.custom_minimum_size = Vector2(150, 30)
	duel_row.add_child(_duel_target)

	_duel_btn = Button.new()
	_duel_btn.text = "Вызвать на дуэль"
	_duel_btn.custom_minimum_size = Vector2(170, 30)
	_duel_btn.disabled = true
	_duel_btn.pressed.connect(_on_duel_pressed)
	duel_row.add_child(_duel_btn)

	_duel_offer_row = HBoxContainer.new()
	_duel_offer_row.add_theme_constant_override("separation", 8)
	_duel_offer_row.visible = false
	box.add_child(_duel_offer_row)

	_duel_offer_lbl = Label.new()
	_duel_offer_lbl.custom_minimum_size = Vector2(240, 28)
	_duel_offer_row.add_child(_duel_offer_lbl)

	var duel_accept := Button.new()
	duel_accept.text = "Принять"
	duel_accept.custom_minimum_size = Vector2(90, 28)
	duel_accept.pressed.connect(func(): _respond_offer(true))
	_duel_offer_row.add_child(duel_accept)

	var duel_decline := Button.new()
	duel_decline.text = "Отклонить"
	duel_decline.custom_minimum_size = Vector2(100, 28)
	duel_decline.pressed.connect(func(): _respond_offer(false))
	_duel_offer_row.add_child(duel_decline)

	box.add_child(HSeparator.new())

	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.custom_minimum_size = Vector2(0, 56)
	box.add_child(_status)

	var hint := Label.new()
	hint.text = "IP-режим: друг запускает игру → F3 → вводит твой IP. Нужен проброс порта или VPN (Radmin/ZeroTier).\nSteam-режим: хост создаёт лобби и передаёт ID другу — тот вводит ID и подключается."
	hint.add_theme_font_size_override("font_size", 11)
	hint.modulate = Color(1, 1, 1, 0.6)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(hint)

## ── Обработчики ────────────────────────────────────────────────────────────

func _transport_is_steam() -> bool:
	return _transport_option != null and _transport_option.get_selected_id() == 1

func _on_transport_selected(idx: int) -> void:
	# Сигнал даёт ИНДЕКС item — синхронизируем выбор (пробы зовут
	# обработчик напрямую; в UI select уже выставлен сигналом).
	_transport_option.select(idx)
	_apply_transport_visibility()

func _on_lobby_text_changed(_text: String) -> void:
	# Гейт PRP Шаг 6.3: в Steam-режиме кнопка активна только с lobby_id.
	_refresh()

## Видимость полей и доступность «Подключиться» по выбранному транспорту.
func _apply_transport_visibility() -> void:
	var steam := _transport_is_steam()
	var nm := _net()
	var net: bool = nm != null and nm.is_networked()
	_port_lbl.visible = not steam
	_port_edit.visible = not steam
	_ip_lbl.visible = not steam
	_ip_edit.visible = not steam
	_lobby_lbl.visible = steam
	_lobby_edit.visible = steam
	_transport_option.disabled = net
	_join_btn.disabled = net or (steam and _lobby_edit.text.strip_edges() == "")
	# Режимов нет: один общий сервер, PvP определяется зоной на арене.

func _on_host_pressed() -> void:
	var nm := _net()
	if nm == null:
		return
	if _transport_is_steam():
		await _host_steam(nm)
	else:
		var port := int(_port_edit.text.strip_edges())
		if port <= 0 or port > 65535:
			port = 7777
		var err: int = nm.host_game(port)
		if err == OK:
			_set_status("Хост запущен на порту %d. Ждём игроков." % port, Color(0.6, 1, 0.6))
		else:
			_set_status("Не удалось поднять сервер: %s" % error_string(err), Color(1, 0.4, 0.4))
		_refresh()

## Steam-хост: host_game_steam — корутина (лобби создаётся асинхронно).
func _host_steam(nm: Node) -> void:
	_host_btn.disabled = true
	_set_status("Создаём лобби Steam…", Color(0.8, 0.9, 1))
	var err: int = await nm.host_game_steam()
	if err == OK:
		var lid := String(nm.get_lobby_id())
		_set_status("Лобби создано. ID: %s — передай другу (Steam-режим → «Лобби»)." % lid, Color(0.6, 1, 0.6))
	elif err == ERR_UNAVAILABLE:
		_set_status("Steam недоступен (запусти клиент Steam)", Color(1, 0.4, 0.4))
	else:
		_set_status("Не удалось создать лобби: %s" % error_string(err), Color(1, 0.4, 0.4))
	_refresh()

func _on_join_pressed() -> void:
	var nm := _net()
	if nm == null:
		return
	if _transport_is_steam():
		var lobby := _lobby_edit.text.strip_edges()
		if lobby == "":
			_set_status("Введи ID лобби друга", Color(1, 0.8, 0.4))
			return
		var err: int = nm.join_game_steam(lobby)
		if err == OK:
			_set_status("Подключаюсь к лобби %s…" % lobby, Color(0.8, 0.9, 1))
		elif err == ERR_UNAVAILABLE:
			_set_status("Steam недоступен (запусти клиент Steam)", Color(1, 0.4, 0.4))
		else:
			_set_status("Ошибка подключения: %s" % error_string(err), Color(1, 0.4, 0.4))
	else:
		var addr := _ip_edit.text.strip_edges()
		if addr == "":
			_set_status("Введи IP хоста", Color(1, 0.8, 0.4))
			return
		var port := int(_port_edit.text.strip_edges())
		if port <= 0 or port > 65535:
			port = 7777
		var err: int = nm.join_game(addr, port)
		if err == OK:
			_set_status("Подключаюсь к %s:%d…" % [addr, port], Color(0.8, 0.9, 1))
		else:
			_set_status("Ошибка подключения: %s" % error_string(err), Color(1, 0.4, 0.4))
	_refresh()

func _on_leave_pressed() -> void:
	# Паттерн CharacterSelect._on_back_pressed («В меню»): если сессия
	# сетевая — корректно выйти из неё (nm.leave()), затем в главное меню.
	# В оффлайне leave() не нужен, но в меню уходим так же.
	var nm := _net()
	if nm != null and nm.is_networked():
		nm.leave()
	# NetMenu — автолоад: без panel_hide() открытая панель переживёт
	# смену сцены и накроет главное меню. panel_hide() (не close()) —
	# чтобы не ставить CAPTURED: в меню курсор должен быть VISIBLE.
	panel_hide()
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	var err := get_tree().change_scene_to_file(MAIN_MENU)
	if err != OK:
		open()
		_set_status("Не удалось вернуться в меню: %s" % error_string(err), Color(1, 0.4, 0.4))

## ── Дуэли (Фаза 3) ─────────────────────────────────────────────────────────

## Автолоад по пути (голое имя не компилируется в check_parse — как _net()).
func _duel() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.root.get_node_or_null("DuelManager")

## Список целей дуэли = удалённые пиры multiplayer (id = item id).
func _refresh_duel_targets() -> void:
	if _duel_target == null or _duel_btn == null:
		return
	_duel_target.clear()
	var ids: Array = multiplayer.get_peers() if multiplayer.multiplayer_peer != null else []
	if ids.is_empty():
		_duel_target.disabled = true
		_duel_btn.disabled = true
		return
	for id in ids:
		_duel_target.add_item("Пир %d" % int(id), int(id))
	_duel_target.select(0)
	_duel_target.disabled = false
	_duel_btn.disabled = false

func _on_duel_pressed() -> void:
	var dm := _duel()
	if dm == null or _duel_target == null:
		return
	var target := _duel_target.get_selected_id()
	if target <= 0:
		return
	dm.request_duel(target)
	_set_status("Вызов на дуэль отправлен пиру %d" % target, Color(1, 0.9, 0.6))

func _on_duel_offer(from_peer: int) -> void:
	if _duel_offer_row == null:
		return
	_duel_offer_lbl.text = "Пир %d вызывает на дуэль" % int(from_peer)
	_duel_offer_row.visible = true

func _respond_offer(accept: bool) -> void:
	var dm := _duel()
	if dm == null:
		return
	dm.respond_duel(accept)
	if _duel_offer_row != null:
		_duel_offer_row.visible = false

func _on_duel_started(duel_id: int, a_peer: int, b_peer: int) -> void:
	if _duel_offer_row != null:
		_duel_offer_row.visible = false
	_set_status("Дуэль %d началась: %d ↔ %d" % [int(duel_id), int(a_peer), int(b_peer)], Color(1, 0.8, 0.5))

func _on_duel_ended(duel_id: int, winner_peer: int, reason: String) -> void:
	_set_status("Дуэль %d окончена — победил пир %d (%s)" % [int(duel_id), int(winner_peer), reason], Color(0.7, 1, 0.7))

## ── Статус ─────────────────────────────────────────────────────────────────

func _refresh() -> void:
	var nm := _net()
	var net: bool = nm != null and nm.is_networked()
	_apply_transport_visibility()
	_host_btn.disabled = net
	# «Выйти в меню» доступна всегда (как «В меню» на экране выбора
	# персонажа): и в сети, и в оффлайне.
	_ip_edit.editable = not net
	_port_edit.editable = not net
	_lobby_edit.editable = not net
	if not net:
		_set_status("Одиночная игра (оффлайн)", Color(1, 1, 1, 0.7))
	_refresh_duel_targets()
	if not net and _duel_offer_row != null:
		_duel_offer_row.visible = false

func _update_ping() -> void:
	var nm := _net()
	if nm == null or not nm.is_networked():
		return
	var stats: Dictionary = nm.get_net_stats()
	var pings: Dictionary = stats.get("pings", {})
	var parts: Array[String] = []
	for id in pings.keys():
		var ms: int = pings[id]
		parts.append("%d: %s" % [id, ("—" if ms < 0 else "%d мс" % ms)])
	var role := "ХОСТ" if stats.get("hosting", false) else "КЛИЕНТ"
	var line := "%s · %s · пиры: %s" % [role, stats.get("mode_name", "?"), ", ".join(parts)]
	# Steam: показываем id лобби — хосту удобно копировать для друга.
	var lid := String(stats.get("lobby_id", ""))
	if lid != "":
		line += " · лобби %s" % lid
	_set_status(line, Color(0.7, 1, 0.7))

func _set_status(text: String, color: Color) -> void:
	if _status != null:
		_status.text = text
		_status.modulate = color
