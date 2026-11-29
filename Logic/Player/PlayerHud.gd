extends CanvasLayer
## HUD игрока (SPEC: Presentation). Вынесено из PlayerController: серверная
## логика не должна создавать CanvasLayer/ProgressBar (на headless это мусор
## и лишние вызовы). Создаётся только у локального игрока.
##
## 19.11.26 (верб. юзера): панель HP по центру снизу, НАД панелью скиллов,
## цифры «20/100» вместо процентов. Оффсеты явные (паттерн TeleportMenu):
## низ экрана, 300×28, зазор над ActionBar (слоты 55 px при y=-80).

const MAX_HP := 100

var hp_bar: ProgressBar = null
var hp_label: Label = null

func _ready() -> void:
    name = "PlayerHUD"
    hp_bar = ProgressBar.new()
    hp_bar.custom_minimum_size = Vector2(300, 28)
    hp_bar.anchor_left = 0.5
    hp_bar.anchor_right = 0.5
    hp_bar.anchor_top = 1.0
    hp_bar.anchor_bottom = 1.0
    hp_bar.offset_left = -150
    hp_bar.offset_right = 150
    hp_bar.offset_top = -116
    hp_bar.offset_bottom = -88
    hp_bar.max_value = MAX_HP
    hp_bar.value = MAX_HP
    hp_bar.show_percentage = false
    var sb = StyleBoxFlat.new()
    sb.bg_color = Color(0.2, 0.7, 0.2, 1.0)
    hp_bar.add_theme_stylebox_override("fill", sb)
    add_child(hp_bar)

    # Баг 6 (юзер 28.11.26 «цифры хп выше, в центре экрана прямо на прицеле»):
    # Label был PRESET_FULL_RECT + центровка → «20/100» рендерился В ЦЕНТРЕ
    # ЭКРАНА (на прицеле), а не на полоске HP. Теперь — ровно по прямоугольнику
    # полоски (те же якоря/оффсеты): текст лежит НА полосе внизу.
    hp_label = Label.new()
    hp_label.anchor_left = hp_bar.anchor_left
    hp_label.anchor_right = hp_bar.anchor_right
    hp_label.anchor_top = hp_bar.anchor_top
    hp_label.anchor_bottom = hp_bar.anchor_bottom
    hp_label.offset_left = hp_bar.offset_left
    hp_label.offset_right = hp_bar.offset_right
    hp_label.offset_top = hp_bar.offset_top
    hp_label.offset_bottom = hp_bar.offset_bottom
    hp_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    hp_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    hp_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
    add_child(hp_label)
    set_hp(MAX_HP)

func set_hp(hp: int) -> void:
    if hp_bar != null:
        hp_bar.value = hp
    if hp_label != null:
        hp_label.text = "%d/%d" % [hp, MAX_HP]
