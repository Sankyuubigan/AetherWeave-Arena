extends PanelContainer
## Полоса галереи скинов для экрана выбора персонажа.
##
## Отдельная строка ВНИЗУ экрана, а не модальное окно поверх 3D-превью:
## раньше панель создания накрывала модель и выбранного скина не было видно.
## Вынесено из CharacterSelect.gd (правило проекта: ≤500 строк на файл).

signal skin_picked(skin_id: String)

const COLUMNS := 4

var _grid: GridContainer
var _group: ButtonGroup
var _selected := ""

## Построить полосу по реестру скинов (массив словарей id/display_name/description).
func setup(skins: Array) -> void:
	_build()
	_fill(skins)

## id скина, выбранного в галерее ("" если реестр пуст).
func get_selected_skin() -> String:
	return _selected

func _build() -> void:
	name = "SkinGallery"
	visible = false
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 14)
	margin.add_theme_constant_override("margin_right", 14)
	margin.add_theme_constant_override("margin_top", 10)
	margin.add_theme_constant_override("margin_bottom", 10)
	add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	margin.add_child(box)

	var lbl := Label.new()
	lbl.text = "Скин"
	lbl.add_theme_font_size_override("font_size", 16)
	box.add_child(lbl)

	_grid = GridContainer.new()
	_grid.name = "SkinGrid"
	_grid.columns = COLUMNS
	_grid.add_theme_constant_override("h_separation", 8)
	_grid.add_theme_constant_override("v_separation", 8)
	box.add_child(_grid)
	_group = ButtonGroup.new()

func _fill(skins: Array) -> void:
	var first := true
	for s in skins:
		var sid := String(s.get("id", ""))
		var b := Button.new()
		b.name = "Skin_" + sid
		b.text = String(s.get("display_name", sid))
		b.tooltip_text = String(s.get("description", ""))
		b.toggle_mode = true
		b.button_group = _group
		b.custom_minimum_size = Vector2(0, 44)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.pressed.connect(func(): _on_pressed(sid))
		_grid.add_child(b)
		if first:
			b.button_pressed = true
			_selected = sid
			first = false

func _on_pressed(skin_id: String) -> void:
	_selected = skin_id
	skin_picked.emit(skin_id)
