extends SceneTree
func _init() -> void:
	for m in ClassDB.class_get_method_list("DisplayServer"):
		if m["name"] == "window_set_vsync_mode":
			print("SIG: ", m["args"])
	for m in ClassDB.class_get_method_list("DisplayServer"):
		if m["name"] == "screen_get_refresh_rate":
			print("REFRESH_SIG: ", m["args"])
	quit(0)
