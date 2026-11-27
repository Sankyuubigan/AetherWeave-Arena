extends CharacterBody3D

const SkillDB = preload("res://Logic/Skills/SkillDB.gd")

@export var speed: float = 5.0
@export var mouse_sensitivity: float = 0.002
@export var jump_velocity: float = 4.5
var speed_mult: float = 1.0  # буст-скиллы (Q20 крылья) ставят 1.35 на окно действия

## Полёт на крыльях (Q20 v2, вердикт юзера: «скилл активен — не летает,
## просто ускорение»): ставит true/false WingsComponent.activate/deactivate.
## Пока крылья активны: удержание Space в воздухе = тяга вверх, без Space
## падение глайдом (медленное), на земле Space = обычный прыжок.
var wings_fly: bool = false

## Тяга крыльев вверх и скорость планирования (м/с).
const WINGS_LIFT: float = 4.2
const WINGS_GLIDE: float = -2.0

const GRAVITY: float = 9.8

## Общий бюджет очков навыков (механика добора SP пока не введена).
const SP_MAX: int = 50

var camera: Camera3D
var spring_arm: Node3D
## Владеет ли ЭТОТ экземпляр локальным вводом/камерой/HUD (SPEC §2.3).
## Оффлайн = true (поведение не меняется). В сети спавнер ставит false для
## чужих персонажей ДО add_child: их ведёт сервер, а не наша мышь/клавиатура.
## Запрещено выводить это из is_server(): слушающий сервер тоже играет.
var local_control: bool = true
## Сетевой id владельца (0 = оффлайн/не назначен). Ставит PlayerSpawner
## ДО add_child; нужен для маршрутизации RPC и подписи «кто это».
var net_peer_id: int = 0
## Марионетка (чужой персонаж): цель, к которой её ведёт сеть, а не физика.
## Позицию авторитетно считает сервер и присылает снапшотами (Фаза 1 —
## прямая интерполяция; rollback-реконсиляция будет в Фазе 2).
var net_target_position: Vector3 = Vector3.ZERO
var net_target_yaw: float = 0.0
var net_has_target: bool = false
## Скорость марионетки, какой её видит сервер (x/z — горизонталь, y — вертикаль),
## и стоит ли она на земле. Нужны АНИМАЦИИ: PlayerAnimationComponent выбирает
## Idle/Run/Jump/Falling по parent.velocity и parent.is_on_floor(), а
## _apply_net_target velocity обнуляет — без этих двух полей чужой игрок
## «скользил» статуей в Idle, даже когда бежал или падал.
var net_velocity: Vector3 = Vector3.ZERO
var net_on_floor: bool = true
## Скорость подтягивания марионетки к серверной цели (1/с). 18 ≈ 55 мс до 63%.
const NET_INTERP_SPEED := 18.0
## Pitch камеры — СКАЛЯР (SSOT). Читать его обратно из базиса пивота нельзя:
## в Фазе 1 базис маппится матрицей портала (произвольный yaw/наклон) и
## эйлер YXZ такого базиса возвращает мусор (гимбал-флип) → инверсия мыши,
## живущая и после деспавна порталов (регресс Q44-R, вердикт юзера 26.11.26).
## Реальная реализация — Logic/Player/PlayerCameraRig.gd; здесь прокси, чтобы
## пробы и гейты продолжали писать player._cam_pitch без правок.
var _cam_pitch: float:
    get:
        return _cam_rig.cam_pitch if _cam_rig != null else 0.0
    set(v):
        if _cam_rig != null:
            _cam_rig.cam_pitch = v
var _cam_rig: Node = null
var graphics_wrapper: Node3D
var spell_caster: Node

var skill_points: int = SP_MAX
var player_hp: int = 100

# «Пульс Битвы»: снапшот клавиш движения прошлого кадра (Input НЕ имеет
# is_key_just_pressed — just-pressed считаем сами: новые биты в маске).
var _groove_prev_keys: int = 0

var unlocked_skills = {}
var can_double_jump: bool = false
var was_space_pressed: bool = false

## Свип телепорта (TeleportEffect): пока true, позицией владеет твин —
## ввод/гравитация спят, move_and_slide гоняется только ради is_on_floor().
var input_locked: bool = false

var hud_hp: ProgressBar
var hp_label: Label
var _hud: Node = null    # Logic/Player/PlayerHud.gd
var is_dying: bool = false

## Макс HP игрока: враги ада наносят % ОТ ЭТОГО ЧИСЛА (верб. юзера 19.11.26).
const MAX_HP: int = 100

## Q44-R порталы v2 (спец, баг №3): фазовое состояние камеры-пивота.
## Живёт в PlayerCameraRig (Logic/Player/PlayerCameraRig.gd). Здесь прокси
## для проб, которые читают player.get("_shoulder").
var _arm_mask: int = 0
var _shoulder: Vector3:
    get:
        return _cam_rig.shoulder if _cam_rig != null else Vector3.ZERO
    set(v):
        if _cam_rig != null:
            _cam_rig.shoulder = v

## В.7 (вердикт 09): поза-боб в активной стойке — модель качается по синусу
## в такт биту (beat_len от /root/RhythmConductor); T3 «Потока» — плавная
## левитация +0.18 м. База позиции модели запоминается на входе в стойку,
## при выходе модель возвращается на базу.
const STANCE_BOB_AMP := 0.04
const STANCE_LEVITATE := 0.18
var _bob_base_y := INF
var _bob_lift := 0.0
var _bob_active := false

## Q48 «Эфирный захват» (ТЗ §4.2): данные инерции в воздухе и банни-хопа.
## _air_hvel — горизонталь последнего воздушного тика; при приземлении она
## уходит в _landed_hvel и прыжок в первые 0.14 с возвращает ~80% импульса.
var _air_hvel := Vector2.ZERO
var _landed_hvel := Vector2.ZERO
var _was_airborne := false
var _since_landing := 1e9

func _ready():
    process_physics_priority = 100 # перенос портала в тике РАНЬШЕ камеры (спец)
    add_to_group("player") # ЛЕГАСИ: старые сцены/пробы ищут только "player"
    add_to_group("players") # мультиплеер: все игроки (TargetSelector)
    camera = $SpringArm3D/Camera3D
    spring_arm = $SpringArm3D
    graphics_wrapper = $GraphicsWrapper
    spell_caster = $SpellCasterComponent
    
    if spring_arm and local_control:
        # Пивот/фазы порталов живут в отдельном компоненте (Logic/Player/
        # PlayerCameraRig.gd): серверная логика камеру не тащит, а пробы
        # продолжают читать player._cam_pitch / player.spring_arm.
        _cam_rig = preload("res://Logic/Player/PlayerCameraRig.gd").new()
        _cam_rig.name = "CameraRig"
        add_child(_cam_rig)
        _cam_rig.bind(self, spring_arm, camera)
        _arm_mask = _cam_rig.arm_mask

    if graphics_wrapper:
        graphics_wrapper.position.y = -1.0
        # СТАРТОВАЯ ОРИЕНТАЦИЯ (баг 26.11.26 «разворот в камеру» — корень).
        # Модель Mixamo при yaw=0 смотрит в +Z, а камера стоит СЗАДИ на +Z и
        # смотрит в −Z → игра начиналась с персом ЛИЦОМ В КАМЕРУ (рендер
        # render_facing_shots + vision: кадр yaw0 = лицо, yaw180 = спина).
        # Соглашение движения (гейт probe_model_forward): yaw = atan2(dir.x, dir.z)
        # ставит носки В направление dir, значит «от камеры» = π. Присваивание
        # идемпотентно: если сцена уже собрана с π — останется π.
        graphics_wrapper.rotation.y = PI
        
    var all_skills = SkillDB.get_skills()
    for s_id in all_skills:
        if not unlocked_skills.has(s_id):
            unlocked_skills[s_id] = false

    # Персист скиллов между картами (19.11.26): change_scene пересоздаёт игрока,
    # купленные навыки/SP слетали в ноль. Восстановление из автолоада-сессии.
    var session = get_node_or_null("/root/PlayerSession")
    if session and session.has_state:
        session.restore(self)

    if local_control:
        setup_hud()

    var skill_menu = preload("res://Graphics/SkillMenu.gd").new()
    add_child(skill_menu)

    # Рэгдолл-смерть игрока (QUEUE Q26, фидбэк юзера 19.11.26: «перс просто
    # исчезает, рэгдола нет»): компонент куклы как у врагов ада, activate() в
    # take_damage. Скин без PhysicalBoneSimulator3D → путь куклы-манекена.
    var rag := Node.new()
    rag.name = "Ragdoll"
    rag.set_script(load("res://Graphics/RagdollComponent.gd"))
    rag.set("tint", Color(0.85, 0.9, 1.0))
    add_child(rag)
    
    var action_bar = preload("res://Graphics/ActionBar.gd").new()
    add_child(action_bar)

    # AIM ASSIST (QUEUE Q29): отметка целей рядом с прицелом + честный перенос
    # помеченной цели в каст (SpellCasterComponent._aim_context assist-first).
    var aim_assist := Node.new()
    aim_assist.name = "AimAssist"
    aim_assist.set_script(load("res://Logic/AimAssistComponent.gd"))
    add_child(aim_assist)

    # Система стоек (Q16): Logic-компонент стоек, создаётся кодом (без
    # пересборки скинов). UI подключается к его сигналам сам (ActionBar).
    if get_node_or_null("StanceComponent") == null:
        var stance_comp := Node.new()
        stance_comp.name = "StanceComponent"
        stance_comp.set_script(load("res://Logic/StanceComponent.gd"))
        add_child(stance_comp)

    # Вход-вайб стойки «Концентрация маны» (Q16 Шаг 2): вспышка у кулаков.
    if get_node_or_null("ManaStanceVFX") == null:
        var vfx_comp := Node.new()
        vfx_comp.name = "ManaStanceVFX"
        vfx_comp.set_script(load("res://Graphics/ManaStanceVFX.gd"))
        add_child(vfx_comp)

    # «Поток Гармонии» (Q16 Шаг 6): топливо/барьер/tier/рикошет/полифония.
    if get_node_or_null("BardFlowComponent") == null:
        var bard_comp := Node.new()
        bard_comp.name = "BardFlowComponent"
        bard_comp.set_script(load("res://Logic/BardFlowComponent.gd"))
        add_child(bard_comp)

    # «Пульс Битвы» (22.11.26, спец 11-ответ): вторая стойка барда — Грув
    # 0–100 на ВСЕ действия (скиллы/сабы/движение), купол + Нота-Рикошет.
    if get_node_or_null("BardGrooveComponent") == null:
        var groove_comp := Node.new()
        groove_comp.name = "BardGrooveComponent"
        groove_comp.set_script(load("res://Logic/BardGrooveComponent.gd"))
        add_child(groove_comp)

    # Визуал Потока (Q16 Шаг 7): купол-барьер + дуги вокруг прицела.
    if get_node_or_null("AcousticBarrierVFX") == null:
        var dome_vfx = preload("res://Graphics/AcousticBarrierVFX.gd").new()
        dome_vfx.name = "AcousticBarrierVFX"
        add_child(dome_vfx)
    if get_node_or_null("BardFlowUI") == null:
        var flow_ui = preload("res://Graphics/BardFlowUI.gd").new()
        flow_ui.name = "BardFlowUI"
        add_child(flow_ui)

    # HUD «Пульса Битвы» (22.11.26): пульс-кольца у прицела + дуга Грува,
    # БЕЗ дорожек; IGNORE-оверлей (как BardFlowUI).
    if get_node_or_null("BardGrooveUI") == null:
        var groove_ui = preload("res://Graphics/BardGrooveUI.gd").new()
        groove_ui.name = "BardGrooveUI"
        add_child(groove_ui)

func _exit_tree():
    # Снапшот скиллов при уходе с карты (телепорт непися / меню I / смерть).
    # Дети к этому моменту вышли из дерева, но живы — ActionBar читается.
    var session = get_node_or_null("/root/PlayerSession")
    if session:
        session.capture(self)

## Сетевой владелец персонажа (PlayerSpawner зовёт до add_child).
func set_net_peer_id(peer_id: int) -> void:
    net_peer_id = peer_id

## Цель марионетки от сервера (20 Гц). Экстраполяции нет: снапшоты идут
## чаще, чем заметен шаг, а интерполяция сглаживает дрожание.
## vel/on_floor — для анимации: аниматор читает velocity и is_on_floor.
func set_net_target(pos: Vector3, yaw: float, vel: Vector3 = Vector3.ZERO,
        on_floor: bool = true) -> void:
    net_target_position = pos
    net_target_yaw = yaw
    net_velocity = vel
    net_on_floor = on_floor
    net_has_target = true

## Плавно подтянуть марионетку к серверной цели.
func _apply_net_target(delta: float) -> void:
    if not net_has_target:
        return
    var weight: float = clampf(delta * NET_INTERP_SPEED, 0.0, 1.0)
    global_position = global_position.lerp(net_target_position, weight)
    rotation.y = lerp_angle(rotation.y, net_target_yaw, weight)
    # НЕ обнуляем velocity: по нему PlayerAnimationComponent выбирает
    # Idle/Run/Jump/Falling. Подставляем серверную скорость — анимация
    # марионетки тогда совпадает с тем, что делает настоящий игрок.
    velocity = net_velocity

## «Стою на земле» для АНИМАЦИИ. У локального персонажа — честный
## is_on_floor() (его обновляет move_and_slide). У марионетки move_and_slide
## не зовётся вовсе, поэтому is_on_floor() застыл бы на значении с момента
## спавна, и аниматор считал бы её вечно падающей → Falling вместо Idle/Run.
## Аниматор обязан спрашивать ЭТОТ метод, а не is_on_floor() напрямую.
func is_grounded() -> bool:
    return is_on_floor() if local_control else net_on_floor

func setup_hud():
    # HUD — Presentation-слой (Logic/Player/PlayerHud.gd): серверу ProgressBar
    # и Label не нужны, поэтому узел создаётся под клиентскую ветку.
    if _hud == null:
        _hud = preload("res://Logic/Player/PlayerHud.gd").new()
        add_child(_hud)
    hud_hp = _hud.hp_bar
    hp_label = _hud.hp_label

func update_hud():
    if _hud != null:
        _hud.set_hp(player_hp)

## Q35 (юзер 19.11.26): игрок — дружественная цель сердечек, лечится и
## инициатор каста. Без heal() сердечко игрока пролетало насквозь.
var is_friendly: bool = true

func heal(amount: int):
    # СЕТЬ: лечение — тоже HP, его считает сервер. Клиент ждёт apply_net_hp,
    # иначе сердечко лечило бы дважды (локально + серверный HP-пакет).
    if not NetCombatAPI.damage_enabled():
        return
    player_hp = mini(MAX_HP, player_hp + amount)
    update_hud()
    # Сервер: разослать вылеченный HP (иначе клиент остался бы с дырой в HP).
    if not NetRole.is_offline():
        var nc = get_node_or_null("/root/NetCombat")
        if nc != null and nc.has_method("broadcast_hp"):
            nc.broadcast_hp(self)

## Сетевой контракт урона (NetCombat.apply_damage): у ИГРОКА второй параметр —
## атакующий, у врагов — импульс. Единый вызов из эффектов не может угадывать
## сигнатуру, поэтому игрок объявляет себя явно. Импульс игроку не нужен:
## рэгдолл всегда активируется фиксированным толчком вверх.
func take_combat_hit(amount: int, _impulse: Vector3, attacker: Node = null) -> void:
    take_damage(amount, attacker)

## Урон игроку (ад, 19.11.26): враги наносят % от MAX_HP (5% ближники, 2% дальники).
## Смерть в аду → респавн на обычной арене, где манекены (верб. юзера).
func take_damage(amount: int, attacker: Node = null):
    if is_dying:
        return
    # СЕТЬ (SPEC §Вопрос 4): HP считает только сервер. На клиенте локальный
    # урон не применяем — иначе своё попадание сработало бы дважды (локально +
    # на сервере) и HP разъехался бы. Клиент ждёт apply_net_hp() с сервера.
    if not NetCombatAPI.damage_enabled():
        return
    # Q16 Шаг 6: купол «Потока Гармонии» перехватывает урон в Потоке
    # (полное поглощение + Нота-Рикошет). Вне Потока — урон как обычно.
    var bf = get_node_or_null("BardFlowComponent")
    if bf != null and bf.has_method("player_damage_hook") \
            and bool(bf.player_damage_hook(amount, attacker)):
        return
    # «Пульс Битвы» (22.11.26): купол второй стойки — та же dual-path связка,
    # активен только bard_groove (не flow), иначе возвращает false.
    var bg = get_node_or_null("BardGrooveComponent")
    if bg != null and bg.has_method("player_damage_hook") \
            and bool(bg.player_damage_hook(amount, attacker)):
        return
    player_hp = max(0, player_hp - amount)
    update_hud()
    # Сервер: разослать новый HP всем (включая себя — единый путь обновления).
    if not NetRole.is_offline():
        var nc = get_node_or_null("/root/NetCombat")
        if nc != null and nc.has_method("broadcast_hp"):
            nc.broadcast_hp(self)
    var md = get_node_or_null("/root/MusicDirector")
    if md:
        md.note_combat()
    if player_hp <= 0:
        is_dying = true
        # Рэгдолл-смерть (QUEUE Q26, фидбэк юзера: «перс просто исчезает,
        # мгновенный респавн на новую локу»): кукла-труп на месте смерти,
        # респавн через 2.5 с — труп успевает упасть и полежать.
        var rag = get_node_or_null("Ragdoll")
        if rag:
            rag.activate(MAX_HP, Vector3(0, 1, 0))
        if graphics_wrapper:
            graphics_wrapper.hide()
        var col = get_node_or_null("CollisionShape3D")
        if col:
            col.set_deferred("disabled", true)
        # В сети сменой сцены управляет серверное событие: у каждого клиента
        # своя сцена, локальный change_scene разорвал бы матч у одного игрока.
        if not NetRole.is_offline():
            return
        await get_tree().create_timer(2.5).timeout
        get_tree().change_scene_to_file("res://Scenes/MainArena.tscn")

func use_skill(skill_id: String):
    if not unlocked_skills.get(skill_id, false):
        # В.6.3 (вердикт спеца): никаких тихих отказов — тост в HUD.
        var ab = get_node_or_null("ActionBar")
        if ab != null and ab.has_method("show_toast"):
            ab.show_toast("Навык не изучен")
        return
    if skill_id == "double_jump":
        return 
        
    if spell_caster and spell_caster.has_method("cast_skill"):
        spell_caster.cast_skill(skill_id)
        # Клиент: попросить сервер выполнить каст по-настоящему. Локально
        # анимация уже играет (предсказание), но урон посчитает сервер —
        # иначе один удар применился бы дважды и HP разъехался бы.
        if not NetRole.is_offline() and not NetRole.is_server():
            var nc = get_node_or_null("/root/NetCombat")
            if nc != null and nc.has_method("request_cast"):
                var aim := global_position + Vector3(0, 1.2, 0) - global_transform.basis.z * 10.0
                nc.request_cast(skill_id, aim, -global_transform.basis.z)

## HP с сервера (сетевой авторитет): клиент НЕ считает урон сам, а принимает
## присланное значение. Иначе локальные попадания расходились бы с сервером.
func apply_net_hp(hp: int, max_hp: int) -> void:
    if hp < 0:
        return
    player_hp = clampi(hp, 0, max_hp if max_hp > 0 else MAX_HP)
    update_hud()
    # Смерть от серверного HP: рэгдолл играем ЛОКАЛЬНО (SPEC: не синхронизируем
    # кости). Сцену не меняем — этим управляет серверное событие смерти.
    if player_hp <= 0 and not is_dying:
        _net_die()

## Локальная визуальная смерть по серверному HP.
func _net_die() -> void:
    is_dying = true
    var rag = get_node_or_null("Ragdoll")
    if rag and rag.has_method("activate"):
        rag.activate(MAX_HP, Vector3(0, 1, 0))
    if graphics_wrapper:
        graphics_wrapper.hide()
    var col = get_node_or_null("CollisionShape3D")
    if col:
        col.set_deferred("disabled", true)

func unlearn_cleanup(skill_id: String):
    var action_bar = get_node_or_null("ActionBar")
    if action_bar and action_bar.has_method("remove_skill"):
        action_bar.remove_skill(skill_id)

## МЫШЬ: вращение камеры — сырой ввод в _input (при захвате GUI не должен
## глотать motion: STOP-контрол под виртуальным курсором съедает события до
## _unhandled_input — камера «умирала»). ЗАХВАТ же мыши — в _unhandled_input:
## он срабатывает ТОЛЬКО когда клик не съеден GUI (клик по карточке телепорта/
## ползунку F2 до капчура не дойдёт — Q24). Вариант Q24 v1 (гейт по
## gui_get_hovered_control в _input) вечно блокировал захват — фидбэк юзера
## 19.11.26 «мышь не фокусится в игру больше никак».
func _input(event):
    if Input.get_mouse_mode() != Input.MOUSE_MODE_CAPTURED:
        return

    if event is InputEventMouseMotion:
        rotate_y(-event.relative.x * mouse_sensitivity)
        # Pitch — только в скаляр (см. PlayerCameraRig): rotate_x по узлу в
        # Фазе 1 работал по маппнутому базису и инвертировал управление.
        if _cam_rig != null:
            _cam_rig.apply_mouse(event.relative.y, mouse_sensitivity)

    if event.is_action_pressed("ui_cancel"):
        Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

## Клик по пустому месту (GUI его не съел) = захват мыши. Клик по живому
## GUI-контролу (F2, карточки телепорта, HUD-слоты) до сюда не доходит.
func _unhandled_input(event):
    if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT \
            and event.pressed:
        if Input.get_mouse_mode() != Input.MOUSE_MODE_CAPTURED and not _gui_blocks_capture():
            Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

## true, если клик должен уйти в UI, а не в захват мыши: открыто меню
## (скилл-меню игрока, F2-настройки) или диалог непися-телепортера
## (группа npc_dialog_open). Hovered-эвристики не нужны: клик по живому
## контролу сам не дойдёт до _unhandled_input.
## Меню-I больше нет (убрано 19.11.26: перемещение — только через неписей).
func _gui_blocks_capture() -> bool:
    var menu = get_node_or_null("SkillMenu")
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
    # Окно телепортера-непися (NPCTeleporter живёт в сцене, не autoload):
    # группа-флаг ставится/снимается в _open_dialog/_close_dialog.
    if get_tree().get_first_node_in_group("npc_dialog_open"):
        return true
    return false

## В.7: поза-боб стойки — визуал, каждый кадр (не физика). Пока стойка
## активна, модель = база + плавная левитация (T3 Потока) + покачивание
## в такт биту sin(beat_phase·TAU)·0.04; при выходе — возврат на базу.
## Авторазворот к прицелу при касте (вердикт спеца 23.11.26): пока таймер>0,
## корпус (graphics_wrapper) доворачивается к cast_aim_yaw со скоростью 18 рад/с
## (90° за ~0.09с), перебивая facing по движению.
var _cast_facing_timer: float = 0.0
var _cast_aim_yaw: float = 0.0
## Предел доворота корпуса к прицелу. 26.11.26 (баг «разворот в камеру»):
## кламп БЫЛ костылём — маскировал кривую стартовую позу (модель смотрела в
## камеру) и обрезал честный разворот на 180° до ~100°, из-за чего юзер видел
## «поворот стал меньше, будто на 90°». Корень исправлен (стартовый yaw = π,
## прицел = forward камеры), поэтому предел можно вернуть к физиологичному
## 150°: доворот к цели за спиной почти полный, но без «закрутки на месте».
const CAST_FACING_MAX_DEG := 150.0

func face_aim_target(aim_point: Vector3, duration: float) -> void:
    var d := aim_point - global_position
    d.y = 0.0
    if d.length() < 0.01:
        return
    # ОСИ (баг 26.11.26, «разворот в камеру»): graphics_wrapper — РЕБЁНОК тела,
    # его rotation.y ЛОКАЛЬНЫЙ, а мышь крутит само тело (rotate_y). Раньше
    # мировой yaw писался прямо в локальный → ошибка ровно на yaw тела: камера,
    # повёрнутая на 90°, давала разворот на 90° в КАМЕРУ (замер
    # probe_facing_facts: цель −X, носки +Z). Считаем в мире, пишем локально.
    var yaw_world := atan2(d.x, d.z)
    var body_yaw := rotation.y
    var cur_world := body_yaw
    if graphics_wrapper != null:
        cur_world = body_yaw + graphics_wrapper.rotation.y
    var delta := wrapf(yaw_world - cur_world, -PI, PI)
    var lim := deg_to_rad(CAST_FACING_MAX_DEG)
    if absf(delta) > lim:                       # цель за спиной → кламп
        yaw_world = cur_world + signf(delta) * lim
    _cast_aim_yaw = wrapf(yaw_world - body_yaw, -PI, PI)
    _cast_facing_timer = maxf(_cast_facing_timer, duration)

func _process(delta: float) -> void:
    if graphics_wrapper == null:
        return
    var model = graphics_wrapper.get_node_or_null("PlayerModel")
    if model == null:
        return
    var stance = get_node_or_null("StanceComponent")
    var active: bool = stance != null and bool(stance.is_active)
    if active != _bob_active:
        _bob_active = active
        if not active:
            model.position.y = _bob_base_y
            _bob_lift = 0.0
            return
        _bob_base_y = model.position.y
    if not active:
        return
    # T3 «Потока»: цель левитации +0.18, лерп к цели — без рывка.
    var bf = get_node_or_null("BardFlowComponent")
    var target_lift := 0.0
    if bf != null and bool(bf.is_flowing) and int(bf.tier) >= 3:
        target_lift = STANCE_LEVITATE
    _bob_lift = lerpf(_bob_lift, target_lift, minf(delta * 6.0, 1.0))
    # Покачивание в такт биту: фаза = song_time / beat_len (120 BPM → 0.5 с).
    var phase := 0.0
    var cond = get_node_or_null("/root/RhythmConductor")
    if cond != null and float(cond.beat_len) > 0.0:
        phase = float(cond.song_time) / float(cond.beat_len)
    model.position.y = _bob_base_y + _bob_lift + sin(phase * TAU) * STANCE_BOB_AMP

func _physics_process(delta):
    # Чужой персонаж в сети: позицию ведёт сервер (снапшоты), локальная
    # физика не должна с ним спорить — иначе марионетка «плывёт» и дёргается.
    if not local_control:
        _apply_net_target(delta)
        return
    # Смерть (Q30, фидбэк юзера «перс падает сквозь пол»): тело заморожено —
    # коллизия отключена, гравитация не тянет капсулу под пол, камера не ныряет.
    if is_dying:
        velocity = Vector3.ZERO
        return
    # Поллинг идёт мимо системы событий: пока фокус у GUI (печать имени
    # пресета) — сырой ввод игры (WASD/Space) игнорируем.
    # Не наш персонаж (сеть): ввод не читаем — позицию ведёт авторитет.
    var typing: bool = local_control and get_viewport().gui_get_focus_owner() != null
    # Канал каста (метеор/гром): движение и прыжок заблокированы.
    var casting: bool = spell_caster != null and spell_caster.has_method("is_channeling") \
            and spell_caster.is_channeling()
    # Чужой персонаж (сеть): клавиатуру не слушаем вообще — иначе на нашей
    # машине все персонажи прыгают/бегут по одному вводу.
    var locked: bool = typing or casting or input_locked or not local_control
    var input_dir = Vector2.ZERO if locked else Vector2(
        int(Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT)) - int(Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT)),
        int(Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN)) - int(Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP))
    )

    var local_dir = Vector3(input_dir.x, 0, input_dir.y)

    var space_pressed = (not locked) and Input.is_key_pressed(KEY_SPACE)

    # «Пульс Битвы» (22.11.26, спец 11-ответ): движение в бит заряжает Грув —
    # just_pressed WASD/стрелки/Space → perfect +12 / good +6 (ТЗ Блок 2).
    # Судья сам гасит анти-абузом (1 бит = 1 заряд) и мёртв вне стойки.
    # Input НЕ имеет is_key_just_pressed → снапшот прошлого кадра (битмаска).
    if not locked:
        var bgm = get_node_or_null("BardGrooveComponent")
        if bgm != null and bool(bgm.is_active):
            var cur := 0
            var bit := 1
            for k in [KEY_W, KEY_A, KEY_S, KEY_D, KEY_RIGHT, KEY_LEFT, KEY_UP, KEY_DOWN, KEY_SPACE]:
                if Input.is_key_pressed(k):
                    cur |= bit
                bit <<= 1
            if (cur & ~_groove_prev_keys) != 0:  # появилась новая нажатая клавиша
                bgm.evaluate_action("move")
            _groove_prev_keys = cur

    # Эфирный захват (Q48): пока нить активна, физика тела — у TetherSwingComponent
    # (перезапись velocity ходьбой убила бы маятник/зип, ТЗ §4.1). Мышь свободна —
    # пивот камеры top_level, обновляем его вручную и выходим. Свип телепорта
    # (input_locked) владеет телом — нить тихо рвём.
    var tether = get_node_or_null("TetherSwing")
    if tether != null and tether.is_active():
        if input_locked:
            tether.release(false)
        else:
            tether.physics_step(delta, input_dir, space_pressed)
            # Приземление может случиться и внутри троса (низкий зип скользит
            # по полу) — окно банни-хопа открываем здесь же, как в штатной ветке.
            if not is_on_floor():
                _air_hvel = Vector2(velocity.x, velocity.z)
                _was_airborne = true
            elif _was_airborne:
                _since_landing = 0.0
                _landed_hvel = _air_hvel
                _was_airborne = false
            was_space_pressed = space_pressed
            _update_camera_pivot()
            return

    # Авторазворот к прицелу при касте (спец): 18 рад/с, перебивает facing.
    if _cast_facing_timer > 0.0:
        _cast_facing_timer -= delta
        graphics_wrapper.rotation.y = rotate_toward(
                graphics_wrapper.rotation.y, _cast_aim_yaw, 18.0 * delta)

    if local_dir.length() > 0.1 and _cast_facing_timer <= 0.0:
        local_dir = local_dir.normalized()
        # local_dir — ЛОКАЛЬНЫЙ (W = local −Z), поэтому atan2 даёт локальный yaw
        # напрямую; вычитать yaw тела здесь НЕЛЬЗЯ (проверено гейтом: дало бы
        # ошибку в другую сторону). Мировые величины — только hvel ниже.
        var target_angle = atan2(local_dir.x, local_dir.z)
        graphics_wrapper.rotation.y = lerp_angle(graphics_wrapper.rotation.y, target_angle, delta * 10.0)

    var global_dir = (global_transform.basis * local_dir)

    # Множитель ускорения (Q20 крылья: 1.35 на окно активности, ставит
    # WingsComponent.activate/deactivate; остальные скиллы не трогают).
    # Стойка барда (вердикт юзера 22.11.26): «Поток Гармонии» режет скорость
    # передвижения на 50% — концерт требует стоять в ритме.
    var stance_mult := 1.0
    var stance_c = get_node_or_null("StanceComponent")
    if stance_c != null and stance_c.is_active \
            and str(stance_c.stance_skill_id) == "bard_flow":
        stance_mult = 0.5
    var run_speed := speed * speed_mult * stance_mult

    # Q48 Momentum Preservation (ТЗ §4.2): в воздухе быструю горизонталь
    # (после отрыва троса/бустов) НЕ клампим до run_speed — излишек над
    # run_speed гасится лёгким air drag (exp 0.5/с), WASD мягко подруливают
    # направление (slerp 3/с), не сжигая модуль. На полу / крылья / медленный
    # полёт — штатная жёсткая запись (без троса поведение не меняется).
    var hvel := Vector2(velocity.x, velocity.z)
    if not is_on_floor() and not wings_fly and hvel.length() > run_speed * 1.05:
        var sp: float = hvel.length()
        var new_sp: float = run_speed + (sp - run_speed) * exp(-0.5 * delta)
        var wish2 := Vector2(global_dir.x, global_dir.z)
        if local_dir.length() > 0.1 and wish2.length() > 0.1:
            hvel = hvel.normalized().slerp(wish2.normalized(), minf(delta * 3.0, 1.0)).normalized() * new_sp
        else:
            hvel = hvel.normalized() * new_sp
            # без ввода модель смотрит по полёту (не во время каста)
            if _cast_facing_timer <= 0.0:
                # hvel — МИРОВАЯ горизонталь (Vector2 = x,z). В локальный
                # rotation.y пишем yaw за вычетом yaw тела (ошибка осей).
                var fly_yaw := atan2(hvel.x, hvel.y)
                graphics_wrapper.rotation.y = lerp_angle(graphics_wrapper.rotation.y,
                        wrapf(fly_yaw - rotation.y, -PI, PI), delta * 8.0)
    else:
        hvel = Vector2(global_dir.x, global_dir.z) * run_speed
    velocity.x = hvel.x
    velocity.z = hvel.y

    if not is_on_floor():
        velocity.y -= GRAVITY * delta
        # Полёт на крыльях (Q20 v2): удержание Space — тяга вверх (плавный
        # разгон), отпущено — планирование (медленное падение вместо обрыва).
        if wings_fly:
            if space_pressed:
                velocity.y = move_toward(velocity.y, WINGS_LIFT, delta * 24.0)
            elif velocity.y < WINGS_GLIDE:
                velocity.y = WINGS_GLIDE
        _air_hvel = hvel
    else:
        can_double_jump = unlocked_skills.get("double_jump", false)
        if _was_airborne:
            # Приземление (Q48): открываем окно банни-хопа, запоминаем
            # горизонталь последнего воздушного тика.
            _since_landing = 0.0
            _landed_hvel = _air_hvel
        else:
            _since_landing += delta
    _was_airborne = not is_on_floor()

    if space_pressed and not was_space_pressed:
        var anim_comp = get_node_or_null("PlayerAnimationComponent")
        if is_on_floor():
            velocity.y = jump_velocity
            # Bunny-hop (Q48, ТЗ §4.2): прыжок в первые 0.14 с после приземления
            # на высокой скорости сохраняет ~80% воздушной горизонтальной скорости
            # (без банни-хопа земля мгновенно съела бы импульс штатной записью).
            if _since_landing < 0.14 and _landed_hvel.length() > run_speed:
                velocity.x = _landed_hvel.x * 0.8
                velocity.z = _landed_hvel.y * 0.8
            if anim_comp and anim_comp.has_method("play_jump"):
                anim_comp.play_jump()
        elif can_double_jump:
            velocity.y = jump_velocity
            can_double_jump = false
            if anim_comp and anim_comp.has_method("play_jump"):
                anim_comp.play_jump(true)  # сальто на двойном прыжке
            
    was_space_pressed = space_pressed
    if input_locked:
        # Свип телепорта: твин двигает тело сам, гравитацию не трогаем.
        # move_and_slide нужен, чтобы is_on_floor() обновился (коллизии
        # заглушены → автомат видит «в воздухе» → Jump/Falling → Landing).
        velocity = Vector3.ZERO
        move_and_slide()
        _update_camera_pivot()
        return
    move_and_slide()
    _update_camera_pivot()

## Q44-R: пивот камеры и фазовый перенос через порталы вынесены в
## Logic/Player/PlayerCameraRig.gd (Presentation-слой). Три фазы (0/1/2),
## rigid-формулы и страховки — там же, дословно из исходника.
func _update_camera_pivot() -> void:
    if _cam_rig != null:
        _cam_rig.step()
