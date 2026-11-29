extends "res://Logic/Skills/Effect.gd"

const ProjectilePool = preload("res://Logic/Skills/ProjectilePool.gd")

@export var projectile_scene: PackedScene
@export var offset_y: float = 1.2
## Спавн от ПРАВОЙ кисти (план 17.11.26 Шаг 3) — context.cast_origin.
@export var spawn_from_hand: bool = false
## Задержка спавна от нажатия (с), 0 = инстант: снаряд рождается в момент
## выброса руки в клипе, из ЖИВОЙ позиции кисти (Effect.hand_pos).
@export var spawn_delay: float = 0.0

func apply(caster: Node, context: Dictionary) -> void:
    if not projectile_scene:
        return
    # Фаза 3 (ProjectileManager): на клиенте визуал снаряда приезжает
    # s2c-событием менеджера (с catch-up) — локальный спавн его продублировал бы.
    if NetCombatAPI.visual_only():
        return

    var target = context.get("target_node")
    if not target:
        return

    if spawn_delay > 0.0:
        await caster.get_tree().create_timer(spawn_delay).timeout
        # За время ожидания кастер/цель могли умереть.
        if not is_instance_valid(caster) or not caster.is_inside_tree():
            return
        if not is_instance_valid(target):
            return
        if spawn_from_hand:
            context["cast_origin"] = hand_pos(caster, context.get("hand", "Right"))

    var tree = caster.get_tree()
    var parent = tree.current_scene if tree and tree.current_scene else caster.get_parent()
    if not parent:
        return

    var proj = ProjectilePool.acquire(projectile_scene, parent)

    # damage_mult (Q38 элита): урон молнии × множителю кастера (кастер-фильтр
    # у гоминга свой — set_caster ниже).
    var dmg_mult := float(context.get("damage_mult", 1.0))
    if dmg_mult != 1.0 and "damage" in proj:
        proj.damage = int(proj.damage * dmg_mult)

    var origin: Vector3 = caster.global_position + Vector3(0, offset_y, 0)
    if spawn_from_hand and context.has("cast_origin"):
        origin = context["cast_origin"]
    proj.global_position = origin

    # Передаем цель в снаряд для работы самонаведения
    if proj.has_method("set_target"):
        proj.set_target(target)

    # Передаем кастера, чтобы избежать попадания по себе
    if proj.has_method("set_caster"):
        proj.set_caster(caster)

    # Фаза 3: сервер объявляет снаряд клиентам (копия догонит по target_path).
    var pm := caster.get_node_or_null("/root/ProjectileManager")
    if pm != null and pm.has_method("register_spawn"):
        pm.register_spawn(proj, projectile_scene.resource_path, target)