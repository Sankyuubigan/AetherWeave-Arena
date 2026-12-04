extends RefCounted
class_name PlayerBuilder
## Сборка копий игрока по ТРЁХСЛОЙНОЙ границе (спец 05- ответ, поправка 1).
##
##   СЛОЙ 1 — ТОЛЬКО локальному (local_control): ввод LocalPlayerRig/PlayerInput,
##            камера (SpringArm/Camera3D + PlayerCameraRig), HUD, ActionBar,
##            SkillMenu, AimAssist, BardFlowUI, BardGrooveUI.
##   СЛОЙ 2 — всем видимым (не dedicated server): Ragdoll, ManaStanceVFX,
##            AcousticBarrierVFX — иначе купол врага-барда был бы невидим.
##   СЛОЙ 3 — всем (логика, серверу обязательна): StanceComponent,
##            BardFlowComponent, BardGrooveComponent.
##
## Один префаб player.tscn (В4), условная сборка кодом. Марионетке: camera.current
## = false → spring_arm.queue_free() + тройка set_process_*input*(false);
## локальному — camera.make_current() (В2: у Camera3D НЕТ .enabled — только
## .current / make_current() / clear_current()).
## Гейт: probe_net_input_isolation.

const SCRIPT_PLAYER_INPUT := "res://Logic/Player/PlayerInput.gd"
const SCRIPT_LOCAL_RIG := "res://Logic/Player/LocalPlayerRig.gd"
const SCRIPT_CAM_RIG := "res://Logic/Player/PlayerCameraRig.gd"
const SCRIPT_STANCE := "res://Logic/StanceComponent.gd"
const SCRIPT_BARD_FLOW := "res://Logic/BardFlowComponent.gd"
const SCRIPT_BARD_GROOVE := "res://Logic/BardGrooveComponent.gd"
const SCRIPT_RAGDOLL := "res://Graphics/RagdollComponent.gd"
const SCRIPT_MANA_VFX := "res://Graphics/ManaStanceVFX.gd"
const SCRIPT_DOME_VFX := "res://Graphics/AcousticBarrierVFX.gd"
const SCRIPT_INPUT_PROXY := "res://Logic/Player/NetInputProxy.gd"
const SKIN_SCENE := "res://Scenes/Skins/player_skin_%s.tscn"


## Точка входа: вызвать ИЗ PlayerController._ready ПОСЛЕ заполнения
## unlocked_skills и восстановления PlayerSession (порядок важен для
## сетевого лоадаута, но builder сам по себе его не читает).
static func build(player: Node) -> void:
    # ── СЛОЙ 2 (мир): рэгдолл + мировые VFX — всем видимым копиям ────────
    # «не headless» в терминах спеца = не dedicated-сервер: в headless-пробах
    # (is_dedicated_server() == false) VFX создаётся — пробы его и проверяют.
    if not NetRole.is_dedicated_server():
        _ensure_ragdoll(player)
        _ensure_mana_vfx(player)
        _ensure_dome_vfx(player)

    # ── СЛОЙ 3 (логика): всем — серверу обязательна ──────────────────────
    _ensure_stance(player)
    _ensure_bard_flow(player)
    _ensure_bard_groove(player)

    # ── СЕТЬ (только в сетевой игре): rollback-синхронизация движения ────
    _ensure_net_sync(player)

    # ── СЛОЙ 1 (локальный) + камера ──────────────────────────────────────
    if bool(player.get("local_control")):
        _setup_camera_local(player)
        _ensure_local_ui(player)
        _ensure_input_rig(player)
    else:
        _setup_camera_puppet(player)


## Локальный: PlayerCameraRig (пивот/фазы порталов) + явный make_current().
## Спавн по roster [1,2] вводит марионетку в дерево ПЕРВОЙ, её камера
## автоматически становится current — make_current() забирает рендер назад.
static func _setup_camera_local(player: Node) -> void:
    var spring_arm = player.get("spring_arm")
    var camera = player.get("camera")
    if spring_arm == null or camera == null:
        return
    if player.get_node_or_null("CameraRig") == null:
        var rig: Node = load(SCRIPT_CAM_RIG).new()
        rig.name = "CameraRig"
        player.add_child(rig)
        rig.bind(player, spring_arm, camera)
        player.set("_cam_rig", rig)
        player.set("_arm_mask", rig.arm_mask)
    camera.make_current()


## Марионетка: камера не нужна. Порядок спеца (В2): снять current ДО
## освобождения, потом spring_arm целиком. Плюс defense in depth (В3):
## тройка set_process_*input*(false) на корне марионетки — у неё и так
## нет input-узлов, но гард бесплатен и вечен.
static func _setup_camera_puppet(player: Node) -> void:
    var camera = player.get("camera")
    if camera != null:
        camera.current = false
    var spring_arm = player.get("spring_arm")
    if spring_arm != null:
        spring_arm.queue_free()
    player.set("spring_arm", null)
    player.set("camera", null)
    player.set_process_input(false)
    player.set_process_unhandled_input(false)
    player.set_process_unhandled_key_input(false)


## HUD + UI живых кнопок. Всё — дети корня игрока (get_parent()-граф),
## создаются строго при local_control.
static func _ensure_local_ui(player: Node) -> void:
    if player.has_method("setup_hud"):
        player.setup_hud()

    if player.get_node_or_null("SkillMenu") == null:
        player.add_child(preload("res://Graphics/SkillMenu.gd").new())

    if player.get_node_or_null("ActionBar") == null:
        var action_bar = preload("res://Graphics/ActionBar.gd").new()
        player.add_child(action_bar)

    if player.get_node_or_null("AimAssist") == null:
        var aim_assist := Node.new()
        aim_assist.name = "AimAssist"
        aim_assist.set_script(load("res://Logic/AimAssistComponent.gd"))
        player.add_child(aim_assist)

    if player.get_node_or_null("BardFlowUI") == null:
        var flow_ui = preload("res://Graphics/BardFlowUI.gd").new()
        flow_ui.name = "BardFlowUI"
        player.add_child(flow_ui)

    if player.get_node_or_null("BardGrooveUI") == null:
        var groove_ui = preload("res://Graphics/BardGrooveUI.gd").new()
        groove_ui.name = "BardGrooveUI"
        player.add_child(groove_ui)


## Единственный input-узел — PlayerInput в контейнере LocalPlayerRig.
static func _ensure_input_rig(player: Node) -> void:
    if player.get_node_or_null("LocalPlayerRig") != null:
        return
    var rig := Node.new()
    rig.name = "LocalPlayerRig"
    rig.set_script(load(SCRIPT_LOCAL_RIG))
    var inp := Node.new()
    inp.name = "PlayerInput"
    inp.set_script(load(SCRIPT_PLAYER_INPUT))
    rig.add_child(inp)
    player.add_child(rig)
    inp.set("player", player)
    inp.set("_cam_rig", player.get("_cam_rig"))


static func _ensure_stance(player: Node) -> void:
    if player.get_node_or_null("StanceComponent") != null:
        return
    var stance_comp := Node.new()
    stance_comp.name = "StanceComponent"
    stance_comp.set_script(load(SCRIPT_STANCE))
    player.add_child(stance_comp)


static func _ensure_bard_flow(player: Node) -> void:
    if player.get_node_or_null("BardFlowComponent") != null:
        return
    var bard_comp := Node.new()
    bard_comp.name = "BardFlowComponent"
    bard_comp.set_script(load(SCRIPT_BARD_FLOW))
    player.add_child(bard_comp)


static func _ensure_bard_groove(player: Node) -> void:
    if player.get_node_or_null("BardGrooveComponent") != null:
        return
    var groove_comp := Node.new()
    groove_comp.name = "BardGrooveComponent"
    groove_comp.set_script(load(SCRIPT_BARD_GROOVE))
    player.add_child(groove_comp)


## Рэгдолл-смерть игрока (QUEUE Q26, фидбэк юзера 19.11.26: «перс просто
## исчезает, рэгдола нет»). Слой 2 — у ВСЕХ видимых копий: смерть чужого
## игрока тоже должна показывать куклу.
static func _ensure_ragdoll(player: Node) -> void:
    if player.get_node_or_null("Ragdoll") != null:
        return
    var rag := Node.new()
    rag.name = "Ragdoll"
    rag.set_script(load(SCRIPT_RAGDOLL))
    rag.set("tint", Color(0.85, 0.9, 1.0))
    player.add_child(rag)


## Вход-вайб стойки «Концентрация маны» (Q16 Шаг 2): вспышка у кулаков.
## Слой 2 — у всех видимых: чужая стойка тоже видна.
static func _ensure_mana_vfx(player: Node) -> void:
    if player.get_node_or_null("ManaStanceVFX") != null:
        return
    var vfx_comp := Node.new()
    vfx_comp.name = "ManaStanceVFX"
    vfx_comp.set_script(load(SCRIPT_MANA_VFX))
    player.add_child(vfx_comp)


## «Поток Гармонии» (Q16 Шаг 7): купол-барьер + дуги вокруг прицела.
## Слой 2 — у всех видимых (спец: иначе в PvP купол барда-врага невидим).
static func _ensure_dome_vfx(player: Node) -> void:
    if player.get_node_or_null("AcousticBarrierVFX") != null:
        return
    var dome_vfx = preload(SCRIPT_DOME_VFX).new()
    dome_vfx.name = "AcousticBarrierVFX"
    player.add_child(dome_vfx)


## Серверно-авторитетное движение (netfox, C-блок; спец 05-ответ).
## NetInputProxy создаётся ВСЕГДА (в оффлайне — просто держатель ввода для
## _simulate, единого кода симуляции на всех ролях). Rollback-обвязка —
## только в сетевой игре (Insight netfox):
##   клиент шлёт ВВОД (NetInputProxy, только серверу),
##   сервер симулирует и рассылает СОСТОЯНИЕ (position/rotation/velocity/
##   net_on_floor), клиент предсказывает своего (enable_prediction).
## Authority: у корня игрока — сервер (state-owned, дефолт 1), у прокси —
## владеющий пир (input-owned). Марионетке на клиенте ставим TickInterpolator —
## рендер между сетевыми тиками (позицию она не симулирует сама).
static func _ensure_net_sync(player: Node) -> void:
    if player.get_node_or_null("NetInputProxy") == null:
        var proxy: Node = load(SCRIPT_INPUT_PROXY).new()
        proxy.name = "NetInputProxy"
        var peer_id := int(player.get("net_peer_id"))
        if peer_id > 0:
            proxy.set_multiplayer_authority(peer_id)
        player.add_child(proxy)

    if NetRole.is_offline():
        return

    if player.get_node_or_null("RollbackSynchronizer") == null:
        # Скриптовый класс: ClassDB.instantiate не видит class_name GDScript —
        # только load().new().
        var rs: Node = load("res://addons/netfox/rollback/rollback-synchronizer.gd").new()
        rs.name = "RollbackSynchronizer"
        rs.set("root", player)
        rs.set("state_properties", [
            # ФИКС 1.6 (06-ответ): yaw в стейте. Спец предлагал саб-свойство
            # ".:rotation:y" — netfox его НЕ поддерживает: PropertyEntry.is_valid()
            # сравнивает полный путь "rotation:y" со списком свойств узла и режет
            # (ловили warning'ом «Invalid property path»). Едем полным Vector3 —
            # pitch/roll тела всегда 0, само значение yaw пишет _simulate из
            # proxy.yaw (ФИКС 1.1), так что семантика ФИКС 1 сохранена.
            ".:position", ".:rotation", ".:velocity", ".:net_on_floor",
        ] as Array[String])
        rs.set("input_properties", [
            "NetInputProxy:move_dir", "NetInputProxy:space", "NetInputProxy:yaw",
        ] as Array[String])
        rs.set("enable_input_broadcast", false)
        rs.set("enable_prediction", true)
        player.add_child(rs)
        rs.call("process_settings")

    # TickInterpolator — только марионетке на КЛИЕНТЕ: она не симулирует
    # чужого игрока (ввод не_broadcast'ится), рендер ведёт интерполяция
    # серверного состояния. Сервер симулирует всех сам, локальный — предсказание.
    if not bool(player.get("local_control")) \
            and not NetRole.is_server() \
            and player.get_node_or_null("TickInterpolator") == null:
        var ti: Node = load("res://addons/netfox/tick-interpolator.gd").new()
        ti.name = "TickInterpolator"
        ti.set("root", player)
        ti.set("properties", [
            # ФИКС 2.4 (06-ответ): интерполяция позиции и yaw между тиками.
            # Саб-свойства netfox не поддерживает (см. комментарий в state_properties).
            ".:position", ".:rotation",
        ] as Array[String])
        player.add_child(ti)
        ti.call("process_settings")
        # ФИКС t_0055 (дёрготня персонажа в сети): TickInterpolator пишет
        # position/rotation в _process (кадр рендера), а при
        # physics_interpolation=true движок ДОПОЛНИТЕЛЬНО интерполирует
        # трансформ из физ-тика — два механизма спорят за один узел,
        # результат на экране — рывки. Узел, чьим рендером владеет
        # TickInterpolator, ОБЯЗАН быть вне движковой интерполяции.
        if player is Node3D:
            (player as Node3D).physics_interpolation_mode = \
                    Node.PHYSICS_INTERPOLATION_MODE_OFF


## PRP Шаг 5.2: смена скина — подмена ОДНОГО узла под GraphicsWrapper,
## player.tscn не перегенерируется. AnimationPlayer остаётся в player.tscn
## (root_node "../PlayerModel" указывает на имя, а не на инстанс), поэтому
## треки сразу играют на новом скелете. SkeletonModifier'ы (lean/hand/aim) —
## дети СТАРОГО скелета: физически переезжают на новый (remove_child/add_child,
## runtime-узлы без owner — не гибнут). Несуществующий скин → false.
static func set_skin(player: Node, skin_name: String) -> bool:
    if skin_name.is_empty():
        return false
    var path := SKIN_SCENE % skin_name
    if not ResourceLoader.exists(path):
        push_warning("PlayerBuilder.set_skin: скин не найден: " + path)
        return false
    var wrapper: Node = player.get_node_or_null("GraphicsWrapper")
    if wrapper == null:
        return false
    var rig_scene: PackedScene = load(path)
    if rig_scene == null:
        return false
    var incoming: Node3D = rig_scene.instantiate()
    if incoming == null:
        return false
    # Временное имя: два «PlayerModel» сиблингами сосуществовать не могут.
    incoming.name = "_skin_swap_tmp"
    wrapper.add_child(incoming)

    # Переезд модификаторов: они действуют на РОДИТЕЛЬСКИЙ скелет, со старой
    # моделью погибли бы вместе с ней (анимации бы остались, lean/hand/aim — нет).
    var old: Node = wrapper.get_node_or_null("PlayerModel")
    if old != null:
        var old_skel := _find_skeleton3d(old)
        var new_skel := _find_skeleton3d(incoming)
        if old_skel != null and new_skel != null:
            for mod in old_skel.get_children():
                if mod is SkeletonModifier3D:
                    old_skel.remove_child(mod)
                    new_skel.add_child(mod)
        wrapper.remove_child(old)
        old.queue_free()
    incoming.name = "PlayerModel"

    # CastIK в _ready поймал скелет старой модели — перепривязать.
    var sc: Node = player.get_node_or_null("SpellCasterComponent")
    if sc != null and sc.has_method("retarget_ik"):
        sc.call("retarget_ik")
    return true


static func _find_skeleton3d(node: Node) -> Skeleton3D:
    if node == null:
        return null
    if node is Skeleton3D:
        return node
    for c in node.get_children():
        var r := _find_skeleton3d(c)
        if r != null:
            return r
    return null

