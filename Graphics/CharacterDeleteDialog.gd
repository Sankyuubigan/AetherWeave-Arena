extends Control
## Модальное подтверждение удаления персонажа (маленькое окно по центру).
##
## Оставлено модальным осознанно: это короткий вопрос «удалить?», а не форма
## с галереей — превью он не закрывает надолго.
## Вынесено из CharacterSelect.gd (правило проекта: ≤500 строк на файл).

signal confirmed
signal cancelled

var _label: Label

func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	visible = false
	_build()

## Показать диалог для персонажа с именем `char_name`.
func ask(char_name: String) -> void:
	if _label != null:
		_label.text = "Удалить персонажа «%s»? Это необратимо." % char_name
	visible = true

func _build() -> void:
	var dim := ColorRect.new()
	dim.name = "Dim"
	dim.color = Color(0, 0, 0, 0.65)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(dim)

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var panel := PanelContainer.new()
	panel.name = "DeletePanel"
	panel.custom_minimum_size = Vector2(400, 0)
	center.add_child(panel)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 16)
	margin.add_theme_constant_override("margin_right", 16)
	margin.add_theme_constant_override("margin_top", 14)
	margin.add_theme_constant_override("margin_bottom", 14)
	panel.add_child(margin)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	margin.add_child(box)

	_label = Label.new()
	_label.name = "DeleteLabel"
	_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(_label)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	var yes_btn := Button.new()
	yes_btn.name = "ConfirmDelete"
	yes_btn.text = "Удалить"
	yes_btn.custom_minimum_size = Vector2(0, 40)
	yes_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	yes_btn.pressed.connect(func(): confirmed.emit())
	row.add_child(yes_btn)
	var no_btn := Button.new()
	no_btn.name = "CancelDelete"
	no_btn.text = "Отмена"
	no_btn.custom_minimum_size = Vector2(0, 40)
	no_btn.pressed.connect(func(): cancelled.emit())
	row.add_child(no_btn)
	box.add_child(row)
