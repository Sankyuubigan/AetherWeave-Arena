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
| `Graphics/CharacterSelect.gd` | список персонажей, создание/удаление, галерея скинов |
| `Graphics/CharacterPreview.gd` | компонент 3D-превью (`SubViewportContainer`): камера, свет, модель, Idle |
| `Graphics/CharacterSelectNet.gd` | компонент: роль в сессии, статусы, реакция на обрыв |
| `Logic/CharacterStore.gd` | автолоад: `user://characters.json` + реестр скинов |
| `Data/skins.json` | реестр скинов (id, display_name, scene, preview) |
| `Generators/verify_menu_load.gd` | гейт загрузки сцен/ресурсов/реестра |
| `Generators/verify_character_store.gd` | гейт карантина битого `characters.json` |

Сцены меню — только корневой `Control` со скриптом; весь UI собирается
процедурно (правило проекта: `.tscn` руками не правим).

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

## Доступные скины (ровно два, оба рабочие)

| id | display_name | сцена |
|---|---|---|
| `Ch24_nonPBR` | Странник | `res://Scenes/Skins/player_skin_Ch24_nonPBR.tscn` |
| `Ch45_nonPBR` | Страж | `res://Scenes/Skins/player_skin_Ch45_nonPBR.tscn` |

Скин применяется существующим механизмом `PlayerBuilder.set_skin(player, skin_id)`
(он же используют `rebuild_player_from_skin.gd` и `probe_skin_rig.gd`), поэтому
сетевая репликация не меняется: скин-сцена инстанцируется в `PlayerModel`.

Применение в `Logic/PlayerController.gd::_ready` — **только** для локального игрока
(`local_control == true`) и **только** если сессия начата из меню
(`CharacterStore.get_active_skin_id() != ""`). Марионетки других пиров пока
получают скин по умолчанию — см. follow-up ниже.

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

## Modular Character Outfits — ЗАБЛОКИРОВАНО (follow-up)

Пак `Modular Character Outfits - Fantasy[Standard]` **утрачен безвозвратно**:
raw-исходники не пережили инцидент с worktree. Восстанавливать нечем, поэтому
галерея скинов — только два скина выше.

Чтобы вернуть модульные аутфиты, нужен отдельный follow-up:
1. Достать пак заново (магазин/бэкап) и положить FBX в `Graphics/PlayerModel/raw/`.
2. Риг пака — **Universal Base Character**, анимации в проекте — Mixamo
   (`shared_animations.res`). Нужен ретаргет Universal Base → Mixamo
   (по аналогии с `retarget_soma_anims.gd`), иначе скелет не совпадёт с
   `Skeleton3D` скин-сцен и анимации не заиграют.
3. Собрать скин-сцены через `rebuild_player_from_skin.gd` и добавить записи в
   `Data/skins.json` — UI подхватит их автоматически (галерея строится из реестра).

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
```

### Живая проверка (с окном)

1. `godot --path <worktree>` → открывается MainMenu (мышь видна, курсор свободен).
2. «Создать игру» → экран выбора персонажа.
3. «Создать персонажа» → имя + скин → «Создать» → персонаж в списке, превью крутится.
4. «Играть» → арена, мышь захвачена, персонаж с выбранным скином.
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
