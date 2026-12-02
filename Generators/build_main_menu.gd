extends SceneTree
## Генератор `Scenes/MainMenu.tscn` (стартовый экран).
## .tscn руками не правим — только скриптом (правило проекта).
## Запуск:
##   godot --headless --path <worktree> -s res://Generators/build_main_menu.gd
## UI собирается процедурно в Graphics/MainMenu.gd, в сцене только корень.

const OUT := "res://Scenes/MainMenu.tscn"
const SCRIPT_PATH := "res://Graphics/MainMenu.gd"

func _init() -> void:
	var script := load(SCRIPT_PATH) as Script
	if script == null:
		push_error("[build_main_menu] не загрузился скрипт %s" % SCRIPT_PATH)
		quit(1)
		return

	var root := Control.new()
	root.name = "MainMenu"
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
		push_error("[build_main_menu] pack failed: %s" % error_string(err))
		quit(1)
		return
	err = ResourceSaver.save(packed, OUT)
	if err != OK:
		push_error("[build_main_menu] save failed: %s" % error_string(err))
		quit(1)
		return
	print("[build_main_menu] OK → %s" % OUT)
	quit(0)
