class_name PhysicsLayers
extends RefCounted
## Битовые значения и маски 3D-физ-слоёв (PRP Фаза 1, спец п.7).
## SSOT ИМЁН слоёв — project.godot [layer_names] (layer_N = бит 1 << (N-1));
## здесь — единственные числа битов в игровом коде: магические 1/2/4/8
## запрещены (PRP правило 3). Гейт фактических значений физики:
## Generators/probe_phys_layers.gd.

# ── Биты слоёв (имена — project.godot layer_names/3d_physics) ─────────────
const WORLD := 1          # layer_1: мир/пол/статика (тело игрока — легаси-дефолт)
const ENEMIES := 2        # layer_2: тела врагов (желе-мутант)
const PLAYER_BODY := 4    # layer_3: зона урона игрока (Hurtbox)
const HURTBOXES := 8      # layer_4: хитбоксы врагов (JellyHitbox)
const PROJECTILES := 16   # layer_5: тела снарядов
const INTERACTABLES := 32 # layer_6: интерактив (порталы и пр.)
const NAV_BLOCKERS := 64  # layer_7: блокеры навмеша (только сервер)
const RESERVED := 128     # layer_8: резерв

# ── Готовые маски (комбинации слоёв; поведение не меняют — только имена) ──
# Всё, во что может попасть урон: мир (тела игроков легаси-на слое мира),
# тела и хитбоксы врагов.
const MASK_SHOOTABLE := WORLD | ENEMIES | HURTBOXES
# Полёт снаряда: мир + хитбоксы врагов (бывшее «1 | 8», Q49).
const MASK_PROJECTILE := WORLD | HURTBOXES
# Лучи проверки препятствий/опоры (JellyBrain, спавн-пробы).
const MASK_GROUNDCHECK := WORLD
