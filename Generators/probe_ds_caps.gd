extends SceneTree
func _init() -> void:
	var hits := []
	for m in DisplayServer.get_method_list():
		var n: String = m["name"]
		if n.find("refresh") != -1 or n.find("vsync") != -1:
			hits.append(n)
	print("DS_METHODS: ", hits)
	print("cur_refresh: ", DisplayServer.screen_get_refresh_rate(0))
	quit(0)
