extends Control
## Экран выбора/создания персонажа (MainMenu → CharacterSelect → MainArena).
##
## Слева — список персонажей из `user://characters.json` (CharacterStore),
## по центру — 3D-превью выбранного скина (SubViewport + камера + свет + Idle).
## Процедурная сборка UI: .tscn руками не правим (правило проекта).
## Мышь VISIBLE; при входе в игру — CAPTURED (docs/ui_input_rules.md §1).

const ARENA := "res://Scenes/MainArena.tscn"
const MAIN_MENU := "res://Scenes/MainMenu.tscn"
const PREVIEW_SCRIPT := "res://Graphics/CharacterPreview.gd"
const NET_STATUS_SCRIPT := "res://Graphics/CharacterSelectNet.gd"

const COL_OK := Color(0.6, 1, 0.6)
const COL_ERR := Color(1, 0.4, 0.4)
const COL_WARN := Color(1, 0.8, 0.4)
const COL_INFO := Color(0.8, 0.9, 1)

var _list: ItemList
var _info: Label
var _status: Label
var _play_btn: Button
var _delete_btn: Button

var _create_overlay: Control
var _name_edit: LineEdit
var _create_error: Label
var _gallery_skin := ""

var _delete_overlay: Control
var _delete_label: Label

var _preview: SubViewportContainer
var _selected_id := ""
## Сетевой слой (роль в сессии, обрыв) — отдельный компонент.
var _net_status: Node

func _ready() -> void:
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	_build()
	_refresh_list()
	_watch_network()

func _process(_delta: float) -> void:
	# Страховка (ui_input_rules §4): экран выбора — меню, мышь всегда VISIBLE.
	# F3 NetMenu/SettingsMenu при закрытии ставят CAPTURED — без этого гарда
	# курсор на экране выбора пропадал.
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

func _chars_list() -> Array:
	var cs := _chars()
	if cs == null:
		return []
	var arr = cs.call("get_characters")
	return arr if arr is Array else []

func _skins() -> Array:
	var cs := _chars()
	if cs == null:
		return []
	var arr = cs.call("get_skins")
	return arr if arr is Array else []

func _skin(skin_id: String) -> Dictionary:
	var cs := _chars()
	if cs == null:
		return {}
	var d = cs.call("get_skin", skin_id)
	return d if d is Dictionary else {}

func _character(id: String) -> Dictionary:
	var cs := _chars()
	if cs == null:
		return {}
	var d = cs.call("get_character", id)
	return d if d is Dictionary else {}

## ── Сеть: роль и обрыв (логика — в CharacterSelectNet.gd) ────────────────

func _watch_network() -> void:
	_net_status = load(NET_STATUS_SCRIPT).new()
	_net_status.name = "NetStatus"
	add_child(_net_status)
	_net_status.status_changed.connect(_on_net_status)
	_net_status.play_blocked.connect(_on_play_blocked)
	_net_status.watch(_net())

func _on_net_status(text: String, kind: String) -> void:
	_set_status(text, _kind_color(kind))

func _kind_color(kind: String) -> Color:
	match kind:
		"ok":
			return COL_OK
		"warn":
			return COL_WARN
		"err":
			return COL_ERR
		_:
			return COL_INFO

func _on_play_blocked() -> void:
	_set_buttons_enabled(false)

## ── Сборка UI ──────────────────────────────────────────────────────────────

func _build() -> void:
	var bg := ColorRect.new()
	bg.name = "Background"
	bg.color = Color(0.05, 0.06, 0.10)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)

	var margin := MarginContainer.new()
	margin.set_anchors_preset(Control.PRESET_FULL_RECT)
	margin.add_theme_constant_override("margin_left", 24)
	margin.add_theme_constant_override("margin_right", 24)
	margin.add_theme_constant_override("margin_top", 18)
	margin.add_theme_constant_override("margin_bottom", 18)
	add_child(margin)

	var root_box := VBoxContainer.new()
	root_box.add_theme_constant_override("separation", 12)
	margin.add_child(root_box)

	var header := HBoxContainer.new()
	var title := Label.new()
	title.text = "ВЫБОР ПЕРСОНАЖА"
	title.add_theme_font_size_override("font_size", 28)
	header.add_child(title)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(spacer)
	var back_btn := Button.new()
	back_btn.name = "BackButton"
	back_btn.text = "В меню"
	back_btn.pressed.connect(_on_back_pressed)
	header.add_child(back_btn)
	root_box.add_child(header)

	var main := HBoxContainer.new()
	main.size_flags_vertical = Control.SIZE_EXPAND_FILL
	main.add_theme_constant_override("separation", 16)
	root_box.add_child(main)

	var left := VBoxContainer.new()
	left.custom_minimum_size = Vector2(340, 0)
	left.add_theme_constant_override("separation", 8)
	main.add_child(left)

	var list_lbl := Label.new()
	list_lbl.text = "Персонажи"
	left.add_child(list_lbl)

	_list = ItemList.new()
	_list.name = "CharacterList"
	_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_list.item_selected.connect(_on_item_selected)
	left.add_child(_list)

	_play_btn = Button.new()
	_play_btn.name = "PlayButton"
	_play_btn.text = "Играть"
	_play_btn.custom_minimum_size = Vector2(0, 44)
	_play_btn.pressed.connect(_on_play_pressed)
	left.add_child(_play_btn)

	var create_btn := Button.new()
	create_btn.name = "CreateButton"
	create_btn.text = "Создать персонажа"
	create_btn.custom_minimum_size = Vector2(0, 40)
	create_btn.pressed.connect(_show_create)
	left.add_child(create_btn)

	_delete_btn = Button.new()
	_delete_btn.name = "DeleteButton"
	_delete_btn.text = "Удалить"
	_delete_btn.custom_minimum_size = Vector2(0, 40)
	_delete_btn.pressed.connect(_show_delete)
	left.add_child(_delete_btn)

	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.add_theme_constant_override("separation", 8)
	main.add_child(right)
	_build_preview(right)

	_info = Label.new()
	_info.name = "Info"
	_info.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	right.add_child(_info)

	_status = Label.new()
	_status.name = "Status"
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.custom_minimum_size = Vector2(0, 32)
	root_box.add_child(_status)

	_create_overlay = _make_overlay(_build_create_panel())
	_delete_overlay = _make_overlay(_build_delete_panel())

func _build_preview(parent: Control) -> void:
	_preview = SubViewportContainer.new()
	_preview.name = "PreviewContainer"
	_preview.set_script(load(PREVIEW_SCRIPT))
	parent.add_child(_preview)

func _make_overlay(panel: Control) -> Control:
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.visible = false
	var dim := ColorRect.new()
	dim.color = Color(0, 0, 0, 0.65)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.add_child(dim)
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	center.add_child(panel)
	root.add_child(center)
	add_child(root)
	return root

func _build_create_panel() -> PanelContainer:
	var panel := PanelContainer.new()
	panel.name = "CreatePanel"
	panel.custom_minimum_size = Vector2(440, 0)
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 16)
	margin.add_theme_constant_override("margin_right", 16)
	margin.add_theme_constant_override("margin_top", 14)
	margin.add_theme_constant_override("margin_bottom", 14)
	panel.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	margin.add_child(box)

	var title := Label.new()
	title.text = "Новый персонаж"
	title.add_theme_font_size_override("font_size", 22)
	box.add_child(title)

	var name_lbl := Label.new()
	name_lbl.text = "Имя"
	box.add_child(name_lbl)
	_name_edit = LineEdit.new()
	_name_edit.name = "NameEdit"
	_name_edit.placeholder_text = "Например, Аэлита"
	_name_edit.max_length = 24
	box.add_child(_name_edit)

	var skin_lbl := Label.new()
	skin_lbl.text = "Скин (превью справа)"
	box.add_child(skin_lbl)
	var gallery := VBoxContainer.new()
	gallery.name = "SkinGallery"
	gallery.add_theme_constant_override("separation", 6)
	box.add_child(gallery)
	var group := ButtonGroup.new()
	var first := true
	for s in _skins():
		var sid := String(s.get("id", ""))
		var b := Button.new()
		b.text = "%s — %s" % [String(s.get("display_name", sid)), String(s.get("description", ""))]
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		b.toggle_mode = true
		b.button_group = group
		b.pressed.connect(func(): _on_gallery_skin(sid))
		gallery.add_child(b)
		if first:
			b.button_pressed = true
			_gallery_skin = sid
			first = false

	_create_error = Label.new()
	_create_error.modulate = COL_ERR
	_create_error.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_create_error)

	var row := HBoxContainer.new()
	var ok_btn := Button.new()
	ok_btn.name = "ConfirmCreate"
	ok_btn.text = "Создать"
	ok_btn.custom_minimum_size = Vector2(0, 40)
	ok_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ok_btn.pressed.connect(_on_create_confirm)
	row.add_child(ok_btn)
	var cancel_btn := Button.new()
	cancel_btn.text = "Отмена"
	cancel_btn.custom_minimum_size = Vector2(0, 40)
	cancel_btn.pressed.connect(_hide_create)
	row.add_child(cancel_btn)
	box.add_child(row)
	return panel

func _build_delete_panel() -> PanelContainer:
	var panel := PanelContainer.new()
	panel.name = "DeletePanel"
	panel.custom_minimum_size = Vector2(400, 0)
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 16)
	margin.add_theme_constant_override("margin_right", 16)
	margin.add_theme_constant_override("margin_top", 14)
	margin.add_theme_constant_override("margin_bottom", 14)
	panel.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	margin.add_child(box)

	_delete_label = Label.new()
	_delete_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_delete_label)

	var row := HBoxContainer.new()
	var yes_btn := Button.new()
	yes_btn.name = "ConfirmDelete"
	yes_btn.text = "Удалить"
	yes_btn.custom_minimum_size = Vector2(0, 40)
	yes_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	yes_btn.pressed.connect(_on_delete_confirm)
	row.add_child(yes_btn)
	var no_btn := Button.new()
	no_btn.text = "Отмена"
	no_btn.custom_minimum_size = Vector2(0, 40)
	no_btn.pressed.connect(_hide_delete)
	row.add_child(no_btn)
	box.add_child(row)
	return panel

## ── Список персонажей ──────────────────────────────────────────────────────

func _refresh_list(select_id := "") -> void:
	_list.clear()
	var chars := _chars_list()
	for c in chars:
		var sid := String(c.get("skin_id", ""))
		var disp := String(_skin(sid).get("display_name", sid))
		var idx := _list.add_item("%s  ·  %s" % [String(c.get("name", "")), disp])
		_list.set_item_metadata(idx, String(c.get("id", "")))
	if chars.is_empty():
		_selected_id = ""
		_show_skin("")
		_info.text = "Персонажей нет — создай первого."
		_set_buttons_enabled(false)
		return
	var target := select_id
	if target == "":
		var cs := _chars()
		target = String(cs.call("get_last_character_id")) if cs != null else ""
	var idx := _find_index(target)
	if idx < 0:
		idx = 0
	_list.select(idx)
	_on_item_selected(idx)

func _find_index(id: String) -> int:
	for i in _list.item_count:
		if String(_list.get_item_metadata(i)) == id:
			return i
	return -1

func _on_item_selected(idx: int) -> void:
	if idx < 0 or idx >= _list.item_count:
		return
	var id := String(_list.get_item_metadata(idx))
	_selected_id = id
	var c := _character(id)
	var sid := String(c.get("skin_id", ""))
	_show_skin(sid)
	var disp := String(_skin(sid).get("display_name", sid))
	_info.text = "%s\nСкин: %s" % [String(c.get("name", "")), disp]
	_set_buttons_enabled(true)
	var cs := _chars()
	if cs != null:
		cs.call("set_active_character", id)

func _set_buttons_enabled(on: bool) -> void:
	if _net_status != null and bool(_net_status.get("net_lost")):
		on = false
	if _play_btn != null:
		_play_btn.disabled = not on
	if _delete_btn != null:
		_delete_btn.disabled = not on

## ── 3D-превью ──────────────────────────────────────────────────────────────

func _show_skin(skin_id: String) -> void:
	if _preview == null:
		return
	if skin_id == "":
		_preview.call("show_skin", "")
		return
	var path := String(_skin(skin_id).get("scene", ""))
	if path == "":
		# Скин убрали из реестра — превью не строим, но и не молчим.
		push_warning("[CharacterSelect] у скина %s нет сцены в реестре" % skin_id)
		_set_status("Скин «%s» недоступен в реестре" % skin_id, COL_WARN)
		return
	_preview.call("show_skin", path)

## ── Действия ───────────────────────────────────────────────────────────────

func _on_play_pressed() -> void:
	if _selected_id == "":
		_set_status("Сначала создай персонажа", COL_WARN)
		return
	if _net_status != null and not bool(_net_status.call("can_play", _net())):
		return
	var cs := _chars()
	if cs != null:
		cs.call("set_active_character", _selected_id)
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	var err := get_tree().change_scene_to_file(ARENA)
	if err != OK:
		Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
		_set_status("Не удалось загрузить арену: %s" % error_string(err), COL_ERR)

func _on_back_pressed() -> void:
	var nm := _net()
	if nm != null and nm.is_networked():
		nm.leave()
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	var err := get_tree().change_scene_to_file(MAIN_MENU)
	if err != OK:
		_set_status("Не удалось вернуться в меню: %s" % error_string(err), COL_ERR)

func _show_create() -> void:
	_create_error.text = ""
	_name_edit.text = ""
	_create_overlay.visible = true
	_name_edit.grab_focus()

func _hide_create() -> void:
	_create_overlay.visible = false

func _on_gallery_skin(skin_id: String) -> void:
	_gallery_skin = skin_id
	_show_skin(skin_id)

func _on_create_confirm() -> void:
	var cs := _chars()
	if cs == null:
		_create_error.text = "Хранилище персонажей недоступно"
		return
	var res = cs.call("create_character", _name_edit.text, _gallery_skin)
	if not (res is Dictionary):
		_create_error.text = "Внутренняя ошибка хранилища"
		return
	if not bool(res.get("ok", false)):
		_create_error.text = String(res.get("error", "Не удалось создать"))
		return
	var ch: Dictionary = res.get("character", {})
	_hide_create()
	_refresh_list(String(ch.get("id", "")))
	_set_status("Персонаж «%s» создан" % String(ch.get("name", "")), COL_OK)

func _show_delete() -> void:
	if _selected_id == "":
		return
	var c := _character(_selected_id)
	_delete_label.text = "Удалить персонажа «%s»? Это необратимо." % String(c.get("name", ""))
	_delete_overlay.visible = true

func _hide_delete() -> void:
	_delete_overlay.visible = false

func _on_delete_confirm() -> void:
	var cs := _chars()
	if cs != null and _selected_id != "":
		cs.call("delete_character", _selected_id)
	_hide_delete()
	_refresh_list()
	_set_status("Персонаж удалён", COL_INFO)

func _set_status(text: String, color: Color) -> void:
	if _status == null:
		return
	_status.text = text
	_status.modulate = color
