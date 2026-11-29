extends "res://Logic/Skills/Effect.gd"

# НОВАЯ ДЕТАЛЬКА: Наносит урон всем в радиусе и спавнит эффект
const DecalFrames = preload("res://Graphics/DecalFrames.gd")
const AnimatedDecalComponent = preload("res://Graphics/AnimatedDecalComponent.gd")

@export var radius: float = 5.0
@export var damage: int = 30
@export var vfx_scene: PackedScene
## Центр AoE = кастер, а не точка прицела (Q16 Шаг 2: Бас-Дроп барда, Шаг 6).
## false — старое поведение (центр в точке прицела), ничего не меняется.
@export var center_on_caster: bool = false

func apply(caster: Node, context: Dictionary) -> void:
    var target_pos: Vector3 = context.get("target_pos", caster.global_position)
    if center_on_caster:
        target_pos = caster.global_position

    # 1. Воспроизводим визуальный эффект в точке прицела
    if vfx_scene:
        var vfx = vfx_scene.instantiate()
        var tree = caster.get_tree()
        var world = tree.current_scene if (tree and tree.current_scene) else caster.get_parent()
        world.add_child(vfx)
        vfx.global_position = target_pos

    # 1.5. Кольцо ударной волны на поверхности (аним. декаль 4.8).
    _spawn_shockwave(caster, target_pos)

    # 2. Выполняем физический запрос сферы для поиска врагов
    var space_state = caster.get_world_3d().direct_space_state
    var shape = SphereShape3D.new()
    shape.radius = radius
    
    var query = PhysicsShapeQueryParameters3D.new()
    query.shape = shape
    query.transform = Transform3D(Basis(), target_pos)
    
    # Исключаем самого игрока, чтобы он не взорвал сам себя
    if caster.has_method("get_rid"):
        query.exclude = [caster.get_rid()]
        
    var results = space_state.intersect_shape(query)
    # Q16 Шаг 6: context-множители Потока Барда: урон × stance_power
    # (tier-карта через provider), отброс × knockback_mult (Бас-Дроп).
    var dmg: int = int(round(float(damage) * float(context.get("damage_mult", 1.0)) \
            * float(context.get("stance_power", 1.0))))
    var kb: float = float(context.get("knockback_mult", 1.0))
    var hit: Array = []
    for res in results:
        var collider = res.collider
        hit.append(collider)
        if collider.has_method("take_damage"):
            # Отброс рэгдолла: от центра взрыва к жертве.
            var from_blast := Vector3.ZERO
            var c3d := collider as Node3D
            if c3d:
                from_blast = (c3d.global_position - target_pos) * kb
            _apply_hit(collider, dmg, from_blast, caster)

    # Лаг-компенсация (Фаза 3): игрок, промахнутый по ЖИВОЙ позиции (сервер
    # видит его новее, чем кастер), перепроверяется по rewound-позиции из
    # кольца 20 тиков — удар засчитывается, если взрыв накрыл цель там, где
    # её видел кастер. Вне активного отката rewound_position = живая позиция
    # (проверка вырождается в повторный замер и лишних хитов не даёт).
    var lag := caster.get_node_or_null("/root/LagCompensation")
    if lag != null:
        for p in caster.get_tree().get_nodes_in_group("players"):
            var n3 := p as Node3D
            if n3 == null or not is_instance_valid(n3) or hit.has(n3):
                continue
            if not n3.has_method("take_damage"):
                continue
            var rp: Vector3 = lag.rewound_position(n3)
            if rp.distance_to(target_pos) <= radius:
                _apply_hit(n3, dmg, (rp - target_pos) * kb, caster)

## Кольцо ударной волны: ищем поверхность под точкой (прицел мог быть на
## стене — тогда кольцо ляжет на неё), диаметр = 2 * radius AoE.
func _spawn_shockwave(caster: Node, target_pos: Vector3) -> void:
    var world: World3D = caster.get_world_3d()
    var ground := AnimatedDecalComponent.ground_hit_below(world, target_pos)
    var pos: Vector3
    var normal: Vector3
    if ground.is_empty():
        # Поверхности под точкой нет — кладём декаль в точке прицела, нормаль UP.
        pos = target_pos
        normal = Vector3.UP
    else:
        pos = ground.position
        normal = ground.normal
    var scene = caster.get_tree().current_scene if caster.get_tree() else null
    if not scene:
        return
    var frames := DecalFrames.shockwave_ring(Color(1.0, 0.9, 0.5))
    var decal := AnimatedDecalComponent.new()
    decal.configure(frames, 12.0, 1.6, radius * 2.0)
    scene.add_child(decal)
    decal.place(pos, normal)

## Урон идёт через сетевой слой (SPEC §Вопрос 4): в сети считает только сервер,
## клиент рисует визуал. NetCombatAPI — class_name (не автолоад), поэтому
## компилируется и в check_parse.
static func _apply_hit(target: Node, amount: int, impulse: Vector3, caster: Node) -> void:
    if target == null or not is_instance_valid(target):
        return
    if not NetCombatAPI.damage_enabled():
        return
    var nc := _net_combat()
    if nc != null and nc.has_method("apply_damage"):
        nc.apply_damage(target, amount, impulse, caster)
    elif target.has_method("take_damage"):
        target.take_damage(amount, impulse)

static func _net_combat() -> Node:
    var tree := Engine.get_main_loop() as SceneTree
    if tree == null:
        return null
    return tree.root.get_node_or_null("NetCombat")
