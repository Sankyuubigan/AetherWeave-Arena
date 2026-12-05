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
## ФИКС 1.3 (06-ответ): ввод сетевого локального игрока собирается в
## NetworkTime.before_tick_loop — флаг для симметричного отключения в _exit_tree.
var _net_input_connected := false
## Марионетка (чужой персонаж): цель, к которой её ведёт сеть, а не физика.
## Позицию авторитетно считает сервер и присылает снапшотами (Фаза 1 —
## прямая интерполяция; rollback-реконсиляция будет в Фазе 2).
## Сеть (C-блок, netfox): позицию/поворот/velocity ведёт сервер
## (RollbackSynchronizer, state_properties). Ничего из цели-снапшотов здесь
## больше нет — 20 Гц _rpc_client_state заменены rollback-синхронизацией.
## net_on_floor синхронизируется как state-свойство: у марионетки на клиенте
## move_and_slide не зовётся, is_on_floor() застыл бы на моменте спавна
## (аниматор обязан спрашивать is_grounded(), не is_on_floor() напрямую).
var net_on_floor: bool = true
## Грань Space прошлого СИМ-шага (не кадра): прыжок = удержание, которого
## не было на прошлом тике. Ввод идёт из NetInputProxy — на сервере ре-сим
## повторяет прошлые тики, поэтому грань обязана считаться от прокси.
var _prev_space: bool = false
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
## ФИКС 3.4 (06-ответ спеца 28.11): лоадаут изменился (пресет / покупка /
## возврат навыка). NetCombat на клиенте по сигналу немедленно пересылает
## серверу новый набор — раньше send_loadout уходил ОДИН раз при спавне
## (пустым), и сервер не знал про купленное/загруженное.
signal loadout_changed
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
    _spawn_point = global_position
    call_deferred("_capture_spawn_point")
    add_to_group("player") # ЛЕГАСИ: старые сцены/пробы ищут только "player"
    add_to_group("players") # мультиплеер: все игроки (TargetSelector)
    camera = $SpringArm3D/Camera3D
    spring_arm = $SpringArm3D
    graphics_wrapper = $GraphicsWrapper
    spell_caster = $SpellCasterComponent

    if graphics_wrapper:
        graphics_wrapper.position.y = -1.0
        # ФИКС t_0055 (дёрготня персонажа в сети): вся графическая ветка -
        # рендер-слой. Сюда пишутся rotation.y (каст-фейсинг) и stance-боб
        # модели в КАДРЕ рендера. При project.godot physics_interpolation=true
        # движок подменяет их записанным ранее физ-снапшотом → ступенчатые
        # рывки модели при движении (мир гладкий: его никто не переписывает).
        # Тело (родитель) сглаживается движком отдельно — ветка наследует его
        # уже интерполированный трансформ.
        graphics_wrapper.physics_interpolation_mode = \
                Node.PHYSICS_INTERPOLATION_MODE_OFF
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
    # БАГ 29.11.26 (найден регрессом probe_net_loadout_resync): restore шёл
    # ВСЕМ игрокам, включая марионеток. Профиль ХОСТА (meteor куплен) протекал
    # в серверные копии клиентов — сервер считал закрытые скиллы открытыми
    # (античит-проверка «закрытый meteor» становилась ложной). Марионетка
    # получает лоадаут ТОЛЬКО от владельца (_rpc_loadout → _apply_loadout_to).
    var session = get_node_or_null("/root/PlayerSession")
    if session and session.has_state and local_control:
        session.restore(self)

    # ТРЁХСЛОЙНАЯ сборка (спец 05-ответ, поправка 1): ввод/камера/HUD/UI —
    # только локальному; рэгдолл + мировые VFX — всем видимым; логика — всем.
    # Марионетке — camera.current=false + queue_free spring_arm + тройка
    # set_process_*input*(false). Локальному — camera.make_current().
    PlayerBuilder.build(self)

    # Скин выбранного персонажа (MainMenu → CharacterSelect). Только локальному
    # игроку и только если сессия начата из меню: прямой запуск MainArena.tscn
    # для отладки остаётся со скином по умолчанию (требование ТЗ). Автолоад по
    # пути — check_parse грузит скрипты поодиночке.
    if local_control:
        var chars = get_node_or_null("/root/CharacterStore")
        if chars != null:
            var skin_id := String(chars.call("get_active_skin_id"))
            if skin_id != "" and not PlayerBuilder.set_skin(self, skin_id):
                push_warning("[PlayerController] скин не применён: %s" % skin_id)


    # ФИКС 1.3 (06-ответ): в сети ввод собирается в NetworkTime.before_tick_loop
    # — ДО отката/применения состояний netfox (сигнал БЕЗ аргументов). Сбор в
    # _physics_process шёл ПОСЛЕ перезаписи rotation.y серверным стейтом —
    # вклад мыши терялся. В оффлайне тиков нет — остаётся _physics_process.
    if local_control and not NetRole.is_offline():
        # Автолоад по пути, не по имени (check_parse грузит скрипты поодиночке).
        var ntime = get_node_or_null("/root/NetworkTime")
        if ntime != null:
            ntime.before_tick_loop.connect(_net_before_tick_loop)
            _net_input_connected = true

func _exit_tree():
    # Снапшот скиллов при уходе с карты (телепорт непися / меню I / смерть).
    # Дети к этому моменту вышли из дерева, но живы — ActionBar читается.
    # Только ЛОКАЛЬНЫЙ игрок: capture у марионетки (пустой лоадаут, профиль ей
    # не применялся) затирал бы реальный профиль хоста при уходе пира
    # (симметрично фиксу restore в _ready, 29.11.26).
    var session = get_node_or_null("/root/PlayerSession")
    if session and local_control:
        session.capture(self)
    # ФИКС 1.3: симметричное отключение сбора ввода по сетевому тику.
    if _net_input_connected:
        var ntime = get_node_or_null("/root/NetworkTime")
        if ntime != null:
            ntime.before_tick_loop.disconnect(_net_before_tick_loop)
        _net_input_connected = false

## Сетевой владелец персонажа (PlayerSpawner зовёт до add_child).
func set_net_peer_id(peer_id: int) -> void:
    net_peer_id = peer_id

## «Стою на земле» для АНИМАЦИИ. У симулируемого (владелец/сервер) — честный
## is_on_floor() после move_and_slide (его же пишет net_on_floor в _simulate).
## У марионетки на клиенте move_and_slide не зовётся, поэтому is_on_floor()
## застыл бы на значении с момента спавна → Falling вместо Idle/Run. Плюс
## net_on_floor приходит сервером как state-свойство netfox. Аниматор обязан
## спрашивать ЭТОТ метод, а не is_on_floor() напрямую.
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
        # мгновенный респавн на новую локу»): кукла-труп на месте смерти.
        # Скелетный рэгдолл = РЕАЛЬНЫЙ скин падает физикой → визуал НЕ скрываем.
        var rag = get_node_or_null("Ragdoll")
        var skeletal := false
        if rag:
            skeletal = rag.activate(MAX_HP, Vector3(0, 1, 0))
        if graphics_wrapper and not skeletal:
            graphics_wrapper.hide()
        var col = get_node_or_null("CollisionShape3D")
        if col:
            col.set_deferred("disabled", true)
        # Тело замирает: иначе оно проваливается сквозь пол (коллизия выкл.)
        # и тащит за собой скелет трупа.
        velocity = Vector3.ZERO
        set_physics_process(false)
        # Смерть — сетевое событие (PRP Фаза 3.3): MatchManager закрывает
        # раунд, когда в чьей-то команде не осталось живых. Сигнал шлёт только
        # сервер; в оффлайне менеджер молчит (состояние не PLAYING).
        var nc_death = get_node_or_null("/root/NetCombat")
        if nc_death != null and nc_death.has_method("notify_player_death"):
            nc_death.notify_player_death(net_peer_id)
        # Сеть: сервер own'ит смерть — он шлёт HP=0 и player_died, а затем
        # _rpc_respawn с точкой спавна. Локальный return здесь раньше обрывал
        # ВСЁ: респавна не было ни у хоста, ни у клиента (жалоба юзера
        # 29.11.26 «после смерти не респавнится»).
        if not NetRole.is_offline():
            return
        # Оффлайн: обратный отсчёт 10 с на экране, затем респавн НА МЕСТЕ.
        # Раньше здесь был change_scene_to_file(MainArena) через 2.5 с — без
        # таймера на экране и с полной перезагрузкой арены (жалоба юзера
        # 05.12.26: «не респавнится перс»).
        _start_respawn_countdown()

## Каст навыка. Возвращает true, если запрос/исполнение прошли. Сетевая
## модель (спец 05-ответ, В5): клиент НЕ предсказывает каст — шлёт
## request_cast и ждёт confirmed; полный cast_skill играет у ВСЕХ копий по
## подтверждению; урон считает только сервер.
func use_skill(skill_id: String) -> bool:
    if not local_control:
        # Марионетка не кастует по вводу: её касты исполняет сервер
        # (NetCombat.server_cast → confirmed-презентация).
        return false
    if not unlocked_skills.get(skill_id, false):
        # В.6.3 (вердикт спеца): никаких тихих отказов — тост в HUD.
        var ab = get_node_or_null("ActionBar")
        if ab != null and ab.has_method("show_toast"):
            ab.show_toast("Навык не изучен")
        return false
    if skill_id == "double_jump":
        return false
    if spell_caster == null or not spell_caster.has_method("cast_skill"):
        return false

    if NetRole.is_offline():
        # Оффлайн: полный каст сразу (урон включён).
        if spell_caster.has_method("cast_with_result"):
            return bool(spell_caster.cast_with_result(skill_id))
        spell_caster.cast_skill(skill_id)
        return true

    if NetRole.is_server():
        # ХОСТ: свой каст — сразу авторитетное исполнение. Прицел — луч
        # КАМЕРЫ (тот же, что строит оффлайн-контекст _aim_context):
        # прежняя оценка от тела теряла pitch камеры и отставала yaw-ом →
        # в сети касты летели выше/левее прицела (баг 5 юзера 28.11.26;
        # оффлайн-ветка камерная — там бага не было). server_cast разошлёт
        # confirmed остальным: раньше хост кастовал мимо confirmed и другие
        # клиенты его кастов вообще не видели.
        var nc = get_node_or_null("/root/NetCombat")
        if nc != null and nc.has_method("server_cast"):
            var aim := _net_camera_aim(skill_id)
            return bool(nc.server_cast(self, skill_id, aim["point"], aim["dir"]))
        return false

    # КЛИЕНТ: предсказания нет — ждём confirmed (6–40 мс). Локальный
    # cast_skill до подтверждения порождал двойную презентацию и фантомные
    # касты (ввод тек марионеткам). Презентация придёт по confirmed всем.
    # Прицел — тот же луч камеры (баг 5).
    var nc = get_node_or_null("/root/NetCombat")
    if nc != null and nc.has_method("request_cast"):
        var aim := _net_camera_aim(skill_id)
        nc.request_cast(skill_id, aim["point"], aim["dir"])
        return true
    return false

## Прицел сетевого каста — ЛУЧ КАМЕРЫ через прицел: тот же рейкаст, что в
## оффлайн-ветке SpellCasterComponent._aim_context (от SpringArm3D/Camera3D
## до max_range скилла, свой RID исключён; мимо препятствий — конец луча).
## У серверной копии камеры нет — точка/направление едут в запросе
## (SpellCasterComponent.set_net_aim). Фолбэк для копии без камеры —
## прежняя оценка от тела (_net_aim_estimate).
func _net_camera_aim(skill_id: String) -> Dictionary:
    var max_range := 40.0
    var skill = SkillDB.get_skills().get(skill_id)
    if skill != null and "max_range" in skill:
        max_range = float(skill.max_range)
    var cam = get_node_or_null("SpringArm3D/Camera3D")
    if cam == null:
        return {"point": _net_aim_estimate(), "dir": -global_transform.basis.z}
    var cam_pos: Vector3 = cam.global_position
    var fwd: Vector3 = -cam.global_transform.basis.z
    var end := cam_pos + fwd * max_range
    var q := PhysicsRayQueryParameters3D.create(cam_pos, end)
    q.exclude = [get_rid()]
    var res = get_world_3d().direct_space_state.intersect_ray(q)
    var point: Vector3 = end
    if res and res.has("position"):
        point = res.position
    return {"point": point, "dir": fwd}

## Фолбэк-прицел копии без камеры (тело + 1.2 м, вперёд тела): в use_skill
## больше не участвует — только когда камеры нет вовсе.
func _net_aim_estimate() -> Vector3:
    return global_position + Vector3(0, 1.2, 0) - global_transform.basis.z * 10.0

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
## Воскрешение по серверному событию (29.11.26, баг «после смерти не
## респавнится»): раньше is_dying оставался true навсегда, все касты и урон
## отклонялись, модель оставалась спрятанной. Сервер шлёт HP и точку спавна —
## здесь только состояние игрока, позицию/коллайдер ставит PlayerSpawner.
func respawn() -> void:
    is_dying = false
    player_hp = MAX_HP
    velocity = Vector3.ZERO
    input_locked = false
    # t_0078: респавн НА МЕСТЕ (раньше оффлайн-смерть перезагружала арену).
    global_position = _spawn_point
    reset_physics_interpolation()
    var col = get_node_or_null("CollisionShape3D")
    if col:
        col.set_deferred("disabled", false)
    var rag = get_node_or_null("Ragdoll")
    if rag and rag.has_method("clear"):
        rag.clear()
    if graphics_wrapper:
        graphics_wrapper.show()
    set_physics_process(true)
    if _respawn_ui != null and is_instance_valid(_respawn_ui):
        _respawn_ui.visible = false
    _respawn_left = 0.0
    update_hud()

func _net_die() -> void:
    is_dying = true
    # t_0078: скелетный рэгдролл = РЕАЛЬНЫЙ скин падает физикой. Меш скрываем
    # ТОЛЬКО если скелета нет (тогда падает кукла-капсула). Раньше здесь
    # graphics_wrapper.hide() стоял безусловно — юзер видел «маленькую болванку»
    # вместо своего персонажа.
    var skeletal := false
    var rag = get_node_or_null("Ragdoll")
    if rag and rag.has_method("activate"):
        skeletal = rag.activate(MAX_HP, Vector3(0, 1, 0))
    if graphics_wrapper and not skeletal:
        graphics_wrapper.hide()
    var col = get_node_or_null("CollisionShape3D")
    if col:
        col.set_deferred("disabled", true)

func unlearn_cleanup(skill_id: String):
    var action_bar = get_node_or_null("ActionBar")
    if action_bar and action_bar.has_method("remove_skill"):
        action_bar.remove_skill(skill_id)

## Ввод целиком переехал в PlayerInput (LocalPlayerRig/PlayerInput, локальный
## слой — спец 05-ответ В1/В3). Здесь остался только прокси для проб:
## probe_mouse_gate зовёт player._gui_blocks_capture.
func _gui_blocks_capture() -> bool:
    var pi = get_node_or_null("LocalPlayerRig/PlayerInput")
    if pi == null:
        return false
    return pi.call("_gui_blocks_capture")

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
    # t_0078: обратный отсчёт до респавна (оффлайн).
    if is_dying and _respawn_left > 0.0:
        _respawn_left = maxf(0.0, _respawn_left - delta)
        _update_respawn_label()
        if _respawn_left <= 0.0:
            respawn()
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

## Диагностика ФИКС 2 (06-ответ): счётчики источников симуляции. Норма в
## сети: dbg_sim_physics == 0, dbg_sim_rollback растёт (один _simulate на
## тик netfox); оффлайн — наоборот. Читает probe_net_no_double_sim.
var dbg_sim_physics := 0
var dbg_sim_rollback := 0
## Кэш автолоада NetworkTime (достаём по пути — см. _net_physics_factor).
var _net_time: Node = null
## Отложенный телепорт (warp_to): применяется в _rollback_tick на СВЕЖЕМ тике —
## прямая запись global_position в сети затирается restore'ом ре-симуляции
## прошлых тиков netfox (кольцо дуэли не удержалось в probe_net_duel_lag,
## прогон 3: 1011.9 м). INF = пусто.
## БАГ 29.11.26 «avarп откатывает назад»: одноразовый _warp_pending терялся —
## netfox ре-симулировал тик варпа из истории, restore возвращал позицию ДО
## варпа, а повторно флаг уже не применялся (гейт: серверная копия доезжала
## Δxz=12 м и возвращалась в спавн). Поэтому варп пишется ещё и в карту ПО
## ТИКАМ (_warp_by_tick) — детерминирован при ре-симуляции того же тика.
var _warp_pending: Vector3 = Vector3.INF
var _warp_by_tick: Dictionary = {}  # int tick -> Vector3
## Полный трансформ для переноса через портал (position + rotation): те же
## тик-карты, что у warp_to, но с поворотом (портал разворачивает тело на 180°).
var _warp_transform_pending: Transform3D
var _warp_transform_by_tick: Dictionary = {}  # int tick -> Transform3D
var _warp_transform_has: bool = false

func _physics_process(delta):
    # ФИКС 2.1 (06-ответ): в сети симуляция ТОЛЬКО в _rollback_tick. Двойной
    # вызов (_physics_process + _rollback_tick) давал 2-4 move_and_slide на
    # игрока за кадр и постоянные откаты netfox. Ввод в сети собирается в
    # before_tick_loop (см. _ready); оффлайн — единственный сценарий здесь.
    if NetRole.is_offline():
        _capture_input()
        dbg_sim_physics += 1
        _simulate(delta)

## Ре-симуляция прошлых тиков (netfox rollback, C-блок: сервер-авторитет).
## Код тот же, что у текущего тика; ввод — из NetInputProxy, поэтому сервер
## честно повторяет тики с тем вводом, что прислал клиент, а владелец
## предсказывает вперёд своим локальным вводом.
func _rollback_tick(delta: float, _tick: int, is_fresh: bool) -> void:
    if not _net_sim_allowed():
        return
    dbg_sim_rollback += 1
    # Warp (телепорт дуэльного кольца): применяется в rollback-тике — после
    # restore'а ре-симуляции, до _simulate, тогда запись не затирается.
    # БАГ 29.11.26: раньше только на is_fresh и одноразово — серверная копия
    # доезжала до точки, но ре-симуляция прошлого тика возвращала её в спавн
    # (гейт teleport: max_Δxz=12 м, финальная позиция x=0). Теперь карта по
    # тикам делает тот же варп и при повторной симуляции этого же тика.
    var warp: Vector3 = Vector3.INF
    if _warp_by_tick.has(_tick):
        warp = _warp_by_tick[_tick]
    elif is_fresh and _warp_pending != Vector3.INF:
        warp = _warp_pending
        _warp_by_tick[_tick] = warp
        _warp_pending = Vector3.INF
    if warp != Vector3.INF:
        global_position = warp
        velocity = Vector3.ZERO
        # ФИКС t_0055: телепорт без сброса истории physics_interpolation даёт
        # «резинку» — движок интерполирует рендер ОТ СТАРОЙ точки к новой
        # несколько кадров. Тот же паттерн уже в MovingDummy.
        reset_physics_interpolation()
    # Полный трансформ портала — применяется в том же тике и детерминирован
    # при ре-симуляции (иначе netfox restore возвращает тело до входа).
    if _warp_transform_by_tick.has(_tick):
        global_transform = _warp_transform_by_tick[_tick]
        velocity = Vector3.ZERO
        reset_physics_interpolation()
    elif is_fresh and _warp_transform_has:
        global_transform = _warp_transform_pending
        velocity = Vector3.ZERO
        _warp_transform_by_tick[_tick] = _warp_transform_pending
        _warp_transform_has = false
        reset_physics_interpolation()
    # ФИКС 2.2 (06-ответ): тик netfox (30 Гц) ≠ физ-тик (60 Гц). Масштаб
    # скорости применяется ВНУТРИ _simulate вокруг move_and_slide — на входе
    # тика он стёрся бы: на полу _simulate каждый тик ПЕРЕЗАПИСЫВАЕТ
    # velocity.x/z из run_speed (ловили ровно ×0.5 скорости в
    # probe_net_no_double_sim).
    _simulate(delta)

## Публичный телепорт (кольцо дуэли DuelManager). В сети — через _warp_pending
## (см. _rollback_tick); оффлайн — прямая запись, rollback'а нет.
func warp_to(pos: Vector3) -> void:
    if NetRole.is_offline():
        global_position = pos
        velocity = Vector3.ZERO
    else:
        _warp_pending = pos
        # Привязка к тику только для СВЕЖЕГО warp_to: сервер/владелец зовёт
        # warp_to вне rollback-тика (из игрового кода). Повторная ре-симуляция
        # этого тика получит ту же точку из _warp_by_tick.
        var nt = get_node_or_null("/root/NetworkTime")
        if nt != null:
            _warp_by_tick[int(nt.get("tick"))] = pos

## Полный трансформ портала (позиция + разворот) через безопасный сетевой путь.
## Прямая запись global_transform вне rollback-тика перезаписывается netfox
## restore — гейт probe_net_portal_walk: хост переносился и возвращался
## в точку входа (peak=0). Повтор той же тик-карты держит результат.
func warp_transform_to(transform: Transform3D) -> void:
    if NetRole.is_offline():
        global_transform = transform
        velocity = Vector3.ZERO
    else:
        _warp_transform_pending = transform
        _warp_transform_has = true
        var nt = get_node_or_null("/root/NetworkTime")
        if nt != null:
            _warp_transform_by_tick[int(nt.get("tick"))] = transform

## Factor тика netfox (физ-Гц / tickrate). Автолоад достаём по пути, не по
## имени: check_parse грузит скрипты поодиночке, прямая ссылка на имя
## автолоада там не компилируется (ССОТ-правило PlayerSpawner).
##
## ИСТОРИЯ (28.11.26, баг юзера «хост → медленный перс»): ФИКС 2.2 держал
## константу физ-Гц/tickrate, веря «move_and_slide всегда шагает фикс.
## физ-дельтой» — опровергнуто probe_host_cost_win.gd: из _process
## move_and_slide шагает ДЕЛЬТОЙ КАДРА (Z-сэмплы: 0.0147 м/тик при 1.4мс
## кадрах = v×2.0×frame_delta), при fps ≠ 60 скорость падала до 0.16x.
## ФИКС: тик-луп в физ-контексте (project.godot netfox/time/sync_to_physics
## =true) — move_and_slide шагает фиксированной 1/60, ре-симуляции
## детерминированы. При sync_to_physics netfox принудительно tickrate =
## физ-Гц → фактор = 1.0. Контекст-зависимый physics_factor netfox
## (ticktime/process_delta) НЕ использовать: ре-симуляция в другом кадре
## шагала бы иначе — недетерминизм истории rollback-а.
func _net_physics_factor() -> float:
    if _net_time == null or not is_instance_valid(_net_time):
        _net_time = get_node_or_null("/root/NetworkTime")
    if _net_time == null:
        return 1.0
    var tickrate := maxf(float(_net_time.get("tickrate")), 1.0)
    return float(Engine.physics_ticks_per_second) / tickrate

## Право на локальную симуляцию. Оффлайн — единственный перс; сервер
## симулирует ВСЕ копии (свой перс + марионетки: ввод клиентов приходит
## через netfox); клиент — только своего (предсказание), марионеток ведёт
## серверное состояние (RollbackSynchronizer + TickInterpolator).
func _net_sim_allowed() -> bool:
    if NetRole.is_offline() or NetRole.is_server():
        return true
    return local_control

## Ввод → данные (NetInputProxy), только владелец персонажа. Гейты (фокус
## GUI = печать имени пресета, канал каста, свип телепорта) применяются
## ЗДЕСЬ: серверу уходит уже «приглушённый» ввод — ему не нужно знать про
## фокус GUI локальной машины. «Пульс Битвы» тоже здесь: это реакция на
## сырой ввод владельца, серверу её повторять не нужно.
func _capture_input() -> void:
    if not local_control:
        return
    var proxy = get_node_or_null("NetInputProxy")
    if proxy == null:
        return
    # Смерть: ввод в ноль (тело заморожено, Q30).
    if is_dying:
        proxy.move_dir = Vector2.ZERO
        proxy.space = false
        return
    # Поллинг идёт мимо системы событий: пока фокус у GUI (печать имени
    # пресета) — сырой ввод игры (WASD/Space) игнорируем.
    var typing: bool = get_viewport().gui_get_focus_owner() != null
    # Канал каста (метеор/гром): движение и прыжок заблокированы.
    var casting: bool = spell_caster != null and spell_caster.has_method("is_channeling") \
            and spell_caster.is_channeling()
    var locked: bool = typing or casting or input_locked
    proxy.move_dir = Vector2.ZERO if locked else Vector2(
        int(Input.is_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT)) - int(Input.is_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT)),
        int(Input.is_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN)) - int(Input.is_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP))
    )
    proxy.space = (not locked) and Input.is_key_pressed(KEY_SPACE)
    # ФИКС 1.4 (06-ответ): НИКОГДА не читать rotation.y с тела — его каждый
    # физкадр перезаписывает netfox-стейт. Yaw — из накопителя мыши
    # PlayerInput. Фолбэк на rotation.y — только для голых проб без rig.
    var pi = get_node_or_null("LocalPlayerRig/PlayerInput")
    proxy.yaw = pi.input_yaw if pi != null else rotation.y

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

## Сбор ввода по сетевому тику (ФИКС 1.3, 06-ответ): netfox зовёт ПЕРЕД
## откатом/применением состояний. Сигнал before_tick_loop — БЕЗ аргументов.
func _net_before_tick_loop() -> void:
    _capture_input()

## Симуляция одного тика движения (текущий — из _physics_process, прошлые —
## из _rollback_tick). Ввод читается ИЗ NetInputProxy (данные), не из Input:
## сервер и предсказание идут по одному коду. Сервер так же симулирует и
## марионеток — ввод тех приходит ему через rollback.
func _simulate(delta: float) -> void:
    # Смерть (Q30, фидбэк юзера «перс падает сквозь пол»): тело заморожено —
    # коллизия отключена, гравитация не тянет капсулу под пол, камера не ныряет.
    if is_dying:
        velocity = Vector3.ZERO
        return
    var proxy = get_node_or_null("NetInputProxy")
    var input_dir: Vector2 = proxy.move_dir if proxy != null else Vector2.ZERO
    var space_pressed: bool = proxy.space if proxy != null else false
    # Yaw тела — ВВОД владельца (ФИКС 1, 06-ответ): угол копит PlayerInput.
    # input_yaw, сюда он приходит через proxy.yaw. Тело НИКЕМ больше не
    # крутится напрямую — только здесь, на сим-тике; на сервере это
    # авторитетное применение yaw клиента.
    if proxy != null:
        rotation.y = proxy.yaw

    var local_dir = Vector3(input_dir.x, 0, input_dir.y)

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
            net_on_floor = is_on_floor()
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
    # ФИКС 2.2 (06-ответ): тик покрывает 1/30 с, move_and_slide шагает по
    # константной физ-дельте 1/60 (Godot сам: «calling from _process as well
    # as from _physics_process») → скорость ×2 только на время вызова.
    # Поле velocity остаётся честным (m/s) — netfox-стейт и предсказание
    # клиента едут по одинаковым сырым значениям.
    var mf := 1.0 if NetRole.is_offline() else _net_physics_factor()
    velocity *= mf
    move_and_slide()
    velocity /= mf
    # Для АНИМАЦИИ марионетки: на сервере это честный is_on_floor симуляции,
    # он уходит клиенту как state-свойство netfox (is_grounded() его читает).
    net_on_floor = is_on_floor()
    _update_camera_pivot()

## Q44-R: пивот камеры и фазовый перенос через порталы вынесены в
## Logic/Player/PlayerCameraRig.gd (Presentation-слой). Три фазы (0/1/2),
## rigid-формулы и страховки — там же, дословно из исходника.
func _update_camera_pivot() -> void:
    if _cam_rig != null:
        _cam_rig.step()

# --- Респавн оффлайн (t_0078) -------------------------------------------------
# Жалоба юзера 05.12.26: «при смерти персонажа не респавнится перс». Старый путь
# делал change_scene_to_file(MainArena) через 2.5 с — без таймера на экране и с
# полной перезагрузкой арены. Теперь: обратный отсчёт 10 с на экране → респавн
# НА МЕСТЕ (HP, позиция спавна, коллизия, визуал, скелет).

const RESPAWN_DELAY := 10.0

var _spawn_point := Vector3.ZERO
var _respawn_left := 0.0
var _respawn_ui: CanvasLayer = null
var _respawn_label: Label = null

func _capture_spawn_point() -> void:
    # Точка спавна снимается ОТЛОЖЕННО: MainArena._ready() переставляет
    # игрока на маркер спавна уже ПОСЛЕ нашего _ready.
    _spawn_point = global_position

func _start_respawn_countdown() -> void:
    _respawn_left = RESPAWN_DELAY
    _ensure_respawn_ui()
    _respawn_ui.visible = true
    _update_respawn_label()
    set_process(true)

func _ensure_respawn_ui() -> void:
    if _respawn_ui != null and is_instance_valid(_respawn_ui):
        return
    _respawn_ui = CanvasLayer.new()
    _respawn_ui.name = "RespawnUI"
    _respawn_ui.layer = 100
    _respawn_label = Label.new()
    _respawn_label.name = "RespawnLabel"
    _respawn_label.set_anchors_preset(Control.PRESET_FULL_RECT)
    _respawn_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    _respawn_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    _respawn_label.add_theme_font_size_override("font_size", 64)
    _respawn_label.add_theme_color_override("font_color", Color(1.0, 0.25, 0.2))
    _respawn_label.add_theme_color_override("font_outline_color", Color.BLACK)
    _respawn_label.add_theme_constant_override("outline_size", 10)
    _respawn_ui.add_child(_respawn_label)
    add_child(_respawn_ui)

func _update_respawn_label() -> void:
    if _respawn_label == null:
        return
    _respawn_label.text = "ВЫ ПОГИБЛИ\nРеспавн через %d" % int(ceil(_respawn_left))
