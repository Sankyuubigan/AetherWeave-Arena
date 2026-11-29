extends SceneTree
func _u16(a: PackedByteArray, o: int) -> int:
	return a[o] | (a[o + 1] << 8)
func _u32(a: PackedByteArray, o: int) -> int:
	var v := int(a[o]) | (int(a[o + 1]) << 8) | (int(a[o + 2]) << 16) | (int(a[o + 3]) << 24)
	return v
func _init() -> void:
	var f := FileAccess.open("res://build/windows/ArenaGame.exe", FileAccess.READ)
	var d := f.get_buffer(int(f.get_length()))
	f.close()
	var pe := _u32(d, 0x3c)
	var coff := pe + 4
	var nsect := _u16(d, coff + 2)
	var optsz := _u16(d, coff + 16)
	var opt := coff + 20
	print("DBG pe=%d coff=%d nsect=%d optsz=%d opt=%d magic=%d" % [pe, coff, nsect, optsz, opt, _u16(d, opt)])
	var rsrc_rva := _u32(d, opt + 112 + 16)
	print("DBG rsrc_rva=%d" % rsrc_rva)
	var so := opt + optsz
	var base := -1
	for i in nsect:
		var b := so + i * 40
		var vs := _u32(d, b + 8)
		var va := _u32(d, b + 12)
		var ra := _u32(d, b + 20)
		if va <= rsrc_rva and rsrc_rva < va + vs:
			base = ra + (rsrc_rva - va)
			print("DBG found base=%d at i=%d" % [base, i])
			break
	if base < 0:
		print("DBG NO SECTION")
		quit(0); return
	var n := _u16(d, base + 12) + _u16(d, base + 14)
	print("DBG n=%d base=%d" % [n, base])
	for j in n:
		var e := base + 16 + j * 8
		print("DBG entry id=%d" % _u32(d, e + 4))
	quit(0)
