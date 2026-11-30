extends CanvasLayer
## HUD-индикатор PvP-зоны (07-ответ спеца, B.9).
## Показывает «ВЫ В PVP» внутри арены и обратный отсчёт grace «ВЫХОД ИЗ PVP:
## N.Nс» после выхода. Живёт автолоадом по образцу FpsCounter: на всех картах
## поверх HUD, на headless ничего не рисует.
##
## Источник истины — PvpZones (серверное время): опрос grace_left_ms раз в
## кадр дешевле, чем рассинхрон HUD с арбитром урона.

const TEXT_INSIDE := "ВЫ В PVP"
const COLOR_INSIDE := Color(1.0, 0.35, 0.3, 0.95)
const COLOR_GRACE := Color(1.0, 0.8, 0.25, 0.95)

var label: Label
var _pz: Node = null

func _ready() -> void:
	layer = 100
	process_mode = Node.PROCESS_MODE_ALWAYS
	label = Label.new()
	label.position = Vector2(12, 34)  # под строкой FPS/PING (FpsCounter: y=8)
	label.add_theme_font_size_override("font_size", 18)
	label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	label.add_theme_constant_override("outline_size", 5)
	label.visible = false
	add_child(label)
	_pz = get_node_or_null("/root/PvpZones")

func _process(_delta: float) -> void:
	if label == null or _pz == null or not is_instance_valid(_pz):
		return
	var pid := _local_peer()
	if bool(_pz.call("is_peer_inside", pid)):
		label.visible = true
		label.text = TEXT_INSIDE
		label.add_theme_color_override("font_color", COLOR_INSIDE)
		return
	var left := int(_pz.call("grace_left_ms", pid))
	if left > 0:
		label.visible = true
		label.text = "ВЫХОД ИЗ PVP: %.1fс" % (float(left) / 1000.0)
		label.add_theme_color_override("font_color", COLOR_GRACE)
	else:
		label.visible = false

func _local_peer() -> int:
	# В -s-пробах у SceneTree нет multiplayer — только у root (факт 29.11).
	var tree := get_tree()
	if tree == null or tree.root == null or tree.root.multiplayer == null:
		return 1
	if tree.root.multiplayer.multiplayer_peer == null:
		return 1
	return tree.root.multiplayer.get_unique_id()
