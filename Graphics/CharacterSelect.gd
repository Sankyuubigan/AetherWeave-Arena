extends Control
## Экран выбора/создания персонажа (MainMenu → CharacterSelect → MainArena).
##
## Раскладка: слева карточка (список персонажей из `user://characters.json`
## либо форма создания), справа — 3D-превью выбранного скина (главный элемент),
## внизу — полоса галереи скинов (только в режиме создания). Галерея НЕ
## перекрывает превью: раньше это было модальное окно поверх модели.
## Процедурная сборка UI: .tscn руками не правим (правило проекта).
## Мышь VISIBLE; при входе в игру — CAPTURED (docs/ui_input_rules.md §1).

const ARENA := "res://Scenes/MainArena.tscn"
const MAIN_MENU := "res://Scenes/MainMenu.tscn"
const PREVIEW_SCRIPT := "res://Graphics/CharacterPreview.gd"
const NET_STATUS_SCRIPT := "res://Graphics/CharacterSelectNet.gd"
const CREATE_FORM_SCRIPT := "res://Graphics/CharacterCreateForm.gd"
const GALLERY_SCRIPT := "res://Graphics/SkinGalleryStrip.gd"
const DELETE_DIALOG_SCRIPT := "res://Graphics/CharacterDeleteDialog.gd"

const COL_OK := Color(0.6, 1, 0.6)
const COL_ERR := Color(1, 0.4, 0.4)
const COL_WARN := Color(1, 0.8, 0.4)
const COL_INFO := Color(0.8, 0.9, 1)

var _list: ItemList
var _info: Label
var _status: Label
var _play_btn: Button
var _delete_btn: Button

var _list_box: VBoxContainer
var _create_box: VBoxContainer
var _gallery_strip: PanelContainer
var _gallery_skin := ""

## Диалог удаления — CanvasLayer (слой 101, выше FpsCounter): см. CharacterDeleteDialog.gd.
var _delete_dialog: CanvasLayer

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
	# margin_top=38: верхняя безопасная зона под автолоад FpsCounter (лейбл в
	# (12,8), высота ~26 → низ ~34). При 18 заголовок пересекался с FPS/PING
	# даже без модалки (t_0178, 11-ответ; тест Generators/test_ui_fps_overlap.gd).
	margin.add_theme_constant_override("margin_top", 38)
	margin.add_theme_constant_override("margin_bottom", 18)
	add_child(margin)

	var root_box := VBoxContainer.new()
	root_box.name = "RootBox"
	root_box.add_theme_constant_override("separation", 12)
	margin.add_child(root_box)

	root_box.add_child(_build_header())

	var main := HBoxContainer.new()
	main.name = "Main"
	main.size_flags_vertical = Control.SIZE_EXPAND_FILL
	main.add_theme_constant_override("separation", 16)
	root_box.add_child(main)

	main.add_child(_build_left_panel())
	main.add_child(_build_right_panel())

	# Галерея скинов — отдельная полоса СНИЗУ, а не модальное окно поверх
	# превью: раньше панель создания накрывала модель и её не было видно.
	_gallery_strip = _build_gallery_strip()
	root_box.add_child(_gallery_strip)

	_status = Label.new()
	_status.name = "Status"
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.custom_minimum_size = Vector2(0, 32)
	root_box.add_child(_status)

	_delete_dialog = load(DELETE_DIALOG_SCRIPT).new()
	_delete_dialog.connect("confirmed", _on_delete_confirm)
	_delete_dialog.connect("cancelled", _hide_delete)
	add_child(_delete_dialog)

func _build_preview(parent: Control) -> void:
	_preview = SubViewportContainer.new()
	_preview.name = "PreviewContainer"
	_preview.set_script(load(PREVIEW_SCRIPT))
	parent.add_child(_preview)

func _build_header() -> HBoxContainer:
	var header := HBoxContainer.new()
	header.name = "Header"
	header.add_theme_constant_override("separation", 12)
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
	back_btn.custom_minimum_size = Vector2(120, 36)
	back_btn.pressed.connect(_on_back_pressed)
	header.add_child(back_btn)
	return header

## Левая колонка — карточка с двумя взаимоисключающими блоками:
## список персонажей (`_list_box`) и форма создания (`_create_box`).
func _build_left_panel() -> PanelContainer:
	var panel := PanelContainer.new()
	panel.name = "LeftPanel"
	panel.custom_minimum_size = Vector2(320, 0)
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 14)
	margin.add_theme_constant_override("margin_right", 14)
	margin.add_theme_constant_override("margin_top", 14)
	margin.add_theme_constant_override("margin_bottom", 14)
	panel.add_child(margin)
	var box := VBoxContainer.new()
	box.name = "LeftBox"
	box.add_theme_constant_override("separation", 8)
	margin.add_child(box)

	_list_box = _build_list_box()
	box.add_child(_list_box)
	_create_box = _build_create_box()
	_create_box.visible = false
	box.add_child(_create_box)
	return panel

func _build_list_box() -> VBoxContainer:
	var box := VBoxContainer.new()
	box.name = "ListBox"
	box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 8)

	var list_lbl := Label.new()
	list_lbl.text = "Персонажи"
	list_lbl.add_theme_font_size_override("font_size", 18)
	box.add_child(list_lbl)

	_list = ItemList.new()
	_list.name = "CharacterList"
	_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_list.item_selected.connect(_on_item_selected)
	box.add_child(_list)

	_play_btn = Button.new()
	_play_btn.name = "PlayButton"
	_play_btn.text = "Играть"
	_play_btn.custom_minimum_size = Vector2(0, 44)
	_play_btn.pressed.connect(_on_play_pressed)
	box.add_child(_play_btn)

	var create_btn := Button.new()
	create_btn.name = "CreateButton"
	create_btn.text = "Создать персонажа"
	create_btn.custom_minimum_size = Vector2(0, 40)
	create_btn.pressed.connect(_show_create)
	box.add_child(create_btn)

	_delete_btn = Button.new()
	_delete_btn.name = "DeleteButton"
	_delete_btn.text = "Удалить"
	_delete_btn.custom_minimum_size = Vector2(0, 40)
	_delete_btn.pressed.connect(_show_delete)
	box.add_child(_delete_btn)
	return box

## Форма создания — отдельный компонент (CharacterCreateForm.gd).
## Раньше была модальным окном поверх превью и закрывала модель.
func _build_create_box() -> VBoxContainer:
	var form = load(CREATE_FORM_SCRIPT).new()
	form.visible = false
	form.submitted.connect(_on_create_confirm)
	form.cancelled.connect(_hide_create)
	return form

## Правая колонка — 3D-превью (главный элемент экрана) + подпись под ним.
func _build_right_panel() -> VBoxContainer:
	var right := VBoxContainer.new()
	right.name = "RightPanel"
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right.add_theme_constant_override("separation", 8)
	_build_preview(right)

	_info = Label.new()
	_info.name = "Info"
	_info.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_info.custom_minimum_size = Vector2(0, 48)
	right.add_child(_info)
	return right

## Галерея скинов — отдельный компонент (SkinGalleryStrip.gd): полоса снизу.
func _build_gallery_strip() -> PanelContainer:
	var strip = load(GALLERY_SCRIPT).new()
	strip.setup(_skins())
	strip.skin_picked.connect(_on_gallery_skin)
	_gallery_skin = String(strip.get_selected_skin())
	return strip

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
	_create_box.call("reset")
	_list_box.visible = false
	_create_box.visible = true
	_gallery_strip.visible = true
	# Превью показывает скин, который сейчас выбран в галерее.
	_gallery_skin = String(_gallery_strip.call("get_selected_skin"))
	if _gallery_skin != "":
		_show_skin(_gallery_skin)
		_set_info_skin(_gallery_skin)
	_create_box.call("focus_name")

func _hide_create() -> void:
	_create_box.visible = false
	_gallery_strip.visible = false
	_list_box.visible = true
	_restore_selected_preview()

## Вернуть превью и подпись к скину выбранного персонажа (после отмены создания).
func _restore_selected_preview() -> void:
	if _selected_id == "":
		return
	var c := _character(_selected_id)
	var sid := String(c.get("skin_id", ""))
	_show_skin(sid)
	if _info != null:
		var disp := String(_skin(sid).get("display_name", sid))
		_info.text = "%s\nСкин: %s" % [String(c.get("name", "")), disp]

func _on_gallery_skin(skin_id: String) -> void:
	_gallery_skin = skin_id
	_show_skin(skin_id)
	_set_info_skin(skin_id)

## Подпись под превью для скина из галереи (режим создания).
func _set_info_skin(skin_id: String) -> void:
	if _info == null:
		return
	var s := _skin(skin_id)
	var disp := String(s.get("display_name", skin_id))
	var desc := String(s.get("description", ""))
	_info.text = "%s\n%s" % [disp, desc]

func _on_create_confirm() -> void:
	var cs := _chars()
	if cs == null:
		_create_box.call("set_error", "Хранилище персонажей недоступно")
		return
	var name_text := String(_create_box.call("get_name_text"))
	var res = cs.call("create_character", name_text, _gallery_skin)
	if not (res is Dictionary):
		_create_box.call("set_error", "Внутренняя ошибка хранилища")
		return
	if not bool(res.get("ok", false)):
		_create_box.call("set_error", String(res.get("error", "Не удалось создать")))
		return
	var ch: Dictionary = res.get("character", {})
	_hide_create()
	_refresh_list(String(ch.get("id", "")))
	_set_status("Персонаж «%s» создан" % String(ch.get("name", "")), COL_OK)

func _show_delete() -> void:
	if _selected_id == "":
		return
	var c := _character(_selected_id)
	_delete_dialog.call("ask", String(c.get("name", "")))

func _hide_delete() -> void:
	_delete_dialog.visible = false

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
