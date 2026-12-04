extends Node
## Камера-пивот игрока (SPEC: Presentation). Вынесено из PlayerController,
## чтобы серверная логика не тащила камеру: rig создаётся ТОЛЬКО у локального
## игрока (PlayerController._ready проверяет NetRole.is_headless()).
##
## Q44-R (спец, баг №3 + чек-лист п.4): пивот камеры НЕ ребёнок тела —
## top_level, позиция ставится вручную каждый физ-тик. Три фазы:
## 0 — штатный след за телом; 1 — тело перенесено матрицей портала, камера
## продолжает жить на входной стороне: rigid-формула m⁻¹·(тело·офсет) =
## «поза, как будто тело не телепортировалось» (точная при любом yaw/pitch —
## M·(T·L) = (M·T)·L), аватар виден через окно; 2 — камера пересекла
## плоскость входа (cam_z + → −): pivot = m·pivot — ТОЧНО совпадает с обычным
## следом (ассоциативность умножения трансформов), дальше Фаза 0. Откат тела
## через выходной портал (мета p2_entry == partner) чистит меты — Фаза 0.
## Страховка спеца: Фаза 1 дольше 2 с — форс-резолв в штатный след.

var body: CharacterBody3D = null
var spring_arm: Node3D = null
var camera: Camera3D = null

## Pitch камеры — СКАЛЯР (SSOT). Читать его обратно из базиса пивота нельзя:
## в Фазе 1 базис маппится матрицей портала (произвольный yaw/наклон) и
## эйлер YXZ такого базиса возвращает мусор (гимбал-флип) → инверсия мыши,
## живущая и после деспавна порталов (регресс Q44-R, вердикт юзера 26.11.26).
var cam_pitch: float = 0.0
## Штатная collision_mask SpringArm (Фаза 1 глушит).
var arm_mask: int = 0
## Локальный оффсет пивота на теле.
var shoulder := Vector3.ZERO

var _p2_cam_prev := 1e9 # локальный z камеры у входного портала (кадр назад)
var _p2_t0_seen := 0    # t0 последнего захода (сброс prev на новый проход)

## Привязка к телу: вызывается из PlayerController._ready после поиска узлов.
func bind(p_body: CharacterBody3D, p_arm: Node3D, p_cam: Camera3D) -> void:
    body = p_body
    spring_arm = p_arm
    camera = p_cam
    if spring_arm == null:
        return
    spring_arm.add_excluded_object(body.get_rid())
    spring_arm.position.y = 0.5
    arm_mask = spring_arm.collision_mask
    shoulder = spring_arm.position
    cam_pitch = spring_arm.rotation.x  # стартовый наклон из сцены
    spring_arm.top_level = true
    # ФИКС t_0055 (сетевая дёрготня персонажа): пивот камеры пишется КАЖДЫЙ
    # кадр рендера из _process (см. _process ниже). При project.godot
    # physics_interpolation=true движок ДОПОЛНИТЕЛЬНО интерполирует трансформ
    # между физ-тика́ми, т.е. подставляет СТАРЫЙ снапшот вместо только что
    # выставленного — на экране это рывки камеры/перса при движении (мир при
    # этом гладкий: он рисуется без ручных записей). Узел, которым владеет
    # рендер-кадр, обязан быть ИСКЛЮЧЁН из движковой интерполяции: позицию он
    # и так берёт из body.get_global_transform_interpolated() — уже сглаженной.
    spring_arm.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF

## Мышь: pitch — только в скаляр (rotate_x по узлу в Фазе 1 работал по
## маппнутому базису, и эйлер от него инвертировал управление).
func apply_mouse(delta_y: float, sensitivity: float) -> void:
    cam_pitch = clampf(cam_pitch - delta_y * sensitivity, -1.2, 1.2)

func step() -> void:
    if spring_arm == null or body == null:
        return
    var entry = null
    if body.has_meta("p2_entry"):
        entry = body.get_meta("p2_entry")
        if entry == null or not (entry is Node3D) or not is_instance_valid(entry):
            entry = null
            body.remove_meta("p2_entry")
    var phase1: bool = entry != null
    var t0 := 0
    if phase1:
        t0 = int(body.get_meta("p2_t0"))
        if t0 != _p2_t0_seen:
            _p2_t0_seen = t0
            _p2_cam_prev = 1e9
    # В Фазе 1 пивот на входной стороне — пружина не должна ловить геометрию
    # портальной зоны; штатная маска возвращается в Фазе 0.
    spring_arm.collision_mask = 0 if phase1 else arm_mask
    var local := Transform3D(Basis(Vector3(1, 0, 0), cam_pitch), shoulder)
    if not phase1:
        spring_arm.global_transform = body.global_transform * local
        return
    var m: Transform3D = entry.call("portal_matrix")
    spring_arm.global_transform = m.affine_inverse() * (body.global_transform * local)
    spring_arm.reset_physics_interpolation()
    if Time.get_ticks_msec() - t0 > 2000:
        body.remove_meta("p2_entry")
        body.remove_meta("p2_t0")
        spring_arm.global_transform = body.global_transform * local
        return
    var cam_z: float = entry.to_local(camera.global_position).z
    if _p2_cam_prev > 0.0 and cam_z <= 0.0:
        spring_arm.global_transform = m * spring_arm.global_transform
        spring_arm.reset_physics_interpolation()
        body.remove_meta("p2_entry")
        body.remove_meta("p2_t0")
    else:
        _p2_cam_prev = cam_z

## ФИКС 1.7 (06-ответ спеца): нулевой лаг камеры локального игрока. В сети
## тело крутится только на сим-тиках netfox (30 Гц) — следовать basis тела
## значит рваный yaw между тиками. Мышь пишет input_yaw в PlayerInput:
## камера каждый кадр рендера берёт yaw НАПРЯМУЮ оттуда, позицию — из
## интерполированного тела (physics_interpolation=true). Портальные фазы
## не трогаем: ими владеет step() из физики (meta p2_entry).
var _input_yaw_node: Node = null

func _process(_delta: float) -> void:
    if body == null or spring_arm == null:
        return
    if _input_yaw_node == null or not is_instance_valid(_input_yaw_node):
        _input_yaw_node = body.get_node_or_null("LocalPlayerRig/PlayerInput")
    if _input_yaw_node == null:
        return  # rig отсутствует (марионетка/головной сервер) — камере нечем владеть
    if body.has_meta("p2_entry"):
        return  # Фаза 1/2 портала: ведёт step() из физического тика
    var yaw: float = float(_input_yaw_node.call("get_input_yaw"))
    var yaw_basis := Basis(Vector3.UP, yaw)
    var basis := yaw_basis * Basis(Vector3(1, 0, 0), cam_pitch)
    var pos: Vector3 = body.get_global_transform_interpolated().origin \
            + yaw_basis * shoulder
    spring_arm.global_transform = Transform3D(basis, pos)
