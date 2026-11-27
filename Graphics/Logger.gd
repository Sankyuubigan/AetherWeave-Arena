extends Node

## Лог в user://logs/last_logs.txt. Раньше писал в res://test/, но в
## экспортированном билде res:// — read-only PCK: запись молча проваливалась.
var file: FileAccess

func _ready():
    var dir = DirAccess.open("user://")
    if dir:
        dir.make_dir_recursive("logs")
    file = FileAccess.open("user://logs/last_logs.txt", FileAccess.WRITE)
    if file:
        file.store_string("")
        file.close()

func log_message(msg: String):
    file = FileAccess.open("user://logs/last_logs.txt", FileAccess.READ_WRITE)
    if file:
        file.seek_end()
        file.store_line(msg)
        file.close()
