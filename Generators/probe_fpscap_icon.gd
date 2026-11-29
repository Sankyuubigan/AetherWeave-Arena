extends SceneTree
## Гейт 29.11.26: лимит ФПС 200 + иконка в PE-ресурсе exe.
##   godot --headless -s res://Generators/probe_fpscap_icon.gd
## Важно (урок 29.11.26): PE-дерево ресурсов хранит типы ЧИСЛОВЫМИ ID,
## а не ASCII-строками "RT_ICON" — поиск строки давал ложный FAIL.
## RT_GROUP_ICON=14 (0x0E), RT_ICON=16 (0x10). Иконка конвертируется Godot
## в Win32-ресурсы при application/icon в export preset.

const ICO := "res://Graphics/icon_arena.ico"
const EXE := "res://build/windows/ArenaGame.exe"

func _u16(a: PackedByteArray, o: int) -> int:
	return a[o] | (a[o + 1] << 8)

func _u32(a: PackedByteArray, o: int) -> int:
	return a[o] | (a[o + 1] << 8) | (a[o + 2] << 16) | (a[o + 3] << 24)

## PE-дерево: у entry ПЕРВОЕ поле = ID типа (0x0E/0x10), второе —
## указатель на поддерево (high bit set, не тип!). Урок 29.11.26.
func _pe_icon_types(d: PackedByteArray) -> Array:
	var pe := _u32(d, 0x3c)
	var coff := pe + 4
	var nsect := _u16(d, coff + 2)
	var optsz := _u16(d, coff + 16)
	var opt := coff + 20
	if _u16(d, opt) != 0x20b:
		return []  # только PE32+
	var rsrc_rva := _u32(d, opt + 112 + 16)
	var so := opt + optsz
	var base := -1
	for i in nsect:
		var b := so + i * 40
		var vs := _u32(d, b + 8)
		var va := _u32(d, b + 12)
		var ra := _u32(d, b + 20)
		if va <= rsrc_rva and rsrc_rva < va + vs:
			base = ra + (rsrc_rva - va)
			break
	if base < 0:
		return []
	var n := _u16(d, base + 12) + _u16(d, base + 14)
	var out := []
	for j in n:
		var e := base + 16 + j * 8
		if (_u32(d, e) & 0x80000000) == 0:
			out.append(_u32(d, e))  # ID типа: 3=manifest, 14=group icon, 16=icon
	return out

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	var fails := 0
	var cap := int(ProjectSettings.get_setting("display/window/max_fps", 0))
	print("  DIAG  project window/max_fps=%d" % cap)
	if cap != 200:
		fails += 1
		print("  FAIL  лимит ФПС в проекте != 200")
	else:
		print("  PASS  лимит ФПС = 200 (панель 199 Гц)")

	var f := FileAccess.open(ICO, FileAccess.READ)
	var ok := f != null and f.get_length() > 1000
	if f:
		f.close()
	print("  DIAG  иконка %s" % ICO)
	if not ok:
		fails += 1
		print("  FAIL  .ico отсутствует или пустой")
	else:
		print("  PASS  .ico на месте")

	var fe := FileAccess.open(EXE, FileAccess.READ)
	if fe == null:
		fails += 1
		print("  FAIL  exe не найден")
	else:
		var d := fe.get_buffer(int(fe.get_length()))
		fe.close()
		var types := _pe_icon_types(d)
		print("  DIAG  exe размер=%d | PE-типы ресурсов=%s" % [d.size(), str(types)])
		var has_group := types.has(14)  # RT_GROUP_ICON
		var has_icon := types.has(16)   # RT_ICON
		if not (has_group and has_icon):
			fails += 1
			print("  FAIL  в exe нет RT_GROUP_ICON/RT_ICON")
		else:
			print("  PASS  иконка встроена в exe (PE-ресурс 14+16)")
	print("FPSCAP+ICON GATE: " + ("ALL PASS" if fails == 0 else "FAIL %d" % fails))
	quit(0 if fails == 0 else 1)
