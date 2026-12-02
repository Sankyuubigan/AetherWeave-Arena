extends SceneTree
## Генератор `Scenes/CharacterSelect.tscn` (выбор/создание персонажа).
## .tscn руками не правим — только скриптом (правило проекта).
## Запуск:
##   godot --headless --path <worktree> -s res://Generators/build_character_select.gd
## UI и 3D-превью собираются процедурно в Graphics/CharacterSelect.gd.

const OUT := "res://Scenes/CharacterSelect.tscn"
const SCRIPT_PATH := "res://Graphics/CharacterSelect.gd"

func _init() -> void:
	var script := load(SCRIPT_PATH) as Script
	if script == null:
		push_error("[build_character_select] не загрузился скрипт %s" % SCRIPT_PATH)
		quit(1)
		return

	var root := Control.new()
	root.name = "CharacterSelect"
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.anchor_right = 1.0
	root.anchor_bottom = 1.0
	root.offset_left = 0.0
	root.offset_top = 0.0
	root.offset_right = 0.0
	root.offset_bottom = 0.0
	root.set_script(script)

	var packed := PackedScene.new()
	var err := packed.pack(root)
	if err != OK:
		push_error("[build_character_select] pack failed: %s" % error_string(err))
		quit(1)
		return
	err = ResourceSaver.save(packed, OUT)
	if err != OK:
		push_error("[build_character_select] save failed: %s" % error_string(err))
		quit(1)
		return
	print("[build_character_select] OK → %s" % OUT)
	quit(0)
