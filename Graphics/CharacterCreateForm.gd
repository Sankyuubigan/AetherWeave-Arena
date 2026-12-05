extends VBoxContainer
## Форма создания персонажа (левая колонка экрана выбора).
##
## Раньше жила в модальном окне поверх 3D-превью и закрывала модель.
## Теперь это обычный блок левой колонки: список персонажей и форма
## переключаются по видимости, превью справа остаётся видимым целиком.
## Вынесено из CharacterSelect.gd (правило проекта: ≤500 строк на файл).

signal submitted
signal cancelled

const COL_ERR := Color(1, 0.4, 0.4)
const COL_INFO := Color(0.8, 0.9, 1)

var _name_edit: LineEdit
var _error: Label

func _ready() -> void:
	_build()

func get_name_text() -> String:
	return _name_edit.text if _name_edit != null else ""

func set_error(text: String) -> void:
	if _error != null:
		_error.text = text

## Очистить поля перед новым открытием формы.
func reset() -> void:
	if _error != null:
		_error.text = ""
	if _name_edit != null:
		_name_edit.text = ""

func focus_name() -> void:
	if _name_edit != null:
		_name_edit.grab_focus()

func _build() -> void:
	name = "CreateBox"
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_theme_constant_override("separation", 8)

	var title := Label.new()
	title.text = "Новый персонаж"
	title.add_theme_font_size_override("font_size", 18)
	add_child(title)

	var name_lbl := Label.new()
	name_lbl.text = "Имя"
	add_child(name_lbl)

	_name_edit = LineEdit.new()
	_name_edit.name = "NameEdit"
	_name_edit.placeholder_text = "Например, Аэлита"
	_name_edit.max_length = 24
	_name_edit.text_submitted.connect(func(_t: String): submitted.emit())
	add_child(_name_edit)

	var hint := Label.new()
	hint.text = "Скин выбирается в полосе внизу экрана — превью справа."
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.modulate = COL_INFO
	add_child(hint)

	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(spacer)

	_error = Label.new()
	_error.name = "CreateError"
	_error.modulate = COL_ERR
	_error.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	add_child(_error)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	var ok_btn := Button.new()
	ok_btn.name = "ConfirmCreate"
	ok_btn.text = "Создать"
	ok_btn.custom_minimum_size = Vector2(0, 40)
	ok_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ok_btn.pressed.connect(func(): submitted.emit())
	row.add_child(ok_btn)
	var cancel_btn := Button.new()
	cancel_btn.name = "CancelCreate"
	cancel_btn.text = "Отмена"
	cancel_btn.custom_minimum_size = Vector2(0, 40)
	cancel_btn.pressed.connect(func(): cancelled.emit())
	row.add_child(cancel_btn)
	add_child(row)
