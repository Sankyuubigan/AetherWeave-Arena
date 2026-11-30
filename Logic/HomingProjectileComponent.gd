extends Area3D

## Q49: слой HURTBOXES (бит 8) = хитбоксы желе (Logic/JellyHitbox.gd) —
## снаряд ловит их контактом (Area3D дефолт-маска 1 софтбоди/хитбокс не видел).
## Назначается в _ready (в теле класса — Parse Error).

# Снизил скорость шаровой молнии до 6 м/с
const ProjectilePool = preload("res://Logic/Skills/ProjectilePool.gd")
const DecalFrames = preload("res://Graphics/DecalFrames.gd")
const AnimatedDecalComponent = preload("res://Graphics/AnimatedDecalComponent.gd")

@export var speed: float = 6.0
## База урона для сброса в пуле (Q38): элитный ×2.5 не «заражает» пул.
const BASE_DAMAGE := 35
@export var damage: int = BASE_DAMAGE

## Q34 (юзер 19.11.26): ретаргет мёртвой цели — ближайшая живая цель в этом
## радиусе от снаряда; никого — полёт дальше по инерции (не висим над трупом).
const RETARGET_RADIUS := 25.0

var target: Node3D
var caster: Node3D
var current_velocity: Vector3

var alive_time: float = 0.0
var shrinking: bool = false
var base_scale: Vector3 = Vector3.ONE

func set_target(t: Node3D):
    target = t
    if is_instance_valid(target):
        var aim_pos = target.global_position + Vector3(0, 1.0, 0)
        current_velocity = global_position.direction_to(aim_pos) * speed

func set_caster(c: Node3D):
    caster = c

func _ready():
    collision_mask = PhysicsLayers.MASK_PROJECTILE
    body_entered.connect(_on_body_entered)
    base_scale = scale

func _physics_process(delta):
    alive_time += delta
    
    if alive_time >= 15.0 and not shrinking:
        shrinking = true
        set_deferred("monitoring", false)
        set_deferred("monitorable", false)

    if shrinking:
        var shrink_progress = (alive_time - 15.0) / 3.0
        if shrink_progress >= 1.0:
            ProjectilePool.release(self)
            return
        scale = base_scale * (1.0 - shrink_progress)
    else:
        if is_instance_valid(target) and not _target_dead():
            var aim_pos = target.global_position + Vector3(0, 1.0, 0)
            var desired_dir = global_position.direction_to(aim_pos)

            var avoidance = _calculate_avoidance()
            desired_dir = (desired_dir + avoidance * 1.5).normalized()

            current_velocity = current_velocity.lerp(desired_dir * speed, delta * 3.0)
        else:
            # Q34: цель умерла (нода трупа валидна — is_instance_valid не
            # ловит смерть) → ближайшая живая цель в большом радиусе; нет
            # цели — current_velocity сохраняется, снаряд летит по инерции.
            var nxt = _retarget()
            if nxt:
                set_target(nxt)

    global_position += current_velocity * delta

## Q34: жива ли цель. Нода мёртвого врага остаётся в дереве (труп, респавн) —
## проверяем флаги смерти: is_dead у мобов, is_dying у игрока.
func _target_dead() -> bool:
    if not is_instance_valid(target):
        return true
    if "is_dead" in target and target.is_dead:
        return true
    if "is_dying" in target and target.is_dying:
        return true
    return false

## Q34: ближайшая живая цель с take_damage в радиусе RETARGET_RADIUS.
## Молния игрока не перебивается на союзников; молния бота (FFA) — на любого
## живого кроме кастера (игрок и другие боты — его враги). Кандидаты:
## aim_targets + группа player (игрок в aim_targets не входит).
func _retarget() -> Node3D:
    var tree := get_tree()
    if tree == null:
        return null
    # 29.11.26 (07-ответ спеца): «свой/чужой» — только арбитр CombatRules.
    # Раньше: `caster_friendly and n.is_friendly` — в PvP-зоне враг оставался
    # «своим» и молния не перецеливалась.
    var cands := tree.get_nodes_in_group("aim_targets")
    for p in TargetSelector.all_players(tree):
        cands.append(p)
    var best: Node3D = null
    var best_d: float = RETARGET_RADIUS
    for n in cands:
        if not is_instance_valid(n) or n == caster:
            continue
        if not CombatRules.is_hostile_pair(caster, n):
            continue
        if not n.has_method("take_damage"):
            continue
        if _is_dead_node(n):
            continue
        var d: float = global_position.distance_to(n.global_position)
        if d < best_d:
            best_d = d
            best = n
    return best

func _is_dead_node(n: Node) -> bool:
    if "is_dead" in n and n.is_dead:
        return true
    if "is_dying" in n and n.is_dying:
        return true
    return false

func _calculate_avoidance() -> Vector3:
    var avoidance = Vector3.ZERO
    var space = get_world_3d().direct_space_state
    
    var forward = current_velocity.normalized()
    if forward.length_squared() < 0.1: 
        return avoidance

    var right = forward.cross(Vector3.UP).normalized()
    var up = right.cross(forward).normalized()

    var rays = [
        forward,
        (forward + right * 0.5).normalized(),
        (forward - right * 0.5).normalized(),
        (forward + up * 0.5).normalized(),
        (forward - up * 0.5).normalized()
    ]

    var query = PhysicsRayQueryParameters3D.new()
    query.collide_with_areas = false
    
    var ex_rids = [get_rid()]
    if is_instance_valid(caster) and caster.has_method("get_rid"):
        ex_rids.append(caster.get_rid())
    query.exclude = ex_rids

    for ray_dir in rays:
        query.from = global_position
        query.to = global_position + ray_dir * 3.0
        var result = space.intersect_ray(query)
        
        if result and result.collider != target:
            var dist = global_position.distance_to(result.position)
            var force = (3.0 - dist) / 3.0
            avoidance += result.normal * force

    return avoidance

func _on_body_entered(body: Node):
    if body == caster or shrinking:
        return

    # 29.11.26 (07-ответ спеца, B.7.3): «свой/чужой» решает арбитр. Молния
    # союзника в коопе раньше била своих; в PvP-зоне, наоборот, должна бить
    # врага — is_hostile_pair знает оба случая.
    if caster != null and not CombatRules.is_hostile_pair(caster, body):
        ProjectilePool.release(self)
        return
    # Фаза 3: урон снаряда считает ТОЛЬКО сервер/оффлайн (как у игрока
    # take_damage) — клиентские копии ProjectileManager безвредны.
    if NetCombatAPI.damage_enabled() and body.has_method("take_damage"):
        # Q16 Шаг 6: meta-override урона (Нота-Рикошет Потока Барда) —
        # pooled-сцена шарится, урон живёт в meta до pooled_reset.
        var dmg: int = damage
        var refl := has_meta("is_reflected")
        if has_meta("override_damage"):
            dmg = int(get_meta("override_damage"))
        # Сигнатуры take_damage разнятся: PlayerController — (amount,
        # attacker: Node), HealthComponent/HellEnemyBase — (amount,
        # impulse_dir: Vector3, ...). Диспатч по ТИПУ второго параметра —
        # число аргументов их не различает, урон в игрока = SCRIPT ERROR.
        var _td_args: int = 1
        var _td_second_vector := false
        for m in body.get_method_list():
            if m.name == "take_damage":
                _td_args = m.args.size()
                if _td_args >= 2:
                    _td_second_vector = m.args[1].type == TYPE_VECTOR3
                break
        if _td_args >= 4 and refl and _td_second_vector:
            # Гвард пинг-понга ТЗ: рикошет летит с is_reflected=true.
            body.take_damage(dmg, current_velocity, caster, true)
        elif _td_second_vector:
            body.take_damage(dmg, current_velocity)
        elif _td_args >= 2:
            body.take_damage(dmg, caster)
        else:
            body.take_damage(dmg)

    # Электрический прожог (аним. декаль 4.8): мигающие дуги -> угасание.
    # Спавн ДО release — декаль живёт в current_scene независимо от пула.
    var scene := get_tree().current_scene if get_tree() else null
    if scene:
        var normal := AnimatedDecalComponent.surface_normal(
            get_world_3d(), global_position,
            current_velocity if current_velocity.length_squared() > 0.001 else Vector3.DOWN,
            Vector3.UP)
        var frames := DecalFrames.electric_scorch(Color(0.3, 0.85, 1.0))
        var decal := AnimatedDecalComponent.new()
        decal.configure(frames, 10.0, 4.0, 1.4)
        scene.add_child(decal)
        decal.place(global_position, normal)

    ProjectilePool.release(self)

func pooled_reset():
    # Полный сброс полёта: _ready при переиспользовании не вызывается.
    damage = BASE_DAMAGE  # Q38: сброс множителя элиты при возврате в пул
    # Q16 Шаг 6: meta-override рикошета не переживает пул.
    if has_meta("override_damage"):
        remove_meta("override_damage")
    if has_meta("is_reflected"):
        remove_meta("is_reflected")
    target = null
    caster = null
    current_velocity = Vector3.ZERO
    alive_time = 0.0
    shrinking = false
    scale = base_scale
    # Шлейф Trail3D: сброс истории при переиспользовании из пула.
    var ribbon := get_node_or_null("TrailRibbon")
    if ribbon and ribbon.has_method("clear"):
        ribbon.clear()