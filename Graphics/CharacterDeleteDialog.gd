extends CanvasLayer
## Модальное подтверждение удаления персонажа (маленькое окно по центру).
##
## Оставлено модальным осознанно: это короткий вопрос «удалить?», а не форма
## с галереей — превью он не закрывает надолго.
## Вынесено из CharacterSelect.gd (правило проекта: ≤500 строк на файл).
##
## 14.12.26 (жалоба владельца): диалог был в углу, прозрачный, поверх него
## торчал FPS/PING. Причины (замерено пробой temp/probe_dialog):
## 1) set_anchors_preset(FULL_RECT) без keep_offsets сохранял нулевой размер
##    свежесозданного Control (offsets −1280/−720) — Dim/Center схлопывались;
## 2) у PanelContainer не было явного стиля — дефолтная тема даёт alpha 0.6;
## 3) обычный Control рисуется ниже автолоада FpsCounter (CanvasLayer 100).
## Фикс: сам диалог — CanvasLayer со слоем 101 (Dim перекрывает оверлей),
## дети на весь вьюпорт с явными нулевыми offsets, панель — непрозрачный
## StyleBoxFlat. Публичный API прежний: confirmed/cancelled, ask(), visible.

signal confirmed
signal cancelled

## Слой выше FpsCounter (Graphics/FpsCounter.gd, layer=100).
const LAYER := 101

var _label: Label

func _ready() -> void:
	layer = LAYER
	visible = false
	# Скрытие диалога снаружи (CharacterSelect._hide_delete ставит visible=false)
	# обязано вернуть FpsCounter: слушаем собственное visibility_changed.
	visibility_changed.connect(_on_visibility_changed)
	_build()

## Показать диалог для персонажа с именем `char_name`.
func ask(char_name: String) -> void:
	if _label != null:
		_label.text = "Удалить персонажа «%s»? Это необратимо." % char_name
	visible = true
	_set_fps_modal_hidden(true)

func _on_visibility_changed() -> void:
	if not visible:
		_set_fps_modal_hidden(false)

## FpsCounter (автолоад, слой 100) сам прячется на время модалки: Dim с
## alpha=0.65 белый FPS/PING не скрывает, а лишь приглушает (t_0178, 11-ответ).
func _set_fps_modal_hidden(hidden: bool) -> void:
	var fps := get_tree().root.find_child("FpsCounter", true, false)
	if fps != null and fps.has_method("set_modal_hidden"):
		fps.call("set_modal_hidden", hidden)

## Полный rect вьюпорта: preset + явные offsets 0 (иначе keep_offsets=false
## сохраняет текущий — нулевой у свежесозданного узла — размер).
func _full_rect(c: Control) -> void:
	c.set_anchors_preset(Control.PRESET_FULL_RECT, true)
	c.offset_left = 0.0
	c.offset_top = 0.0
	c.offset_right = 0.0
	c.offset_bottom = 0.0

func _build() -> void:
	var dim := ColorRect.new()
	dim.name = "Dim"
	dim.color = Color(0, 0, 0, 0.65)
	_full_rect(dim)
	add_child(dim)

	var center := CenterContainer.new()
	_full_rect(center)
	add_child(center)

	var panel := PanelContainer.new()
	panel.name = "DeletePanel"
	panel.custom_minimum_size = Vector2(400, 0)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.13, 0.14, 0.19, 1.0)
	style.border_color = Color(0.55, 0.60, 0.72, 1.0)
	style.set_border_width_all(1)
	style.set_corner_radius_all(8)
	style.shadow_color = Color(0, 0, 0, 0.55)
	style.shadow_size = 12
	style.shadow_offset = Vector2(0, 4)
	panel.add_theme_stylebox_override("panel", style)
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
