extends SceneTree
func _init() -> void:
	var f := FileAccess.open("res://Graphics/icon_arena.ico", FileAccess.READ)
	if f != null:
		print("LENGTH_TEST: ", f.get_length())
		f.close()
	var b := PackedByteArray([1,2,3,4,5])
	print("FIND_TEST: ", b.find(3))
	quit(0)
