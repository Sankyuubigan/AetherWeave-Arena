extends StaticBody3D
## АДАПТЕР СОВМЕСТИМОСТИ (Фаза 0, SPEC §В3).
##
## Логика здоровья переехала в `Logic/Combat/HealthComponent.gd` (extends Node):
## чистые правила HP/редукции/отражения — без физики и без презентации.
##
## Этот файл остаётся для СТАРЫХ сцен и генераторов (dummy.tscn, MainArena,
## probe_health_buffs, test_energy_blade, MovingDummy/FriendlyDummy и т.д.), где
## скрипт висит на StaticBody3D. Он держит ТОЛЬКО физику/представление:
## полоску HP, рэгдолл, скрытие меша, коллизию. Расчёты делегирует ядру.
##
## Новый код должен использовать Combat/HealthComponent + Hurtbox + CombatFeedback.

const Core = preload("res://Logic/Combat/HealthComponent.gd")
const Feedback = preload("res://Logic/Combat/CombatFeedback.gd")

@export var max_health: int = 100:
    set(v):
        max_health = v
        if _core != null:
            _core.max_health = v
            _sync_bar()

var is_friendly: bool = false # Флаг для определения фракции (цвет полоски)
@export var damage_reduction: float = 0.0:
    set(v):
        damage_reduction = clampf(v, 0.0, 0.5)
        if _core != null:
            _core.damage_reduction = damage_reduction
@export var reflect_ratio: float = 0.0:
    set(v):
        reflect_ratio = clampf(v, 0.0, 0.6)
        if _core != null:
            _core.reflect_ratio = reflect_ratio

## Купол Потока Барда: пробрасывается в ядро.
var damage_interceptor: Callable = Callable():
    set(v):
        damage_interceptor = v
        if _core != null:
            _core.damage_interceptor = v

signal damage_reflected(attacker: Node, reflected_dmg: int, hit_pos: Vector3)
signal damaged(amount: int, attacker: Node, hit_pos: Vector3)
signal healed(amount: int)
signal died(impulse_dir: Vector3, amount: int)

var hp_bar: ProgressBar
var floating_sprite: Sprite3D
## B.7.6: цвет полоски пересчитывается по арбитру (см. _process).
var _bar_color: Color = Color(0.2, 0.9, 0.2, 1.0)
var _tint_accum: float = 0.0

var _core: Node = null

# Совместимые свойства: старый код читает и ПИШЕТ их напрямую
# (FriendlyDummy ставит current_health, тесты — is_dead).
var current_health: int:
    get:
        return _core.current_health if _core != null else max_health
    set(v):
        if _core != null:
            _core.current_health = v
            _sync_bar()
var is_dead: bool:
    get:
        return _core.is_dead if _core != null else false
    set(v):
        if _core != null:
            _core.is_dead = v

func _ready():
    add_to_group("aim_targets") # AIM ASSIST Q29: цель наведения (фракция в is_friendly)

    _core = Core.new()
    _core.name = "HealthCore"
    _core.max_health = max_health
    _core.damage_reduction = damage_reduction
    _core.reflect_ratio = reflect_ratio
    _core.is_friendly = is_friendly
    if damage_interceptor.is_valid():
        _core.damage_interceptor = damage_interceptor
    # Возрождение идёт через НАШ respawn(): подклассы (MovingDummy) его
    # переопределяют — сброс позиции и маршрута должен сохраниться.
    _core.respawn_handler = respawn
    add_child(_core)

    # Проброс сигналов ядра наружу (старые подписчики не ломаются).
    _core.damage_reflected.connect(_on_core_reflected)
    _core.damaged.connect(_on_core_damaged)
    _core.healed.connect(_on_core_healed)
    _core.died.connect(_on_core_died)
    _core.respawned.connect(_on_core_respawned)
    _core.health_changed.connect(_on_health_changed)

    var mesh = get_node_or_null("MeshInstance3D")
    if mesh:
        mesh.position.y = 0.0

    _build_hp_bar()

    # Цифры урона/лечения и боевая музыка — отдельный клиентский узел
    # (SPEC §В3: HealthComponent не знает про DamageNumbers/MusicDirector).
    # На headless CombatFeedback сам отключается первым же _ready.
    var feedback = Feedback.new()
    feedback.name = "CombatFeedback"
    feedback.health = _core
    feedback.anchor = self
    add_child(feedback)

func _build_hp_bar() -> void:
    var viewport = SubViewport.new()
    viewport.transparent_bg = true
    viewport.size = Vector2(250, 40)
    viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
    add_child(viewport)

    hp_bar = ProgressBar.new()
    hp_bar.set_anchors_preset(Control.PRESET_FULL_RECT)
    # Баг 6 (юзер 28.11.26 «цифры хп выше, в центре экрана прямо на прицеле»):
    # «100%» на плашке манекена — постоянная цифра, висевшая на 2.5 м ровно в
    # прицеле 3-го лица. У всех остальных врагов процент выключен
    # (HellEnemyBase/JellyHealth/PlayerHud) — манекен был единственным исключением.
    hp_bar.show_percentage = false
    hp_bar.max_value = max_health
    hp_bar.value = max_health

    var sb_bg = StyleBoxFlat.new()
    sb_bg.bg_color = Color(0.1, 0.1, 0.1, 0.8)
    var sb_fg = StyleBoxFlat.new()
    # 29.11.26 (07-ответ спеца, B.7.6): цвет полоски — НЕ статичный is_friendly,
    # а арбитр: красный, если локальный игрок может бить владельца (PvP-зона,
    # дуэль, враг). Пересчёт каждый кадр — в _process (см. _tint_hp_bar).
    sb_fg.bg_color = Color(0.2, 0.9, 0.2, 1.0)

    hp_bar.add_theme_stylebox_override("background", sb_bg)
    hp_bar.add_theme_stylebox_override("fill", sb_fg)
    viewport.add_child(hp_bar)

    floating_sprite = Sprite3D.new()
    floating_sprite.texture = viewport.get_texture()
    floating_sprite.billboard = BaseMaterial3D.BILLBOARD_ENABLED
    # 2.5 м — плашка висела в зоне прицела 3-го лица (баг 6); 2.05 = уровень
    # головы капсулы 1.8 м (та же высота, что у врагов HellEnemyBase).
    floating_sprite.position.y = 2.05
    add_child(floating_sprite)

func _sync_bar() -> void:
    if hp_bar != null and _core != null:
        hp_bar.max_value = _core.max_health
        hp_bar.value = _core.current_health

## B.7.6 (07-ответ спеца): рамка/полоска краснеет, когда владельца можно бить
## (локальный игрок в PvP-зоне или цель — враг), и зеленеет вне боя. Считаем
## на редком таймере, а не каждый кадр: StyleBox меняется только при смене
## состояния (4 раза в секунду достаточно для HUD-подсказки).
func _process(delta: float) -> void:
    _tint_accum += delta
    if _tint_accum < 0.25:
        return
    _tint_accum = 0.0
    if hp_bar == null:
        return
    var want := CombatRules.hp_bar_color(self)
    if want == _bar_color:
        return
    _bar_color = want
    var sb := StyleBoxFlat.new()
    sb.bg_color = want
    hp_bar.add_theme_stylebox_override("fill", sb)

func _on_health_changed(current: int, maximum: int) -> void:
    if hp_bar != null:
        hp_bar.max_value = maximum
        hp_bar.value = current

# ── Представление: рэгдолл/меш/коллизия/полоска ────────────────────────────

func _on_core_reflected(attacker: Node, reflected_dmg: int, hit_pos: Vector3) -> void:
    damage_reflected.emit(attacker, reflected_dmg, hit_pos)

func _on_core_damaged(amount: int, attacker: Node, hit_pos: Vector3) -> void:
    damaged.emit(amount, attacker, hit_pos)

func _on_core_healed(amount: int) -> void:
    healed.emit(amount)

func _on_core_died(impulse_dir: Vector3, amount: int) -> void:
    # Рэгдолл-смерть (PhysicalBones3D, заказ юзера 18.11.26): компонент вешается
    # генератором сцены (build_dummy.gd). Отброс ∝ смертельному урону.
    var rag = get_node_or_null("Ragdoll")
    if rag and rag.has_method("activate"):
        rag.activate(amount, impulse_dir)

    var mesh = get_node_or_null("MeshInstance3D")
    if mesh and mesh is Node3D:
        (mesh as Node3D).hide()
    if floating_sprite != null:
        floating_sprite.hide()

    var col = get_node_or_null("CollisionShape3D")
    if col != null and col is CollisionShape3D:
        (col as CollisionShape3D).set_deferred("disabled", true)

    died.emit(impulse_dir, amount)

func _on_core_respawned() -> void:
    var mesh = get_node_or_null("MeshInstance3D")
    if mesh and mesh is Node3D:
        (mesh as Node3D).show()
    if floating_sprite != null:
        floating_sprite.show()

    var col = get_node_or_null("CollisionShape3D")
    if col != null and col is CollisionShape3D:
        (col as CollisionShape3D).set_deferred("disabled", false)

    _sync_bar()

# ── Публичный API (совместим со старым HealthComponent) ───────────────────

func take_damage(amount: int, impulse_dir: Vector3 = Vector3.ZERO, attacker: Node = null, is_reflected: bool = false):
    if _core != null:
        _core.take_damage(amount, impulse_dir, attacker, is_reflected)

func heal(amount: int):
    if _core != null:
        _core.heal(amount)

func die(impulse_dir: Vector3 = Vector3.ZERO, amount: int = max_health):
    if _core != null:
        _core.die(impulse_dir, amount)

func respawn():
    if _core != null:
        _core.respawn()
    _sync_bar()
