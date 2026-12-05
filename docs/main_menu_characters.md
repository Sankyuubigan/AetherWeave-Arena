# Главное меню и выбор персонажа — ССОТ

Статус: реализовано (t_0038). Поток входа в игру:

```
MainMenu.tscn  →  (host / join через NetworkManager)  →  CharacterSelect.tscn  →  MainArena.tscn
```

`project.godot`: `run/main_scene = res://Scenes/MainMenu.tscn`.
Прямой запуск `res://Scenes/MainArena.tscn` остаётся рабочим для отладки: меню не
проходится, `CharacterStore.menu_flow == false`, поэтому игрок спавнится со скином
по умолчанию из `player.tscn`.

## Файлы

| Файл | Роль |
|---|---|
| `Scenes/MainMenu.tscn` | стартовый экран (генерируется `Generators/build_main_menu.gd`) |
| `Graphics/MainMenu.gd` | UI меню: «Создать игру» / «Подключиться» / «Выход», статус |
| `Scenes/CharacterSelect.tscn` | экран выбора персонажа (`Generators/build_character_select.gd`) |
| `Graphics/CharacterSelect.gd` | раскладка экрана: карточка слева + превью справа + полоса галереи снизу |
| `Graphics/CharacterCreateForm.gd` | компонент: форма создания (имя, ошибки, «Создать»/«Отмена») |
| `Graphics/SkinGalleryStrip.gd` | компонент: полоса галереи скинов снизу (сетка 4 колонки) |
| `Graphics/CharacterDeleteDialog.gd` | компонент: модальное подтверждение удаления |
| `Graphics/CharacterPreview.gd` | компонент 3D-превью (`SubViewportContainer`): камера, свет, модель, Idle |
| `Graphics/CharacterSelectNet.gd` | компонент: роль в сессии, статусы, реакция на обрыв |
| `Logic/CharacterStore.gd` | автолоад: `user://characters.json` + реестр скинов |
| `Data/skins.json` | реестр скинов (id, display_name, scene, preview) |
| `Generators/verify_menu_load.gd` | гейт загрузки сцен/ресурсов/реестра |
| `Generators/verify_select_layout.gd` | гейт раскладки: галерея НЕ перекрывает превью, модель целиком в кадре |
| `Generators/verify_character_store.gd` | гейт карантина битого `characters.json` |
| `Generators/build_pack_skin.gd` | генератор скин-сцен пака Modular Outfits (`-- <skin_id>|all`) |
| `Generators/bake_dual_anim_lib.gd` | бейк merged-библиотек: Mixamo-треки + ретаргет на UE-риг |
| `Generators/anim_retarget_lib.gd` | ретаргет-математика (`name_map` для разных ригов) |
| `Generators/probe_skin_anim.gd` | гейт: клип реально двигает кости скина (`-- <skin_id>`) |
| `Graphics/AnimationsLocal/*.res` | merged-библиотеки (`locomotion_dual`, `casts_dual`) |
| `Graphics/PlayerModelLocal/` | меши/текстуры 6 скинов пака (untracked, ~8 МБ) |

Сцены меню — только корневой `Control` со скриптом; весь UI собирается
процедурно (правило проекта: `.tscn` руками не правим).

## Раскладка экрана выбора персонажа

Превью — главный элемент экрана, его ничто не перекрывает.

```
┌──────────────────────────────────────────────────────────────┐
│ ВЫБОР ПЕРСОНАЖА                                  [В меню]  │
├───────────────┬────────────────────────────────────────────┤
│ Персонажи     │                                            │
│ ┌───────────┐ │            3D-ПРЕВЬЮ СКИНА                 │
│ │ список    │ │      (SubViewport, авто-вращение)          │
│ └───────────┘ │                                            │
│ [Играть]      │                                            │
│ [Создать]     ├────────────────────────────────────────────┤
│ [Удалить]     │  подпись: имя / скин / описание            │
├───────────────┴────────────────────────────────────────────┤
│ Скин: [Странник][Страж][Рыцарь][Рыцарша]   ← только в      │
│       [Дворянин][Дворянка][Маг][Волшебница]   режиме создания│
├────────────────────────────────────────────────────────────┤
│ статус                                                     │
└────────────────────────────────────────────────────────────┘
```

- Левая карточка (`PanelContainer`, 320 px) держит **два взаимоисключающих**
  блока: `_list_box` (список + кнопки) и `_create_box` (форма создания).
  Переключаются по `visible`, а не модальным окном.
- Галерея скинов — отдельная **полоса снизу** (`SkinGalleryStrip.gd`,
  `GridContainer` 4 колонки × 2 ряда), появляется только в режиме создания.
  Она **занимает своё место в колонке**, а не лежит поверх превью.
- Удаление — единственное модальное окно (`CharacterDeleteDialog.gd`):
  короткий вопрос «удалить?», превью не закрывает надолго.

**История бага (эпоха 4).** Раньше форма создания была модальным оверлеем
(затемнение 0.65 + панель 440 px по центру + 8 кнопок вертикально во весь
экран) — она накрывала 3D-превью, и выбранного скина не было видно.
Владелец: «окно прямо перекрывает сам скин». Теперь галерея — полоса снизу.

Гейт `Generators/verify_select_layout.gd` проверяет это численно:
прямоугольники превью и галереи не пересекаются, ничего не выходит за окно,
а AABB модели целиком проецируется внутрь кадра камеры превью.

## Дедик / CLI-сервер: меню пропускается

`run/main_scene` теперь `MainMenu`, а systemd-юнит и `probe_smoke_join.gd`
запускают сервер **без указания сцены** (`--headless -- --server --port=7777`).
Поэтому `Graphics/MainMenu.gd::_ready` первым делом проверяет
`_is_cli_launch()`:

- `NetRole.is_dedicated_server()` (фича dedicated-сборки), **или**
- в `OS.get_cmdline_user_args()` есть `--server` / `--host` (сервер), **или**
  `--connect=<addr>` (headless-клиент для теста пинга — тот же CLI-режим).

Если да — UI не строится, мышь не трогается, `CharacterStore.begin_menu_flow()`
не вызывается, а `change_scene_to_file("res://Scenes/MainArena.tscn")` уходит
через `call_deferred`. Отложенность важна: `NetworkManager` поднимает host
(или коннект) тоже через `call_deferred` из тех же аргументов, и его вызов уже
стоит в очереди раньше — сеть успевает стартовать до смены сцены.

Без этого перехода сервер грузил Control-меню, `PlayerSpawner` в Control не
спавнит, и мир не создавался вообще (блокер, найден на ревью).

Проверка:

```
"$GODOT" --headless --path "$WT" res://Scenes/MainMenu.tscn --quit-after 180 -- --server --port=17851
# в логе: [MainMenu] CLI launch — сразу в арену, меню пропущено
#         [Net] сервер поднят (enet), порт 17851
#         [Spawner] пир 1 → Player_1 (локальный)
#         [FLOOR-MONOLITH] / [SOFT-GROUND] — маркеры арены
```

## Роли в сессии: кто открывает мир

Listen-сервер живёт **в арене**, поэтому мир открывает тот, кто нажал
«Играть» — то есть **хост**. `CharacterSelect` пишет это в статус-строку:

| Кто | Статус на экране выбора |
|---|---|
| Хост (ENet) | «Хост на порту N. Жду друзей, затем «Играть» — мир откроется в арене.» |
| Хост (Steam) | «Хост. Лобби Steam: <id> — жду друзей, затем «Играть».» |
| Клиент | «Ты клиент: мир открывает хост — жди, пока он нажмёт «Играть».» |
| Хост, клиент вошёл | «Клиент подключился (peer N) — нажми «Играть», чтобы открыть мир.» |
| Обрыв | «Соединение потеряно. Вернись в меню и подключись заново.» |

Если клиент нажмёт «Играть» раньше хоста, он уйдёт в арену без симуляции —
это ограничение listen-архитектуры, а не баг меню. Статусы выше говорят об
этом прямо, а после обрыва кнопка «Играть» блокируется (`CharacterSelectNet.net_lost`),
чтобы не уходить молча в офлайн-арену.

ID Steam-лобби показывается и в статусе `MainMenu` сразу после
`host_game_steam() == OK` (раньше его было видно только в F3), и в статусе
`CharacterSelect` — его диктуют другу.

## Доступные скины (8, все рабочие)

| id | display_name | риг | сцена |
|---|---|---|---|
| `Ch24_nonPBR` | Странник | Mixamo | `res://Scenes/Skins/player_skin_Ch24_nonPBR.tscn` |
| `Ch45_nonPBR` | Страж | Mixamo | `res://Scenes/Skins/player_skin_Ch45_nonPBR.tscn` |
| `knight_male` | Рыцарь | UE (Universal Base) | `res://Scenes/Skins/player_skin_knight_male.tscn` |
| `knight_female` | Рыцарша | UE | `res://Scenes/Skins/player_skin_knight_female.tscn` |
| `noble_male` | Дворянин | UE | `res://Scenes/Skins/player_skin_noble_male.tscn` |
| `noble_female` | Дворянка | UE | `res://Scenes/Skins/player_skin_noble_female.tscn` |
| `wizard_male` | Маг | UE | `res://Scenes/Skins/player_skin_wizard_male.tscn` |
| `wizard_female` | Волшебница | UE | `res://Scenes/Skins/player_skin_wizard_female.tscn` |

Скин применяется существующим механизмом `PlayerBuilder.set_skin(player, skin_id)`
(он же используют `rebuild_player_from_skin.gd` и `probe_skin_rig.gd`), поэтому
сетевая репликация не меняется: скин-сцена инстанцируется в `PlayerModel`.

Применение в `Logic/PlayerController.gd::_ready` — **только** для локального игрока
(`local_control == true`) и **только** если сессия начата из меню
(`CharacterStore.get_active_skin_id() != ""`). Марионетки других пиров пока
получают скин по умолчанию — см. follow-up ниже.

### Два рига — одна библиотека анимаций

Скины пака сидят на риге **Universal Base Character** (65 костей: `pelvis`,
`spine_01`, `thigh_l`, `hand_l`, ...), старые скины — на **Mixamo**
(`mixamorig_Hips`, `mixamorig_LeftUpLeg`, ...). Клипы в проекте — Mixamo.

Решение: `Generators/bake_dual_anim_lib.gd` собирает **merged-библиотеки**
`Graphics/AnimationsLocal/locomotion_dual.res` (18 клипов) и `casts_dual.res`
(66 клипов): в каждом клипе лежат и оригинальные Mixamo-треки, и те же клипы,
ретаргетнутые на UE-кости (`Generators/anim_retarget_lib.gd` + `NAME_MAP` из 22 пар).
Несовпавшие треки Godot молча игнорирует, поэтому один файл обслуживает оба рига.

Подключение: `Graphics/PlayerAnimationComponent.gd` (локомоция) и
`Graphics/CastAnimationLayer.gd` (касты) грузят dual-библиотеку, если она есть,
иначе падают на исходную (`shared_animations.res` / `ual_casts_test.res`).

**Важно:** «клип есть в библиотеке» ≠ «клип играет». Несовпавший трек не даёт
ошибки, поэтому нужен `Generators/probe_skin_anim.gd` — он проигрывает клип и
меряет угол поворота костей (PASS только если кость реально двигается).

## Данные персонажей

`user://characters.json`:

```json
{
  "characters": [
    {"id": "ch_...", "name": "Аэлита", "skin_id": "Ch24_nonPBR", "created_at": "2026-..."}
  ],
  "last_character_id": "ch_..."
}
```

Валидация при создании: имя непустое, ≤ 24 символов, уникальное (без учёта
регистра), `skin_id` есть в реестре. Удаление — с подтверждением; если удалили
выбранного, выбирается первый из оставшихся.

**Битый файл не затирается.** Если `JSON.parse_string` не дал словарь,
`_quarantine_corrupt()` переименовывает файл в
`user://characters.corrupt-<unix>.json` (`DirAccess.rename_absolute` по
`ProjectSettings.globalize_path`) **до** любого `_save()`, пишет `push_error`
с именем бэкапа и начинает с пустого списка. Иначе первое же сохранение
усекло бы файл и персонажи пропали бы без следов. Гейт:
`Generators/verify_character_store.gd` (кладёт битый JSON, проверяет карантин,
создание персонажа и валидность нового файла, возвращает данные пользователя).

**`skin_id` из файла валидируется по реестру** (`_normalize`): если скин убрали
из `Data/skins.json`, персонаж остаётся, но в лог идёт `push_warning`, а
`get_active_skin_id()` возвращает `""` — игрок получит дефолтную модель вместо
молчаливого падения `PlayerBuilder.set_skin`. Миграции нет (по ТЗ).

## Modular Character Outfits — 6 скинов собраны

Пак `Modular Character Outfits - Fantasy[Standard]` (CC0) лежит в
`Graphics/PlayerModel/raw/Modular Character Outfits - Fantasy/` (junction на
основной репо — **только чтение**, ничего туда не пишем).

Из него собраны 6 скин-сцен (`Generators/build_pack_skin.gd`):

```
"$GODOT" --headless --path "$WT" -s res://Generators/build_pack_skin.gd -- all
```

Что делает генератор:
1. Грузит outfit-FBX и base-body-FBX напрямую из пака (`FBXDocument`, без импорта).
2. **Убирает промежуточный `Armature`** (`_flatten_armature`): скелет становится
   прямым ребёнком корня скина, а трансформ Armature (Z-up→Y-up) запекается в
   сам скелет. Без этого иерархия `PlayerModel/Armature/Skeleton3D` не совпадает
   с путями треков `Skeleton3D:<кость>` — ни один клип не играет (проверено:
   `pose_changes=NO`). Это главная грабля пайплайна.
3. Берёт голову/глаза/брови из base-body (в аутфите головы нет), репарент
   мешей на скелет с сохранением `global_transform`.
4. Материалы: `MI_Knight/Noble/Wizard` → `ORMMaterial3D` (R=AO, G=Rough, B=Metal),
   `MI_Regular_*`/`MI_Superhero_*`/`MI_Hair_*`/`MI_Eyes` → `StandardMaterial3D`.
5. Текстуры — без `--import` (он запрещён: junction + риск сканирования 15–30 мин):
   `Image.load_from_file` → resize → `compress(S3TC)` → `ImageTexture` →
   `ResourceSaver.save` в `Graphics/PlayerModelLocal/tex/*.res`.
6. Меши сохраняются с `FLAG_COMPRESS` в `Graphics/PlayerModelLocal/<id>/`.

Анимации для UE-рига — см. раздел «Два рига — одна библиотека анимаций».

### Follow-up по паку

- **Одежда не модульная**: скин = целый outfit-FBX, переодевания частей нет.
  Для модульности нужно собирать меши по именам частей и хранить выбор в
  `characters.json`.
- **Превью — только 3D** (см. ограничения ниже).
- **Скин других пиров не реплицируется** — см. ограничения ниже.

## Известные ограничения / follow-up

- **Скин других пиров не реплицируется**: каждый клиент видит чужих игроков со
  скином по умолчанию. Нужен сетевой обмен `skin_id` (профиль пира в
  `NetworkManager`/`PlayerSpawner`) — отдельная задача.
- **Превью — 3D, без растровых миниатюр**: `preview` в `Data/skins.json` пока
  пустой (headless не рендерит, генерировать PNG нечем). Галерея показывает
  названия, а выбранный скин сразу крутится в центральном `SubViewport`.
- **Модель строится безусловно**: `PlayerBuilder.build(self)` в `PlayerController._ready()`
  вызывается на уровне тела функции, **вне** блока
  `if session and session.has_state and local_control:`. Если его случайно
  загнать внутрь этого блока (лишний отступ), модель перестаёт строиться
  удалённым игрокам (`local_control == false`) и локальному без сохранённого
  стейта — они остаются без `GraphicsWrapper/PlayerModel`. Проверяется
  двухпроцессным join-тестом: на клиенте у удалённого игрока обязан быть
  `GraphicsWrapper/PlayerModel`.
- **Смена сцены при сетевой игре**: `PlayerSpawner` переприменяет roster при
  смене `current_scene` (меню → арена) и не спавнит персонажей в Control-сцены
  меню. Без этого после входа через меню в сети не появлялся локальный игрок.
  Важно: переприменение идёт **только** когда `current_scene is Node3D`. В окне
  смены сцены `current_scene == null` — спавн туда утёк бы в `root`, персонаж
  пережил бы смену сцены и остался висеть вне арены.
- **RPC-шум netfox (ПРЕДСУЩЕСТВУЕТ, не регрессия меню)**: при сетевой игре в
  консоли идут `ERROR: Failed to get path from RPC:
  MainArena/Player_<id>/RollbackSynchronizer/Node` и `Invalid packet received`.
  Проверено двухпроцессным тестом в двух вариантах — и при новом потоке
  (меню → host), и при старом (арена как `main_scene`, потом host): ошибки
  идентичны. Это внутренности `addons/netfox` (RPC на дочерний узел
  `RollbackSynchronizer`), к меню/выбору персонажа отношения не имеют. На
  геймплей не влияет: оба пира видят друг друга, скины применяются.

## Ручная проверка

### Автоматические гейты (headless)

```
GODOT="D:/Programs/Godot/Godot_v4.8-beta3/Godot_v4.8-beta3_win64_console.exe"
WT="D:/Projects/_fleet_worktrees/t_0038"

# 1. Парс/загрузка всего проекта
"$GODOT" --headless --path "$WT" --quit
# 2. Сцены, ресурсы, реестр скинов
"$GODOT" --headless --path "$WT" -s res://Generators/verify_menu_load.gd   # → VERIFY PASS
# 3. Карантин битого characters.json
"$GODOT" --headless --path "$WT" -s res://Generators/verify_character_store.gd  # → VERIFY PASS
# 4. Смоук экранов
"$GODOT" --headless --path "$WT" res://Scenes/MainMenu.tscn --quit-after 120
"$GODOT" --headless --path "$WT" res://Scenes/CharacterSelect.tscn --quit-after 120
# 5. Прямой запуск арены (отладочный путь)
"$GODOT" --headless --path "$WT" res://Scenes/MainArena.tscn --quit-after 180
# 6. Дедик/CLI: меню должно быть пропущено, мир — создан
"$GODOT" --headless --path "$WT" res://Scenes/MainMenu.tscn --quit-after 180 -- --server --port=17851
# 7. Анимации скина: клип реально двигает кости (оба рига)
"$GODOT" --headless --path "$WT" -s res://Generators/probe_skin_anim.gd -- knight_male   # → PROBE PASS
"$GODOT" --headless --path "$WT" -s res://Generators/probe_skin_anim.gd -- Ch24_nonPBR   # → PROBE PASS
# 8. Раскладка выбора персонажа: галерея НЕ перекрывает превью, модель целиком в кадре
"$GODOT" --headless --path "$WT" -s res://Generators/verify_select_layout.gd  # → VERIFY PASS
```

### Живая проверка (с окном)

1. `godot --path <worktree>` → открывается MainMenu (мышь видна, курсор свободен).
2. «Создать игру» → экран выбора персонажа.
3. «Создать персонажа» → слева появляется форма (имя), внизу — полоса галереи
   с 8 скинами, а 3D-превью справа остаётся видимым целиком (галерея его
   НЕ перекрывает). Клик по скину → превью сразу показывает его → «Создать»
   → персонаж в списке, превью крутится.
4. «Играть» → арена, мышь захвачена, персонаж с выбранным скином.
   **Проверить анимацию нового скина** (Рыцарь/Дворянин/Маг): персонаж должен
   дышать в Idle, бежать в Run (не «стеклянная кукла» в T-позе) и махать рукой
   на касте. Если стоит T-поза — сломан ретаргет/иерархия скелета, гейт
   `probe_skin_anim.gd` покажет FAIL.
5. F3 в игре → сетевое меню работает как раньше (Esc только отпускает мышь,
   `leave()` в F3 остаётся в текущей сцене — в MainMenu он НЕ возвращает).
6. **Возврат в меню** — только кнопкой «В меню» на экране выбора персонажа
   (правый верхний угол). Из арены в меню вернуться нельзя: F3 → `leave()`
   оставляет тебя в арене уже офлайн. Чтобы снова пройти вход, перезапусти игру.
7. Прямой запуск `godot res://Scenes/MainArena.tscn` → арена без меню, скин по умолчанию.
8. Сетевой сценарий: два окна — в первом «Создать игру», во втором «Подключиться»
   на `127.0.0.1:<порт>`. Оба оказываются на выборе персонажа; хост видит
   «Клиент подключился — нажми «Играть»», клиент — «мир открывает хост».
   **«Играть» нажимает хост** — только тогда создаётся мир, и клиент попадает
   в арену к нему. Если клиент нажмёт «Играть» первым, он уйдёт в пустую арену.
9. Обрыв: закрой окно хоста → у клиента на экране выбора статус
   «Соединение потеряно…», кнопка «Играть» заблокирована.
10. Мышь на экране выбора всегда видна, даже если до этого F3-меню ставило
    `MOUSE_MODE_CAPTURED` (per-frame гард в `CharacterSelect._process`).
