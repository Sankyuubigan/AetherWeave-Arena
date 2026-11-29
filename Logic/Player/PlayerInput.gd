extends Node
## Единственный слушатель ввода локального игрока (спец 05-ответ, В1/В3).
## Живёт в LocalPlayerRig/PlayerInput, создаётся ТОЛЬКО для local_control
## (PlayerBuilder): у марионетки этого узла нет вообще, плюс сама марионетка
## гасится тройкой set_process_*input*(false) — defense in depth.
##
## Слои ввода (В3.3): вращение мыши — сырой _input (STOP-контрол под
## виртуальным курсором съедает motion до _unhandled_input — камера «умирала»,
## см. Q24); геймплейные бинды (захват ЛКМ, Esc) — _unhandled_input.
## Esc-отмена стойки переехала сюда из StanceComponent._unhandled_input:
## ввод — локальный слой, логика стойки — публичный метод exit_stance("cancel").

var player: Node = null    # PlayerController, ставит PlayerBuilder
var _cam_rig: Node = null  # PlayerCameraRig, ставит PlayerBuilder

## ФИКС 1 (06-ответ спеца 28.11): накопитель yaw от мыши — ЕДИНСТВЕННЫЙ
## источник поворота. Раньше apply_mouse_motion крутил ТЕЛО (player.rotate_y),
## но netfox каждый физкадр перезаписывает rotation.y серверным state ДО
## _capture_input — вклад мыши терялся, у клиента камера «не двигалась
## влево/вправо» (pitch жил, т.к. хранится в CameraRig вне netfox). Тело
## повернёт _simulate из proxy.yaw; CameraRig берёт yaw отсюда же (нулевой
## лаг рендера, ФИКС 1.7).
var input_yaw: float = 0.0
var _yaw_initialized: bool = false

## Одноразовая инициализация «при спавне»: первый кадр вращения и первый
## сбор ввода идут уже после постановки в дерево, когда rotation.y финален
## (спавн-код тело не вращает). Ленивость — потому что PlayerInput строится
## PlayerBuilder'ом ПОСЛЕ _ready игрока.
func _init_yaw_once() -> void:
    if _yaw_initialized or player == null or not is_instance_valid(player):
        return
    input_yaw = player.rotation.y
    _yaw_initialized = true

## Мини-аксессор для CameraRig (ФИКС 1.7) и проб: не лезть в поле напрямую.
func get_input_yaw() -> float:
    _init_yaw_once()
    return input_yaw

func _input(event: InputEvent) -> void:
    if player == null or not player.local_control:
        return
    if Input.get_mouse_mode() != Input.MOUSE_MODE_CAPTURED:
        return
    if event is InputEventMouseMotion:
        apply_mouse_motion(event.relative)

## Публичная точка вращения (гейт probe_net_input_isolation зовёт напрямую:
## в headless у Input нет реального захвата мыши).
func apply_mouse_motion(rel: Vector2) -> void:
    if player == null or not is_instance_valid(player):
        return
    # ФИКС 1 (06-ответ): НИКАКОГО player.rotate_y — мышь пишет только угол.
    # Тело повернёт _simulate (rotation.y = proxy.yaw) на сим-тике netfox.
    _init_yaw_once()
    input_yaw = wrapf(input_yaw - rel.x * player.mouse_sensitivity, -PI, PI)
    # Pitch — только в скаляр (см. PlayerCameraRig): rotate_x по узлу в
    # Фазе 1 работал по маппнутому базису и инвертировал управление.
    if _cam_rig != null:
        _cam_rig.apply_mouse(rel.y, player.mouse_sensitivity)

func _unhandled_input(event: InputEvent) -> void:
    if player == null or not player.local_control:
        return
    # Клик по пустому месту (GUI его не съел) = захват мыши. Клик по живому
    # GUI-контролу (F2, карточки телепорта, HUD-слоты) до сюда не доходит.
    if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT \
            and event.pressed:
        if Input.get_mouse_mode() != Input.MOUSE_MODE_CAPTURED and not _gui_blocks_capture():
            Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
        return
    if event.is_action_pressed("ui_cancel"):
        Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
    _handle_escape(event)

## Esc-отмена активной стойки. UI-гард: открытое окно само обрабатывает Esc —
## стойку не трогаем (ССОТ ui_input_rules: UI открыто = игра в стороне).
func _handle_escape(event: InputEvent) -> void:
    if not (event is InputEventKey):
        return
    if not event.pressed or event.echo:
        return
    if event.keycode != KEY_ESCAPE:
        return
    if _ui_open():
        return
    var stance = player.get_node_or_null("StanceComponent")
    if stance != null and bool(stance.get("is_active")) \
            and stance.has_method("exit_stance"):
        stance.exit_stance("cancel")

## true, если клик должен уйти в UI, а не в захват мыши: открыто меню
## (скилл-меню игрока, F2-настройки, сетевое меню F3) или диалог
## непися-телепортера (группа npc_dialog_open). Hovered-эвристики не нужны:
## клик по живому контролу сам не дойдёт до _unhandled_input.
func _gui_blocks_capture() -> bool:
    var menu = player.get_node_or_null("SkillMenu")
    if menu and menu.is_open:
        return true
    var ui = get_node_or_null("/root/SettingsMenu")
    if ui and ui.get("is_open"):
        return true
    var forge = get_node_or_null("/root/SkillForgeWindow")
    if forge and forge.get("is_open"):
        return true
    # Сетевое меню (F3, Фаза 1): ввод IP требует курсора.
    var net_menu = get_node_or_null("/root/NetMenu")
    if net_menu and net_menu.get("is_open"):
        return true
    # Окно обновлений (F9,UpdaterMenu): кнопки требуют курсора.
    var upd_menu = get_node_or_null("/root/UpdaterMenu")
    if upd_menu and upd_menu.get("is_open"):
        return true
    # Окно телепортера-непися (NPCTeleporter живёт в сцене, не autoload):
    # группа-флаг ставится/снимается в _open_dialog/_close_dialog.
    if get_tree().get_first_node_in_group("npc_dialog_open"):
        return true
    return false

## true, если открыто окно, живущее на Esc (для отмены стойки). Паритет с
## удалённым StanceComponent._ui_open: SkillMenu ребёнок игрока + автолоады.
func _ui_open() -> bool:
    var menu = player.get_node_or_null("SkillMenu")
    if menu != null and menu.get("is_open") == true:
        return true
    for path in ["/root/SkillForgeWindow", "/root/SettingsMenu"]:
        var w = get_node_or_null(path)
        if w != null and w.get("is_open") == true:
            return true
    return false
