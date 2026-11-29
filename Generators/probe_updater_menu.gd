extends SceneTree
## Гейт PRP Фаза 7 (7.2/7.3) на уровне ИГРЫ: UpdaterMenu + реальный updater.exe
## против локального HTTP-сервера (поднимается TCP-сервером внутри пробы).
##
## Проверяет то, чего не видит CLI-гейт: меню не падает, статус человеческий,
## кнопка «Установить» появляется ТОЛЬКО при реальном обновлении.
## Запуск: --headless -s res://Generators/probe_updater_menu.gd

const PORT := 18998
const UPDATER_REL := "build/windows/updater.exe"
## Фикстуры пишутся пробой в user:// — гейт самодостаточен, без temp-папок.
const SRV_DIR := "user://upd_gate"

var _fails := 0
var _srv: TCPServer = null
var _variant := "latest_high.json"
var _menu: Node = null
var _pk: PackedByteArray = PackedByteArray()

func _init() -> void:
	call_deferred("_run")

func _ck(cond: bool, label: String, extra := "") -> void:
	if cond:
		print("  PASS  ", label)
	else:
		_fails += 1
		print("  FAIL  ", label, "  ", extra)

func _run() -> void:
	await process_frame
	var upd := ProjectSettings.globalize_path("res://" + UPDATER_REL)
	print("=== UPDATER MENU GATE (локальный сервер :", PORT, ") ===")
	_ck(FileAccess.file_exists(upd), "updater.exe существует рядом с билдом", upd)
	if not FileAccess.file_exists(upd):
		quit(1)
		return
	_make_fixtures()
	_start_server()
	# Настройки: меню читает update/latest_url в момент проверки.
	ProjectSettings.set_setting("update/latest_url", "http://127.0.0.1:%d/latest.json" % PORT)
	ProjectSettings.set_setting("update/repo", "")
	ProjectSettings.set_setting("update/pubkey", "")

	_menu = load("res://Graphics/UpdaterMenu.gd").new()
	root.add_child(_menu)
	await process_frame
	# В headless OS.get_executable_path() — движок Godot, а не билд игры:
	# подставляем настоящий сайдкар из build/windows (в установке он рядом с exe).
	_menu._updater_path = upd
	_menu._exe_dir = upd.get_base_dir()
	_ck(_menu.current_version() == "0.1.0", "версия из project.godot = 0.1.0", _menu.current_version())

	# 1. Версия выше → «доступно обновление», кнопка установки видна.
	_variant = "latest_high.json"
	await _check_via_menu()
	_ck("0.2.0" in _menu._status.text, "выше: статус содержит 0.2.0", _menu._status.text)
	_ck(_menu._install_btn.visible, "выше: кнопка «Установить» показана")
	_ck(_menu._info.text != "", "выше: заметки релиза показаны", _menu._info.text)

	# 2. Версия ниже → «обновлений нет», кнопка скрыта.
	_variant = "latest_low.json"
	await _check_via_menu()
	_ck("Обновлений нет" in _menu._status.text, "ниже: «Обновлений нет»", _menu._status.text)
	_ck(not _menu._install_btn.visible, "ниже: кнопка «Установить» скрыта")

	# 3. Битый JSON → ошибка, игра жива, кнопка скрыта.
	_variant = "latest_bad.json"
	await _check_via_menu()
	_ck("не удалась" in _menu._status.text, "битый JSON: ошибка в статусе (не «нет обновлений»)", _menu._status.text)
	_ck(not _menu._install_btn.visible, "битый JSON: кнопка скрыта")
	_ck(is_instance_valid(_menu), "битый JSON: меню живо (игра не упала)")

	# 4. 404 → ошибка, игра жива.
	_variant = "does_not_exist.json"
	await _check_via_menu()
	_ck("не удалась" in _menu._status.text, "404: ошибка в статусе", _menu._status.text)
	_ck(is_instance_valid(_menu), "404: меню живо (игра не упала)")

	_stop_server()
	print("UPDATER MENU GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)

## Прогон настоящего _on_check_pressed + ожидание потока/деферреда.
func _check_via_menu() -> void:
	_menu._on_check_pressed()
	var deadline := Time.get_ticks_msec() + 30000
	while _menu._check_thr != null and Time.get_ticks_msec() < deadline:
		await process_frame
	# Дать деферреду _finish_check доехать.
	for i in 3:
		await process_frame

## ── Фикстуры latest.json ───────────────────────────────────────────────────
## Та же форма, что у build\latest.json (Tauri v2, поле url).
func _make_fixtures() -> void:
	DirAccess.make_dir_recursive_absolute(SRV_DIR)
	_write_json("latest_high.json", {
		"version": "0.2.0",
		"notes": "Тестовое обновление",
		"pub_date": "2026-11-28T00:00:00Z",
		"platforms": {"windows-x86_64": {
			"signature": "", "url": "http://127.0.0.1:%d/fake_setup.exe" % PORT}},
	})
	_write_json("latest_low.json", {
		"version": "0.0.9",
		"notes": "Старая версия",
		"pub_date": "2026-11-01T00:00:00Z",
		"platforms": {"windows-x86_64": {
			"signature": "", "url": "http://127.0.0.1:%d/fake_setup.exe" % PORT}},
	})
	var bad := FileAccess.open(SRV_DIR.path_join("latest_bad.json"), FileAccess.WRITE)
	bad.store_string("not json at all <<<")
	bad.close()
	var exe := FileAccess.open(SRV_DIR.path_join("fake_setup.exe"), FileAccess.WRITE)
	exe.store_string("test")
	exe.close()

func _write_json(name: String, doc: Dictionary) -> void:
	var f := FileAccess.open(SRV_DIR.path_join(name), FileAccess.WRITE)
	f.store_string(JSON.stringify(doc))
	f.close()

## ── Мини HTTP-сервер ───────────────────────────────────────────────────────
## TCPServer + ручной разбор GET: файл отдаётся из _tmp_probe/upd_srv,
## /latest.json → текущий _variant (переключение сценариев без рестарта).
func _start_server() -> void:
	_srv = TCPServer.new()
	var err := _srv.listen(PORT, "127.0.0.1")
	_ck(err == OK, "локальный HTTP-сервер поднят на :%d" % PORT, error_string(err))
	_serve_loop()

func _stop_server() -> void:
	if _srv != null:
		_srv.stop()
		_srv = null

func _serve_loop() -> void:
	while _srv != null:
		await process_frame
		if not _srv.is_connection_available():
			continue
		var conn := _srv.take_connection()
		if conn == null:
			continue
		var req := ""
		var deadline := Time.get_ticks_msec() + 3000
		while Time.get_ticks_msec() < deadline:
			await process_frame
			if conn.get_available_bytes() <= 0:
				continue
			req += conn.get_utf8_string(conn.get_available_bytes())
			if req.find("\r\n\r\n") != -1:
				break
		var path := "/"
		var first := req.split("\r\n")[0]
		var parts := first.split(" ")
		if parts.size() >= 2:
			path = parts[1]
		var body := PackedByteArray()
		var code := "200 OK"
		var ctype := "application/json"
		if path == "/latest.json":
			path = "/" + _variant
		var fs_path := ProjectSettings.globalize_path(SRV_DIR.path_join(path.trim_prefix("/")))
		if not FileAccess.file_exists(fs_path):
			code = "404 Not Found"
			body = "not found".to_utf8_buffer()
			ctype = "text/plain"
		else:
			body = FileAccess.get_file_as_bytes(fs_path)
			if not path.ends_with(".json"):
				ctype = "application/octet-stream"
		var head := "HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % [code, ctype, body.size()]
		conn.put_data(head.to_utf8_buffer())
		conn.put_data(body)
		conn.disconnect_from_host()
