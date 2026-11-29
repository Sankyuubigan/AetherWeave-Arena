class_name NetRole
extends Node
## SSOT сетевых ролей (SPEC_NETWORK_ARCH §2.3). Автолоад + статические вызовы:
##   NetRole.is_server() / is_headless() / is_local_player(peer_id) / is_offline()
## Запрещено считать is_server() == is_local_player(): в listen-режиме это
## совпадёт случайно, в dedicated — нет. Роли вычисляются независимо.
##
## ВАЖНО: `multiplayer` — НЕ статический член Node, поэтому в static-функциях
## его нельзя. Достаём MultiplayerAPI через SceneTree.root (он есть и в -s-скриптах).

## Авторитетная симуляция (движение/урон/ИИ/спавн). В оффлайне Godot
## отдаёт OfflineMultiplayerPeer, который считается сервером — сингл живёт
## по серверной ветке без спец-кода.
static func is_server() -> bool:
	var api := _mp()
	# peer == null (меню/ретраи до коннекта): SceneMultiplayer.is_server()
	# внутри зовёт get_unique_id и сыплет ERROR «No multiplayer peer» —
	# честный ответ «не сервер» без спама в лог.
	if api == null or api.multiplayer_peer == null:
		return false
	return api.is_server()

## Выделенный сервер без рендера/UI/аудио. В -s-скриптах автолоадов нет —
## функции статические, поэтому вызовы из генераторов тоже работают.
static func is_headless() -> bool:
	return DisplayServer.get_name() == "headless" or is_dedicated_server()

## Серверная СБОРКА (экспорт «Export as dedicated server»): там не нужно
## грузить тяжёлые клиентские ассеты — музыку, декор, UI. Это НЕ то же, что
## headless-дисплей: гейты запускаются через --headless и должны видеть
## клиентские системы рабочими. Путать эти два критерия = терять музыку/шины
## в тестах (поймано на probe_bard_flow и test_music).
static func is_dedicated_server() -> bool:
	return OS.has_feature("dedicated_server")

## Клиент, владеющий конкретным персонажем: ввод, камера, HUD — только у него.
## На headless-ПРОГОНЕ локальный игрок есть (иначе тесты не смогут проверить
## клиентские системы); «никого» возвращает только dedicated-СБОРКА.
static func is_local_player(peer_id: int) -> bool:
	if is_dedicated_server():
		return false
	var api := _mp()
	if api == null or api.multiplayer_peer == null:
		return false
	return peer_id == api.get_unique_id()

## Одиночная игра (нет сетевого пира). Персист и таргетинг в оффлайне идут
## по серверной ветке; этот флаг нужен только там, где поведение различается
## (например, выбор ProfileStore).
static func is_offline() -> bool:
	var api := _mp()
	if api == null:
		return true
	var peer := api.multiplayer_peer
	return peer == null or peer is OfflineMultiplayerPeer

static func _mp() -> MultiplayerAPI:
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return null
	return tree.get_multiplayer()
