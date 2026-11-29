extends SceneTree
## Гейт PRP Фаза 6, Шаг 6.3 (UI выбора транспорта):
##   1) меню создаёт переключатель «IP / Steam» и поле lobby_id;
##   2) IP-режим по умолчанию: поле IP видно, lobby скрыт, «Подключиться» активна;
##   3) Steam-режим: поле lobby_id видно, IP/порт скрыты;
##   4) Steam-режим без lobby_id: кнопка «Подключиться» НЕ активна;
##      с lobby_id — активна;
##   5) обратно в IP: поля вернулись.
## Автолоады в -s-контексте не глобальны — NetMenu деградирует без
## NetworkManager штатно (_net() → null), кнопки считаются оффлайн.
## EXIT 0 = ALL PASS.

var _fails := 0

func _ck(cond: bool, label: String) -> void:
	if cond:
		print("  PASS  %s" % label)
	else:
		_fails += 1
		print("  FAIL  %s" % label)

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	Engine.max_fps = 60
	print("=== PROBE: NetMenu транспорт (PRP Шаг 6.3) ===")
	await process_frame

	var menu: CanvasLayer = load("res://Graphics/NetMenu.gd").new()
	root.add_child(menu)
	await process_frame
	menu.open()
	await process_frame

	var opt: OptionButton = menu.get("_transport_option")
	var ip: LineEdit = menu.get("_ip_edit")
	var lobby: LineEdit = menu.get("_lobby_edit")
	var port: LineEdit = menu.get("_port_edit")
	var join: Button = menu.get("_join_btn")
	var host_btn: Button = menu.get("_host_btn")
	_ck(opt != null and opt.item_count == 2, "переключатель транспорта: два режима")
	_ck(lobby != null, "поле lobby_id создано")

	# IP-режим по умолчанию.
	_ck(opt.get_selected_id() == 0, "по умолчанию IP-режим")
	_ck(ip.visible and not lobby.visible, "IP-режим: поле IP видно, lobby скрыт")
	_ck(port.visible, "IP-режим: порт виден")
	_ck(not join.disabled, "IP-режим: «Подключиться» активна (IP заполнен)")
	_ck(not host_btn.disabled, "кнопка хоста активна в оффлайне")

	# Переключение в Steam.
	menu._on_transport_selected(1)
	await process_frame
	_ck(not ip.visible and lobby.visible, "Steam-режим: поле lobby_id видно, IP скрыт")
	_ck(not port.visible, "Steam-режим: порт скрыт")
	_ck(join.disabled, "Steam-режим без lobby_id: «Подключиться» не активна")

	# С lobby_id кнопка активна.
	lobby.text = "10977524123456789"
	menu._refresh()
	await process_frame
	_ck(not join.disabled, "Steam-режим с lobby_id: «Подключиться» активна")

	# Обратно в IP.
	menu._on_transport_selected(0)
	await process_frame
	_ck(ip.visible and not lobby.visible, "обратно в IP: поля вернулись")
	_ck(not join.disabled, "обратно в IP: «Подключиться» активна")

	# close() возвращает захват мыши (правило §1 ui_input_rules) и закрывает окно.
	menu.close()
	_ck(menu.is_open == false, "close закрывает меню")

	print("NET MENU TRANSPORT GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)
