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

var is_open := false
var _panel: PanelContainer
var _status: Label
var _ip_edit: LineEdit
var _port_edit: LineEdit
var _host_btn: Button
var _join_btn: Button
var _leave_btn: Button
var _mode_option: OptionButton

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
		nm.peer_joined.connect(func(id): _set_status("Подключился игрок %d" % id, Color(0.6, 1, 0.6)))
		nm.peer_left.connect(func(id): _set_status("Отключился игрок %d" % id, Color(1, 0.8, 0.4)))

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

	# ── Хост ──
	var host_row := HBoxContainer.new()
	host_row.add_theme_constant_override("separation", 8)
	box.add_child(host_row)

	_host_btn = Button.new()
	_host_btn.text = "Создать игру (хост)"
	_host_btn.custom_minimum_size = Vector2(200, 32)
	_host_btn.pressed.connect(_on_host_pressed)
	host_row.add_child(_host_btn)

	var port_lbl := Label.new()
	port_lbl.text = "Порт:"
	host_row.add_child(port_lbl)

	_port_edit = LineEdit.new()
	_port_edit.text = "7777"
	_port_edit.custom_minimum_size = Vector2(80, 32)
	host_row.add_child(_port_edit)

	# ── Режим ──
	var mode_row := HBoxContainer.new()
	mode_row.add_theme_constant_override("separation", 8)
	box.add_child(mode_row)

	var mode_lbl := Label.new()
	mode_lbl.text = "Режим:"
	mode_row.add_child(mode_lbl)

	_mode_option = OptionButton.new()
	_mode_option.add_item("Кооп (PvE)", MatchTypes.GameMode.COOP_PVE)
	_mode_option.add_item("PvP 1 на 1", MatchTypes.GameMode.PVP_1V1)
	_mode_option.add_item("PvP 2 на 2", MatchTypes.GameMode.PVP_2V2)
	_mode_option.add_item("PvPvE (команды + мобы)", MatchTypes.GameMode.PVPVE_TEAMS)
	_mode_option.custom_minimum_size = Vector2(240, 32)
	mode_row.add_child(_mode_option)

	box.add_child(HSeparator.new())

	# ── Подключение ──
	var join_row := HBoxContainer.new()
	join_row.add_theme_constant_override("separation", 8)
	box.add_child(join_row)

	var ip_lbl := Label.new()
	ip_lbl.text = "IP друга:"
	join_row.add_child(ip_lbl)

	_ip_edit = LineEdit.new()
	_ip_edit.placeholder_text = "127.0.0.1"
	_ip_edit.text = "127.0.0.1"
	_ip_edit.custom_minimum_size = Vector2(150, 32)
	join_row.add_child(_ip_edit)

	_join_btn = Button.new()
	_join_btn.text = "Подключиться"
	_join_btn.custom_minimum_size = Vector2(140, 32)
	_join_btn.pressed.connect(_on_join_pressed)
	join_row.add_child(_join_btn)

	_leave_btn = Button.new()
	_leave_btn.text = "Выйти в одиночку"
	_leave_btn.custom_minimum_size = Vector2(0, 30)
	_leave_btn.pressed.connect(_on_leave_pressed)
	box.add_child(_leave_btn)

	box.add_child(HSeparator.new())

	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.custom_minimum_size = Vector2(0, 56)
	box.add_child(_status)

	var hint := Label.new()
	hint.text = "Друг запускает игру → F3 → вводит твой IP → «Подключиться».\nНужен проброс порта или VPN (Radmin/ZeroTier)."
	hint.add_theme_font_size_override("font_size", 11)
	hint.modulate = Color(1, 1, 1, 0.6)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(hint)

## ── Обработчики ────────────────────────────────────────────────────────────

func _on_host_pressed() -> void:
	var nm := _net()
	if nm == null:
		return
	var port := int(_port_edit.text.strip_edges())
	if port <= 0 or port > 65535:
		port = 7777
	var mode: int = _mode_option.get_selected_id()
	var err: int = nm.host_game(port, mode)
	if err == OK:
		_set_status("Хост запущен на порту %d. Ждём игроков." % port, Color(0.6, 1, 0.6))
	else:
		_set_status("Не удалось поднять сервер: %s" % error_string(err), Color(1, 0.4, 0.4))
	_refresh()

func _on_join_pressed() -> void:
	var nm := _net()
	if nm == null:
		return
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
	var nm := _net()
	if nm == null:
		return
	nm.leave()
	_set_status("Одиночная игра", Color(1, 1, 1, 0.7))
	_refresh()

## ── Статус ─────────────────────────────────────────────────────────────────

func _refresh() -> void:
	var nm := _net()
	if nm == null:
		return
	var net: bool = nm.is_networked()
	_host_btn.disabled = net
	_join_btn.disabled = net
	_leave_btn.disabled = not net
	_ip_edit.editable = not net
	_port_edit.editable = not net
	_mode_option.disabled = net
	if not net:
		_set_status("Одиночная игра (оффлайн)", Color(1, 1, 1, 0.7))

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
	_set_status("%s · %s · пиры: %s" % [role, stats.get("mode_name", "?"), ", ".join(parts)],
			Color(0.7, 1, 0.7))

func _set_status(text: String, color: Color) -> void:
	if _status != null:
		_status.text = text
		_status.modulate = color
