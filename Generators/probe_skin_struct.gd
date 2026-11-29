extends SceneTree
## Диагностика структуры скин-сцены: сколько Skeleton3D даёт instantiate(),
## имя корня (подозрение: пустое имя в сохранённой сцене).

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	print("=== СТРУКТУРА PLAYER.TSCN ===")
	var skin: PackedScene = load("res://Scenes/player.tscn")
	if skin == null:
		print("FAIL: скин не загрузился")
		quit(1)
		return
	var inst: Node = skin.instantiate()
	print("root: class=", inst.get_class(), " name='", inst.name, "'")
	for k in inst.get_children():
		print("  kid: ", k.get_class(), " '", k.name, "'")
	var found := _find_skels(inst)
	print("Skeleton3D в инстансе: ", found.size())
	for s in found:
		print("  skel id=", s.get_instance_id(), " parent=", s.get_parent().get_class(),
				":'", s.get_parent().name, "'")
	quit(0)

func _find_skels(node: Node) -> Array:
	var out: Array = []
	if node is Skeleton3D:
		out.append(node)
	for c in node.get_children():
		out.append_array(_find_skels(c))
	return out
