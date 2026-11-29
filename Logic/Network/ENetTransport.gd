extends NetworkTransport
class_name ENetTransport
## ENet-реализация транспорта (PRP Фаза 6, Шаг 6.1): код переехал из
## NetworkManager 1:1 — create_server/create_client + сжатие RANGE_CODER.
## Поведение сети не изменилось (гейт probe_net_smoke).

const MAX_CLIENTS := 8

var _peer: ENetMultiplayerPeer = null


func host(port: int) -> Error:
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_server(port, MAX_CLIENTS)
	if err != OK:
		push_error("[Transport] create_server(%d) → %s" % [port, error_string(err)])
		return err
	# Сжатие диапазонным кодером — обязательно (SPEC §2.5): без него
	# ENet шлёт float'ы как есть, трафик в 2–3 раза выше.
	peer.host.compress(ENetConnection.COMPRESS_RANGE_CODER)
	_peer = peer
	return OK


func join(address: String, port: int) -> Error:
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_client(address, port)
	if err != OK:
		push_error("[Transport] create_client(%s:%d) → %s" % [address, port, error_string(err)])
		return err
	peer.host.compress(ENetConnection.COMPRESS_RANGE_CODER)
	_peer = peer
	return OK


func close() -> void:
	if _peer != null:
		_peer.close()
	_peer = null


func is_active() -> bool:
	return _peer != null \
			and _peer.get_connection_status() != MultiplayerPeer.CONNECTION_DISCONNECTED


func get_peer() -> MultiplayerPeer:
	return _peer


func transport_id() -> String:
	return "enet"
