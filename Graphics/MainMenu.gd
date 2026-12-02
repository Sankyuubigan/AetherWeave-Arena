extends Control
## Стартовый экран (MMO-вход): «Создать игру» / «Подключиться» / «Выход».
##
## Поток: MainMenu → (host/join через NetworkManager) → CharacterSelect → MainArena.
## Процедурная сборка UI: .tscn руками не правим (правило проекта).
## Мышь VISIBLE (docs/ui_input_rules.md §1: меню — не игра, захват не нужен).
##
## Автолоады достаём по пути: check_parse грузит скрипты по одному, голая ссылка
## на имя автолоада не компилируется.

const CHARACTER_SELECT := "res://Scenes/CharacterSelect.tscn"
const ARENA := "res://Scenes/MainArena.tscn"
const DEFAULT_PORT := 7777

const COL_OK := Color(0.6, 1, 0.6)
const COL_ERR := Color(1, 0.4, 0.4)
const COL_WARN := Color(1, 0.8, 0.4)
const COL_INFO := Color(0.8, 0.9, 1)

var _status: Label
var _connect_panel: PanelContainer
var _transport: OptionButton
var _ip_edit: LineEdit
var _port_edit: LineEdit
var _lobby_edit: LineEdit
var _ip_lbl: Label
var _port_lbl: Label
var _lobby_lbl: Label
var _join_btn: Button
var _busy := false
## CLI-запуск без меню: меню пропущено, UI не собран (см. _is_cli_launch).
var _cli_launch := false

func _ready() -> void:
	if _is_cli_launch():
		# CLI-запуск (`-- --server|--host|--connect=...`): меню не нужно.
		# UI не строим, мышь не трогаем, menu_flow не включаем — сразу в мир.
		# Переход ОТЛОЖЕН: NetworkManager поднимает host/коннект тоже через
		# call_deferred из тех же аргументов, и его вызов уже стоит в очереди
		# раньше нашего — сеть успевает стартовать до смены сцены.
		_cli_launch = true
		print("[MainMenu] CLI launch — сразу в арену, меню пропущено")
		_go_arena_direct.call_deferred()
		return
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	var cs := _chars()
	if cs != null:
		cs.call("begin_menu_flow")
	_build()
	var nm := _net()
	if nm != null:
		nm.joined_server.connect(_on_joined_server)
		nm.connection_failed.connect(_on_connection_failed)
		nm.server_disconnected.connect(_on_connection_failed)

func _process(_delta: float) -> void:
	if _cli_launch:
		return
	# Страховка (ui_input_rules §4): в меню мышь всегда VISIBLE.
	if Input.get_mouse_mode() != Input.MOUSE_MODE_VISIBLE:
		Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

## ── Автолоады по пути ──────────────────────────────────────────────────────

func _net() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.root.get_node_or_null("NetworkManager")

func _chars() -> Node:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.root.get_node_or_null("CharacterStore")

## ── CLI / дедик ────────────────────────────────────────────────────────────

## Запуск без меню: dedicated-СБОРКА (`OS.has_feature`) или CLI-аргументы
## `-- --server|--host` (сервер: так стартуют systemd-юнит и probe_smoke_join)
## и `-- --connect=<addr>` (headless-клиент для теста пинга).
## Сцену эти запуски не передают → грузится main_scene (этот экран), и без
## такого перехода сервер оставался в Control-меню без мира, а CLI-клиент —
## в меню без подключения.
func _is_cli_launch() -> bool:
	if NetRole.is_dedicated_server():
		return true
	for a in OS.get_cmdline_user_args():
		var arg := String(a)
		if arg == "--server" or arg == "--host" or arg.begins_with("--connect="):
			return true
	return false

func _go_arena_direct() -> void:
	var err := get_tree().change_scene_to_file(ARENA)
	if err != OK:
		push_error("[MainMenu] CLI launch: не удалось открыть арену: %s" % error_string(err))

## ── Сборка UI ──────────────────────────────────────────────────────────────

func _build() -> void:
	var bg := ColorRect.new()
	bg.name = "Background"
	bg.color = Color(0.05, 0.06, 0.10)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)

	var center := CenterContainer.new()
	center.name = "Center"
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var box := VBoxContainer.new()
	box.name = "MenuBox"
	box.custom_minimum_size = Vector2(440, 0)
	box.add_theme_constant_override("separation", 10)
	center.add_child(box)

	var title := Label.new()
	title.text = "AETHERWEAVE ARENA"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 40)
	box.add_child(title)

	var sub := Label.new()
	sub.text = "Онлайн-арена: создай мир или подключись к другу"
	sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sub.modulate = Color(1, 1, 1, 0.7)
	box.add_child(sub)

	var ver := Label.new()
	ver.text = "Версия %s" % _version()
	ver.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	ver.add_theme_font_size_override("font_size", 12)
	ver.modulate = Color(1, 1, 1, 0.5)
	box.add_child(ver)

	box.add_child(HSeparator.new())

	var host_btn := Button.new()
	host_btn.name = "HostButton"
	host_btn.text = "Создать игру"
	host_btn.custom_minimum_size = Vector2(0, 44)
	host_btn.pressed.connect(_on_host_pressed)
	box.add_child(host_btn)

	var join_btn := Button.new()
	join_btn.name = "ConnectButton"
	join_btn.text = "Подключиться"
	join_btn.custom_minimum_size = Vector2(0, 44)
	join_btn.pressed.connect(_on_connect_toggle)
	box.add_child(join_btn)

	var quit_btn := Button.new()
	quit_btn.name = "QuitButton"
	quit_btn.text = "Выход"
	quit_btn.custom_minimum_size = Vector2(0, 44)
	quit_btn.pressed.connect(_on_quit_pressed)
	box.add_child(quit_btn)

	_connect_panel = _build_connect_panel()
	_connect_panel.visible = false
	box.add_child(_connect_panel)

	_status = Label.new()
	_status.name = "Status"
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.custom_minimum_size = Vector2(0, 44)
	_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(_status)

func _build_connect_panel() -> PanelContainer:
	var panel := PanelContainer.new()
	panel.name = "ConnectPanel"
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 12)
	margin.add_theme_constant_override("margin_right", 12)
	margin.add_theme_constant_override("margin_top", 10)
	margin.add_theme_constant_override("margin_bottom", 10)
	panel.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	margin.add_child(box)

	var t_row := HBoxContainer.new()
	var t_lbl := Label.new()
	t_lbl.text = "Транспорт:"
	t_lbl.custom_minimum_size = Vector2(110, 0)
	t_row.add_child(t_lbl)
	_transport = OptionButton.new()
	_transport.name = "Transport"
	_transport.add_item("IP (ENet)", 0)
	_transport.add_item("Steam", 1)
	_transport.item_selected.connect(_on_transport_selected)
	t_row.add_child(_transport)
	box.add_child(t_row)

	var addr_row := HBoxContainer.new()
	_ip_lbl = Label.new()
	_ip_lbl.text = "IP хоста:"
	_ip_lbl.custom_minimum_size = Vector2(110, 0)
	addr_row.add_child(_ip_lbl)
	_ip_edit = LineEdit.new()
	_ip_edit.name = "IpEdit"
	_ip_edit.placeholder_text = "127.0.0.1"
	_ip_edit.text = "127.0.0.1"
	_ip_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	addr_row.add_child(_ip_edit)
	_port_lbl = Label.new()
	_port_lbl.text = "Порт:"
	addr_row.add_child(_port_lbl)
	_port_edit = LineEdit.new()
	_port_edit.name = "PortEdit"
	_port_edit.text = str(DEFAULT_PORT)
	_port_edit.custom_minimum_size = Vector2(80, 0)
	addr_row.add_child(_port_edit)
	box.add_child(addr_row)

	var lobby_row := HBoxContainer.new()
	_lobby_lbl = Label.new()
	_lobby_lbl.text = "ID лобби:"
	_lobby_lbl.custom_minimum_size = Vector2(110, 0)
	lobby_row.add_child(_lobby_lbl)
	_lobby_edit = LineEdit.new()
	_lobby_edit.name = "LobbyEdit"
	_lobby_edit.placeholder_text = "ID лобби друга"
	_lobby_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lobby_row.add_child(_lobby_edit)
	box.add_child(lobby_row)

	var btn_row := HBoxContainer.new()
	_join_btn = Button.new()
	_join_btn.name = "JoinButton"
	_join_btn.text = "Войти"
	_join_btn.custom_minimum_size = Vector2(0, 36)
	_join_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_join_btn.pressed.connect(_on_join_pressed)
	btn_row.add_child(_join_btn)
	var back_btn := Button.new()
	back_btn.text = "Назад"
	back_btn.custom_minimum_size = Vector2(0, 36)
	back_btn.pressed.connect(_on_connect_toggle)
	btn_row.add_child(back_btn)
	box.add_child(btn_row)

	_apply_transport_visibility()
	return panel

## ── Обработчики ────────────────────────────────────────────────────────────

func _version() -> String:
	return String(ProjectSettings.get_setting("application/config/version", "dev"))

func _transport_is_steam() -> bool:
	return _transport != null and _transport.get_selected_id() == 1

func _on_transport_selected(idx: int) -> void:
	_transport.select(idx)
	_apply_transport_visibility()

func _apply_transport_visibility() -> void:
	var steam := _transport_is_steam()
	_ip_lbl.visible = not steam
	_ip_edit.visible = not steam
	_port_lbl.visible = not steam
	_port_edit.visible = not steam
	_lobby_lbl.visible = steam
	_lobby_edit.visible = steam

func _on_connect_toggle() -> void:
	_connect_panel.visible = not _connect_panel.visible
	if _connect_panel.visible:
		_set_status("", COL_INFO)

func _on_quit_pressed() -> void:
	get_tree().quit()

func _on_host_pressed() -> void:
	if _busy:
		return
	var nm := _net()
	if nm == null:
		_set_status("Сетевой менеджер не найден", COL_ERR)
		return
	if nm.is_networked():
		_go_to_character_select()
		return
	_busy = true
	if _transport_is_steam():
		_set_status("Создаём лобби Steam…", COL_INFO)
		var err: int = await nm.host_game_steam()
		_busy = false
		if err == OK:
			# ID лобби иначе виден только в F3, а его диктуют другу.
			var lobby_id := String(nm.get_lobby_id())
			if lobby_id != "" and lobby_id != "0":
				_set_status("Лобби создано. ID: %s" % lobby_id, COL_OK)
			_go_to_character_select()
		elif err == ERR_UNAVAILABLE:
			_set_status("Steam недоступен (запусти клиент Steam)", COL_ERR)
		else:
			_set_status("Не удалось создать лобби: %s" % error_string(err), COL_ERR)
	else:
		var port := _read_port()
		var err: int = nm.host_game(port)
		_busy = false
		if err == OK:
			_go_to_character_select()
		else:
			_set_status("Не удалось поднять сервер: %s" % error_string(err), COL_ERR)

func _on_join_pressed() -> void:
	if _busy:
		return
	var nm := _net()
	if nm == null:
		_set_status("Сетевой менеджер не найден", COL_ERR)
		return
	if nm.is_networked():
		_go_to_character_select()
		return
	if _transport_is_steam():
		var lobby := _lobby_edit.text.strip_edges()
		if lobby == "":
			_set_status("Введи ID лобби друга", COL_WARN)
			return
		_busy = true
		var err: int = nm.join_game_steam(lobby)
		if err == OK:
			_set_status("Подключаюсь к лобби %s…" % lobby, COL_INFO)
		else:
			_busy = false
			if err == ERR_UNAVAILABLE:
				_set_status("Steam недоступен (запусти клиент Steam)", COL_ERR)
			else:
				_set_status("Ошибка подключения: %s" % error_string(err), COL_ERR)
	else:
		var addr := _ip_edit.text.strip_edges()
		if addr == "":
			_set_status("Введи IP хоста", COL_WARN)
			return
		var port := _read_port()
		_busy = true
		var err: int = nm.join_game(addr, port)
		if err == OK:
			_set_status("Подключаюсь к %s:%d…" % [addr, port], COL_INFO)
		else:
			_busy = false
			_set_status("Ошибка подключения: %s" % error_string(err), COL_ERR)

func _on_joined_server(_peer_id: int) -> void:
	_busy = false
	_go_to_character_select()

func _on_connection_failed() -> void:
	_busy = false
	_set_status("Не удалось подключиться к серверу", COL_ERR)

func _read_port() -> int:
	var port := int(_port_edit.text.strip_edges())
	if port <= 0 or port > 65535:
		port = DEFAULT_PORT
	return port

func _go_to_character_select() -> void:
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	var err := get_tree().change_scene_to_file(CHARACTER_SELECT)
	if err != OK:
		_busy = false
		_set_status("Не удалось открыть выбор персонажа: %s" % error_string(err), COL_ERR)

func _set_status(text: String, color: Color) -> void:
	if _status == null:
		return
	_status.text = text
	_status.modulate = color
