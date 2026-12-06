extends StaticBody3D
## Непись-телепортер (19.11.26, верб. юзера): капсула у края карты; подходишь —
## значок «[Z] Телепорт» слева снизу экрана; по Z — окно телепорта со списком
## карт из MAPS (тот же функционал, что был у TeleportMenu по клавише I).
## Стоит на всех картах: MainArena, ProceduralArena, HellArena, RotmarshArena.

## Арбитр «в зоне СВОЙ игрок» — SSOT зон взаимодействия (баг t_0046).
const InteractTarget := preload("res://Logic/InteractTarget.gd")

const MAPS := [
	{"title": "Главная арена", "path": "res://Scenes/MainArena.tscn"},
	{"title": "Процедурная арена", "path": "res://Scenes/ProceduralArena.tscn"},
	{"title": "Ад", "path": "res://Scenes/HellArena.tscn"},
	# Q49 (22.11.26): карта «этажами» по Y — террасы/горы/ямы, стаи желе
	# (зелёные дружественные + красные агрессивные), грибы-батуты, руны.
	{"title": "Гнилодолье", "path": "res://Scenes/Rotmarsh.tscn"},
]

## t_0067: тяжёлые зависимости карты, которые раньше грузились ХОЛОДНЫМИ на
## main-потоке уже внутри новой сцены (первый кадр = фриз 543 ms, «серый экран»).
## Прогреваются в том же фоновом потоке ДО смены сцены.
const DEPS := {
	"res://Scenes/HellArena.tscn": [
		"res://Scenes/player.tscn",
		"res://Scenes/enemy_Demon_T_Wiezzorek.tscn",
		"res://Scenes/enemy_Ganfaul_M_Aure.tscn",
		"res://Scenes/enemy_Whiteclown_N_Hallin.tscn",
	],
}

## Держатель прогретых ресурсов: после load_threaded_get() ресурс обязан
## удерживаться ссылкой, иначе кэш его выгружает и первый load() в новой
## сцене снова холодный (замер: 375 ms против 31 ms).
static var PRELOADED := {}

var _prompt: CanvasLayer
var _dialog: CanvasLayer
var _dialog_open := false
var _player_near := false
var _changing := false
var _z_was := false

func _ready():
	# Q47 (21.11.26, верб. юзера «А вариант намного лучше»): капсула-монолит →
	# нейро-арка A (готическая разрушенная арка с рунами): шейдер-мембрана
	# «вихрь+туманность+звёзды», искры, свет, эмбиент-луп. Сборка визуала —
	# SSOT PortalArchVisual.gd, подъём за низ геометрии внутри компонента
	# (origin trellis-префаба не в подошве). Коллизия/Area3D/диалоги не тронуты.
	var arch = load("res://Graphics/PortalArchVisual.gd").new()
	arch.name = "PortalArch"
	arch.arch_prefab = load("res://Graphics/Environment/Props/portal_arch_a/portal_arch_a.tscn")
	arch.mask_type = 1
	arch.membrane_size_frac = Vector2(0.72, 0.84)
	arch.membrane_center_frac = Vector2(0.5, 0.43)
	arch.ambient_path = "res://Audio/SFX/neural_portal_ambient.res"
	add_child(arch)

	var cs := CollisionShape3D.new()
	var shape := CapsuleShape3D.new()
	shape.radius = 0.45
	shape.height = 2.0
	cs.shape = shape
	cs.position.y = 1.0
	add_child(cs)

	var area := Area3D.new()
	area.name = "Interact"
	var acs := CollisionShape3D.new()
	var sph := SphereShape3D.new()
	sph.radius = 3.5
	acs.shape = sph
	acs.position.y = 1.0
	area.add_child(acs)
	add_child(area)
	area.body_entered.connect(_on_body_entered)
	area.body_exited.connect(_on_body_exited)

	_prompt = _make_prompt()
	add_child(_prompt)
	_dialog = _make_dialog()
	add_child(_dialog)

func _on_body_entered(body: Node) -> void:
	# 04.12.26 (баг t_0046): здесь стояло `body.name == "Player"` — в сети
	# штатный PlayerSpawner удаляет и спавнит копии "Player_<peer_id>",
	# поэтому зона не срабатывала НИ У КОГО и Z не нажимался. Арбитр
	# (группа + local_control) берёт только СВОЕГО игрока — чужая марионетка
	# на моём экране подсказку не включает.
	if InteractTarget.is_local_player(body):
		_player_near = true

func _on_body_exited(body: Node) -> void:
	if InteractTarget.is_local_player(body):
		_player_near = false

func _physics_process(_delta: float) -> void:
	# Значок виден только рядом и при закрытом окне.
	_prompt.visible = _player_near and not _dialog_open
	if _changing:
		return
	# Ушли от непися с открытым окном — закрываем (мышь обратно в захват).
	if _dialog_open and not _player_near:
		_close_dialog()
		return
	# Z — гранцевый опрос (удержание не мигает открыто/закрыто). ЗАКРЫВАЕТ окно
	# тоже (фидбэк юзера 19.11.26: «окно через z не закрывается» — старое
	# условие «not _dialog_open» не пускало Z до закрытия окна). Фокус-гард
	# только на открытие: после клика по кнопке фокус у неё, а закрывать Z
	# должен всегда.
	var z_pressed := Input.is_key_pressed(KEY_Z)
	if z_pressed and not _z_was:
		if _dialog_open:
			_close_dialog()
		elif _player_near and get_viewport().gui_get_focus_owner() == null:
			_open_dialog()
	_z_was = z_pressed

## Значок «[Z] Телепорт» — слева снизу экрана (верб. юзера).
func _make_prompt() -> CanvasLayer:
	var layer := CanvasLayer.new()
	layer.name = "Prompt"
	layer.layer = 5
	layer.visible = false
	var panel := PanelContainer.new()
	panel.anchor_left = 0.0
	panel.anchor_top = 1.0
	panel.anchor_right = 0.0
	panel.anchor_bottom = 1.0
	panel.offset_left = 20
	panel.offset_top = -74
	panel.offset_right = 240
	panel.offset_bottom = -40
	var lbl := Label.new()
	lbl.text = "[Z] Телепорт"
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	panel.add_child(lbl)
	layer.add_child(panel)
	return layer

## Окно телепорта: список ТРЁХ карт (паттерн TeleportMenu: текущая карта — no-op).
func _make_dialog() -> CanvasLayer:
	var layer := CanvasLayer.new()
	layer.name = "Dialog"
	layer.layer = 20
	layer.visible = false
	var panel := Panel.new()
	panel.custom_minimum_size = Vector2(320, 240)
	panel.anchor_left = 0.5
	panel.anchor_top = 0.5
	panel.anchor_right = 0.5
	panel.anchor_bottom = 0.5
	panel.offset_left = -160
	panel.offset_top = -120
	panel.offset_right = 160
	panel.offset_bottom = 120
	layer.add_child(panel)

	var title := Label.new()
	title.text = "Телепорт"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.set_anchors_preset(Control.PRESET_TOP_WIDE)
	title.position.y = 14
	panel.add_child(title)

	var hint := Label.new()
	hint.text = "Закрыть — Z"
	hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hint.set_anchors_preset(Control.PRESET_TOP_WIDE)
	hint.position.y = 34
	hint.add_theme_font_size_override("font_size", 12)
	panel.add_child(hint)

	for i in MAPS.size():
		var btn := Button.new()
		btn.text = MAPS[i]["title"]
		btn.position = Vector2(60, 70 + i * 48)
		btn.custom_minimum_size = Vector2(200, 40)
		btn.pressed.connect(_go.bind(MAPS[i]["path"]))
		panel.add_child(btn)
	return layer

func _open_dialog() -> void:
	_dialog_open = true
	_dialog.visible = true
	# Группа-флаг для гварда капчура мыши в PlayerController (Q24/Q27): клик
	# мимо окна при открытом диалоге не должен уходить в захват мира.
	add_to_group("npc_dialog_open")
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

func _close_dialog() -> void:
	_dialog_open = false
	_dialog.visible = false
	remove_from_group("npc_dialog_open")
	# МЫШЬ ССОТ v2 (docs/ui_input_rules.md): закрытие UI возвращает мышь в
	# игру (вердикт юзера 19.11.26: ушли от непися / Z / телепорт — курсор
	# сразу обратно в захват, без «кликни в мир»).
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

## Смена сцены с защитой от петли регенераций (паттерн TeleportMenu 17.11.26:
## телепорт на текущую карту — no-op; дебаунс до факта смены сцены).
func _go(path: String) -> void:
	if _changing:
		return
	var cur := get_tree().current_scene
	if cur and cur.scene_file_path == path:
		_close_dialog()
		return
	_changing = true
	_close_dialog()
	# КОРЕНЬ (t_0053): раньше здесь был синхронный change_scene_to_file на main
	# thread — окно «Ад» вешало кадр на всю загрузку+парсинг+импорт тяжёлой
	# сцены (серый экран, ввод мёртв, _changing залипал навсегда при сбое).
	# Теперь: фоновая загрузка (main thread живёт), оверлей прогресса, и
	# гарантированный откат флага при любом статусе кроме LOADED.
	var req := ResourceLoader.load_threaded_request(path, "PackedScene", true)
	if req != OK:
		push_error("NPCTeleporter: load_threaded_request '%s' failed err=%d" % [path, req])
		_changing = false
		return
	# t_0067: прогреваем ЗАВИСИМЫЕ ресурсы сцены в том же фоновом потоке.
	# Без этого первый кадр после смены сцены сам грузит player.tscn и скины
	# врагов на main-потоке: замер до фикса — player 355 ms, скины 454 ms
	# (итого фриз 543 ms = «серый экран» владельца).
	var warmed := 0
	for dep in DEPS.get(path, []):
		if ResourceLoader.load_threaded_request(dep, "", true) == OK:
			warmed += 1
		else:
			push_warning("NPCTeleporter: dep '%s' не запрошен (ошибка прогрева)" % dep)
	if warmed > 0:
		print("NPCTeleporter: прогреваю %d зависимых ресурсов для '%s'" % [warmed, path])
	_transition(path)

## Асинхронный переход: кадры крутятся, юзер видит прогресс, ввод не блокируется.
## Любой сбой → лог + снятие оверлея + _changing=false (телепорт остаётся живым).
func _transition(path: String) -> void:
	var overlay := _make_transition_overlay()
	var guard := 0
	var deps: Array = DEPS.get(path, [])
	var pending: Array = []
	while guard < 3600:
		guard += 1
		await get_tree().process_frame
		if not is_inside_tree():
			return
		# Сцена и все зависимости должны быть готовы до смены — иначе
		# холодный load ляжет на первый кадр новой сцены (корень t_0067).
		pending.clear()
		for p in [path] + deps:
			var st := ResourceLoader.load_threaded_get_status(p)
			if st == ResourceLoader.THREAD_LOAD_LOADED:
				continue
			if st == ResourceLoader.THREAD_LOAD_IN_PROGRESS:
				pending.append(p)
				continue
			push_error("NPCTeleporter: threaded load '%s' status=%d" % [p, st])
			overlay.queue_free()
			_changing = false
			return
		if pending.is_empty():
			break
	if guard >= 3600:
		push_error("NPCTeleporter: threaded load '%s' timeout, ждём %s" % [path, str(pending)])
		overlay.queue_free()
		_changing = false
		return
	# Тянем зависимости из кэша — теперь они горячие для первой сцены.
	# t_0067: держим ссылки в PRELOADED, иначе ресурс выгружается и первый
	# load() в HellArena снова холодный (замер: 375 ms против 31 ms в повторном
	# прогоне с тёплым кэшем — т.е. дорогая именно загрузка, не instantiate).
	for dep in deps:
		var res = ResourceLoader.load_threaded_get(dep)
		if res == null:
			push_error("NPCTeleporter: dep '%s' не получен после прогрева" % dep)
		else:
			PRELOADED[dep] = res
	var packed = ResourceLoader.load_threaded_get(path)
	if packed == null:
		push_error("NPCTeleporter: load_threaded_get '%s' returned null" % path)
		overlay.queue_free()
		_changing = false
		return
	overlay.queue_free()
	var err := get_tree().change_scene_to_packed(packed)
	if err != OK:
		push_error("NPCTeleporter: change_scene_to_packed '%s' failed err=%d" % [path, err])
	# Сцена сменилась — этот узел уже вне дерева; флаг нужен только если
	# переход не состоялся, чтобы диалог не умер навсегда.
	if is_inside_tree():
		_changing = false

## Оверлей «Переход...» слоя 100: единственный визуальный признак того, что
## игра жива во время фоновой загрузки (серый экран без него = нет кадра).
func _make_transition_overlay() -> CanvasLayer:
	var layer := CanvasLayer.new()
	layer.layer = 100
	add_child(layer)
	var panel := PanelContainer.new()
	panel.set_anchors_preset(Control.PRESET_CENTER)
	var label := Label.new()
	label.text = "Переход..."
	label.custom_minimum_size = Vector2(260.0, 48.0)
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	panel.add_child(label)
	layer.add_child(panel)
	return layer
