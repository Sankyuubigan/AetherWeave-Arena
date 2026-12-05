extends SceneTree
## Гейт загрузки меню/персонажей: все сцены и ресурсы грузятся, реестр скинов
## валиден, обе обязательные скин-сцены на месте.
## Запуск:
##   godot --headless --path <worktree> -s res://Generators/verify_menu_load.gd
## Код выхода 0 = PASS, 1 = FAIL.

const PATHS := [
	"res://Scenes/MainMenu.tscn",
	"res://Scenes/CharacterSelect.tscn",
	"res://Scenes/MainArena.tscn",
	"res://Scenes/player.tscn",
	"res://Scenes/Skins/player_skin_Ch24_nonPBR.tscn",
	"res://Scenes/Skins/player_skin_Ch45_nonPBR.tscn",
	"res://Graphics/Animations/shared_animations.res",
	"res://Graphics/Animations/ual_casts_test.res",
	"res://Logic/CharacterStore.gd",
	"res://Graphics/MainMenu.gd",
	"res://Graphics/CharacterSelect.gd",
	"res://Graphics/CharacterCreateForm.gd",
	"res://Graphics/SkinGalleryStrip.gd",
	"res://Graphics/CharacterDeleteDialog.gd",
]

const REQUIRED_SKINS := ["Ch24_nonPBR", "Ch45_nonPBR"]

func _init() -> void:
	var fails: Array[String] = []
	for p in PATHS:
		if not ResourceLoader.exists(p):
			fails.append("НЕТ ФАЙЛА: %s" % p)
			continue
		var res = load(p)
		if res == null:
			fails.append("НЕ ЗАГРУЗИЛОСЬ: %s" % p)
		else:
			print("OK   %s  (%s)" % [p, res.get_class()])

	var skins := _read_skins(fails)
	var ids: Array[String] = []
	for s in skins:
		var sid := String(s.get("id", ""))
		ids.append(sid)
		var scene := String(s.get("scene", ""))
		if scene == "" or not ResourceLoader.exists(scene):
			fails.append("скин %s: нет сцены %s" % [sid, scene])
		else:
			print("OK   скин %s → %s" % [sid, scene])
	for req in REQUIRED_SKINS:
		if not ids.has(req):
			fails.append("в реестре нет обязательного скина %s" % req)

	for p in ["res://Scenes/MainMenu.tscn", "res://Scenes/CharacterSelect.tscn"]:
		if not ResourceLoader.exists(p):
			continue
		var packed := load(p) as PackedScene
		if packed == null:
			fails.append("не PackedScene: %s" % p)
			continue
		var inst := packed.instantiate()
		if inst == null:
			fails.append("НЕ ИНСТАНЦИРУЕТСЯ: %s" % p)
		else:
			print("INST %s  (%s)" % [p, inst.get_class()])
			inst.free()

	if fails.is_empty():
		print("VERIFY PASS: меню/персонажи грузятся, скинов %d" % skins.size())
		quit(0)
	else:
		for f in fails:
			printerr("FAIL: %s" % f)
		print("VERIFY FAIL: %d проблем" % fails.size())
		quit(1)

func _read_skins(fails: Array[String]) -> Array:
	var f := FileAccess.open("res://Data/skins.json", FileAccess.READ)
	if f == null:
		fails.append("нет res://Data/skins.json")
		return []
	var text := f.get_as_text()
	f.close()
	var data = JSON.parse_string(text)
	if not (data is Dictionary):
		fails.append("битый JSON в Data/skins.json")
		return []
	var arr = data.get("skins", [])
	if not (arr is Array) or (arr as Array).is_empty():
		fails.append("Data/skins.json: пустой список skins")
		return []
	return arr
