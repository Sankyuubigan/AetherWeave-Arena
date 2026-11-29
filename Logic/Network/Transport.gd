extends RefCounted
class_name NetworkTransport
## Абстрактный транспорт (PRP Фаза 6, Шаг 6.1): NetworkManager работает
## ТОЛЬКО через этот интерфейс — ENet и Steam взаимозаменяемы, спавнер
## и боёвка о конкретном транспорте не знают.
##
## Контракт (PRP): host(port), join(address, port), close(), is_active().
## Дополнения, нужные NetworkManager/меню:
##   get_peer()     — MultiplayerPeer для multiplayer.multiplayer_peer;
##   transport_id() — "enet" / "steam" (статистика, UI);
##   get_lobby_id() — id лобби строкой (Steam), у ENet — "".
##
## host/join возвращают Error. ERR_UNAVAILABLE = транспорт недоступен
## (например, клиент Steam не запущен). Ошибки создания пира — как у
## ENetMultiplayerPeer/SteamMultiplayerPeer.
##
## Асинхронность: ENet-пути синхронны (peer готов сразу). У Steam лобби
## создаётся АСИНХРОННО (сигнал lobby_created) — SteamTransport.host()
## возвращает OK после createLobby, готовность ждёт NetworkManager через
## его wait_lobby().

func host(_port: int) -> Error:
	push_error("[Transport] host: абстрактный метод — используй ENetTransport/SteamTransport")
	return ERR_UNAVAILABLE


func join(_address: String, _port: int) -> Error:
	push_error("[Transport] join: абстрактный метод — используй ENetTransport/SteamTransport")
	return ERR_UNAVAILABLE


func close() -> void:
	push_error("[Transport] close: абстрактный метод")


func is_active() -> bool:
	return false


func get_peer() -> MultiplayerPeer:
	push_error("[Transport] get_peer: абстрактный метод")
	return null


func transport_id() -> String:
	return "abstract"


func get_lobby_id() -> String:
	return ""
