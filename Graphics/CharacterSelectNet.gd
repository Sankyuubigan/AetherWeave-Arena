extends Node
## Сетевой слой экрана выбора персонажа (MainMenu → CharacterSelect → MainArena).
##
## Отделён от UI, чтобы CharacterSelect.gd не превращался в God Object:
## экран только рисует то, что здесь решено. Экран выбора — единственное место,
## где видно, КТО откроет мир: listen-сервер живёт в арене, поэтому «Играть»
## должен нажать ХОСТ. Клиенту это честно пишем в статус, чтобы он не ждал чуда.
##
## `kind` в status_changed: "ok" | "warn" | "err" | "info" — цвет выбирает UI.

signal status_changed(text: String, kind: String)
## Уходить в арену нельзя (обрыв сессии).
signal play_blocked()

## Сессия была сетевой при входе на экран (host/join из MainMenu).
var was_networked := false
## Соединение потеряно: в офлайн-арену молча не уходим.
var net_lost := false

var _nm: Node = null

## Подписаться на NetworkManager и выдать стартовый статус по роли в сессии.
func watch(nm: Node) -> void:
	_nm = nm
	if nm == null:
		return
	was_networked = nm.is_networked()
	if not was_networked:
		return
	nm.server_disconnected.connect(_on_net_lost)
	nm.connection_failed.connect(_on_net_lost)
	nm.peer_joined.connect(_on_peer_joined)
	nm.peer_left.connect(_on_peer_left)
	if nm.is_hosting():
		var lobby := String(nm.get_lobby_id())
		if lobby != "" and lobby != "0":
			status_changed.emit("Хост. Лобби Steam: %s — жду друзей, затем «Играть»." % lobby, "ok")
		else:
			status_changed.emit(
				"Хост на порту %d. Жду друзей, затем «Играть» — мир откроется в арене."
				% int(nm.get("host_port")), "ok")
	else:
		status_changed.emit("Ты клиент: мир открывает хост — жди, пока он нажмёт «Играть».", "info")

## Можно ли уходить в арену. Если сессия оборвалась — статус уже выставлен.
func can_play(nm: Node) -> bool:
	if net_lost:
		return false
	if was_networked and (nm == null or not nm.is_networked()):
		_on_net_lost()
		return false
	return true

func _on_peer_joined(peer_id: int) -> void:
	if _nm == null or not _nm.is_hosting():
		return
	status_changed.emit(
		"Клиент подключился (peer %d) — нажми «Играть», чтобы открыть мир." % peer_id, "warn")

func _on_peer_left(peer_id: int) -> void:
	status_changed.emit("Клиент отключился (peer %d)." % peer_id, "info")

## Обрыв (хост закрыл сервер / коннект не состоялся): в офлайн-арену молча
## не уходим — иначе клиент «играет» в пустом мире без симуляции.
func _on_net_lost() -> void:
	if net_lost:
		return
	net_lost = true
	status_changed.emit("Соединение потеряно. Вернись в меню и подключись заново.", "err")
	play_blocked.emit()
