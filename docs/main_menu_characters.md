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
| `Logic/CharacterStore.gd` | автолоад: `user://characters.json` + реестр скинов |
| `Data/skins.json` | реестр скинов (id, display_name, scene, preview) |
| `Generators/verify_menu_load.gd` | гейт загрузки сцен/ресурсов/реестра |

Сцены меню — только корневой `Control` со скриптом; весь UI собирается
процедурно (правило проекта: `.tscn` руками не правим).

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
# 3. Смоук экранов
"$GODOT" --headless --path "$WT" res://Scenes/MainMenu.tscn --quit-after 120
"$GODOT" --headless --path "$WT" res://Scenes/CharacterSelect.tscn --quit-after 120
# 4. Прямой запуск арены (отладочный путь)
"$GODOT" --headless --path "$WT" res://Scenes/MainArena.tscn --quit-after 180
```

### Живая проверка (с окном)

1. `godot --path <worktree>` → открывается MainMenu (мышь видна, курсор свободен).
2. «Создать игру» → экран выбора персонажа.
3. «Создать персонажа» → имя + скин → «Создать» → персонаж в списке, превью крутится.
4. «Играть» → арена, мышь захвачена, персонаж с выбранным скином.
5. F3 в игре → сетевое меню работает как раньше.
6. Выход в меню (Esc/F3 → leave) → MainMenu → «Подключиться» → IP:порт → выбор персонажа.
7. Прямой запуск `godot res://Scenes/MainArena.tscn` → арена без меню, скин по умолчанию.
8. Сетевой сценарий: два окна — в первом «Создать игру», во втором «Подключиться»
   на `127.0.0.1:<порт>`; оба должны оказаться на выборе персонажа, затем в арене
   и видеть друг друга.
