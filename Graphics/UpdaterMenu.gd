extends CanvasLayer
## Меню обновлений (F9) — фронт к Rust-сайдкару updater.exe (ССОТ about-updates-core).
##
## КОНТРАКТ (спец 05-ответ): Godot НЕ качает ничего сам (GDScript-updater =
## нарушение SSOT). Здесь только:
##   --check  → OS.execute(updater.exe, ["--check", "--current-version", ver,
##              "--json", ...]) → stdout JSON {update_available, version,
##              notes, size_bytes};
##   --apply  → OS.create_process(updater.exe, ["--apply", "--current-version",
##              ver, "--wait-pid", мой PID, "--install-dir", папка exe,
##              "--relaunch", exe]) → quit(0): сайдкар ждёт наш выход, качает
##              NSIS-установщик, ставит /P /UPDATE /R — перезапуск делает NSIS.
##
## Steam-билд: OS.has_feature("steam_build") → окно вообще не создаётся.
## Настройки: update/repo, update/latest_url, update/pubkey в project.godot
## (пусто = флаг не передаётся). Версия: application/config/version.
##
## UI-правила (docs/ui_input_rules.md): F9 toggle, при открытии мышь VISIBLE,
## при закрытии CAPTURED. Флаг в PlayerInput._gui_blocks_capture().
## Процедурная сборка: .tscn руками не правим (правило проекта).

const VERSION_KEY := "application/config/version"
const SETTING_REPO := "update/repo"
const SETTING_LATEST_URL := "update/latest_url"
const SETTING_PUBKEY := "update/pubkey"
const DEFAULT_VERSION := "0.1.0"

var is_open := false
var _panel: PanelContainer
var _status: Label
var _info: RichTextLabel
var _install_btn: Button
var _exe_dir := ""
var _updater_path := ""
var _check_thr: Thread = null
var _check_out: Array = []

func _ready() -> void:
	# Steam-билд: обновления только через Стим — UI не существует (контракт).
	if OS.has_feature("steam_build"):
		queue_free()
		return
	_exe_dir = OS.get_executable_path().get_base_dir()
	_updater_path = _exe_dir.path_join("updater.exe")
	layer = 20
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build()
	_panel.hide()
	is_open = false

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo \
			and event.keycode == KEY_F9:
		toggle()
		get_viewport().set_input_as_handled()

func _process(_delta: float) -> void:
	# Страховка §4 ui_input_rules: пока окно открыто — мышь VISIBLE.
	if is_open and Input.get_mouse_mode() != Input.MOUSE_MODE_VISIBLE:
		Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)

func toggle() -> void:
	if is_open:
		close()
	else:
		open()

func open() -> void:
	is_open = true
	_panel.show()
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	_set_status("Версия игры: %s" % current_version(), Color(0.8, 0.85, 1.0))

func close() -> void:
	is_open = false
	_panel.hide()
	# Правило §1: закрытие UI возвращает захват в игру.
	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)

func current_version() -> String:
	return str(ProjectSettings.get_setting(VERSION_KEY, DEFAULT_VERSION))

func _flag_args() -> Array:
	var args: Array = []
	var repo := str(ProjectSettings.get_setting(SETTING_REPO, ""))
	if not repo.is_empty():
		args.append_array(["--repo", repo])
	var latest := str(ProjectSettings.get_setting(SETTING_LATEST_URL, ""))
	if not latest.is_empty():
		args.append_array(["--latest-url", latest])
	var key := str(ProjectSettings.get_setting(SETTING_PUBKEY, ""))
	if not key.is_empty():
		args.append_array(["--pubkey", key])
	return args

func _on_check_pressed() -> void:
	if not FileAccess.file_exists(_updater_path):
		_set_status("updater.exe не найден рядом с игрой (есть только в установке)",
				Color(1, 0.7, 0.3))
		return
	if _check_thr != null:
		return # проверка уже идёт
	_set_status("Проверяю обновления…", Color(0.7, 0.9, 1.0))
	_info.clear()
	_info.hide()
	_install_btn.hide()
	# OS.execute в 4.8-beta3 без blocking-параметра → блокирующий вызов в
	# отдельном потоке: сеть не фризит UI.
	_check_thr = Thread.new()
	if _check_thr.start(_check_worker.bind(_flag_args())) != OK:
		_check_thr = null
		_set_status("Не удалось запустить проверку (Thread)", Color(1, 0.4, 0.4))

func _check_worker(flags: Array) -> void:
	var out: Array = []
	var args: Array = ["--check", "--current-version", current_version(), "--json"]
	args.append_array(flags)
	# Блокирующий вариант: exit code 0 = ок, 2 = сеть/конфиг, 3 = нет данных.
	var code := OS.execute(_updater_path, args, out, false, false)
	_check_out = out
	call_deferred("_finish_check", code)

func _finish_check(exit_code: int) -> void:
	if _check_thr != null:
		_check_thr.wait_to_finish()
		_check_thr = null
	# stdout обновлятора — одна JSON-строка (бери последнюю {…} из вывода).
	var line := ""
	for l in _check_out:
		var s := str(l).strip_edges()
		if s.begins_with("{"):
			line = s
	if line.is_empty() or exit_code != 0:
		_set_status("Проверка не удалась (сеть? updater.exe вернул ошибку)",
				Color(1, 0.4, 0.4))
		return
	var data = JSON.parse_string(line)
	if not (data is Dictionary):
		_set_status("updater.exe вернул не-JSON ответ", Color(1, 0.4, 0.4))
		return
	if not bool(data.get("update_available", false)):
		_set_status("Обновлений нет — версия актуальна (%s)" % current_version(),
				Color(0.6, 1.0, 0.6))
		return
	var ver := str(data.get("version", "?"))
	# size_bytes в контракте nullable: null = HEAD не дал размер (CDN/сеть).
	# int(null) — SCRIPT ERROR «Nonexistent 'int' constructor» (поймано гейтом).
	var size := -1
	var raw_size = data.get("size_bytes", null)
	if raw_size is float or raw_size is int:
		size = int(raw_size)
	var notes := str(data.get("notes", ""))
	var size_txt := ""
	if size > 0:
		size_txt = " (%.1f МБ)" % (float(size) / (1024.0 * 1024.0))
	_set_status("Доступно обновление: %s%s" % [ver, size_txt], Color(0.6, 1.0, 0.6))
	_info.text = notes if not notes.is_empty() else "Без описания."
	_install_btn.show()

func _on_install_pressed() -> void:
	if not FileAccess.file_exists(_updater_path):
		_set_status("updater.exe не найден рядом с игрой", Color(1, 0.4, 0.4))
		return
	# apply: сайдкар ждёт наш PID, качает NSIS, ставит /P /UPDATE /R,
	# перезапускает сам. Мы просто выходим (коды 0 = нормальный выход).
	var args: Array = [
		"--apply", "--current-version", current_version(),
		"--wait-pid", str(OS.get_process_id()),
		"--install-dir", _exe_dir,
		"--relaunch", OS.get_executable_path(),
	]
	args.append_array(_flag_args())
	var pid := OS.create_process(_updater_path, args)
	if pid < 0:
		_set_status("Не удалось запустить установку", Color(1, 0.4, 0.4))
		return
	print("[UpdaterMenu] установка запущена (pid=%d), выходим" % pid)
	get_tree().quit(0)

func _set_status(text: String, color: Color) -> void:
	_status.text = text
	_status.add_theme_color_override("font_color", color)

func _build() -> void:
	var root_panel := PanelContainer.new()
	root_panel.custom_minimum_size = Vector2(520, 0)
	var margin := MarginContainer.new()
	for m in ["margin_left", "margin_right", "margin_top", "margin_bottom"]:
		margin.add_theme_constant_override(m, 12)
	var vb := VBoxContainer.new()
	vb.add_theme_constant_override("separation", 8)

	var title := Label.new()
	title.text = "Обновления (F9)"
	title.add_theme_font_size_override("font_size", 18)

	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART

	_info = RichTextLabel.new()
	_info.bbcode_enabled = false
	_info.fit_content = true
	_info.custom_minimum_size = Vector2(0, 60)
	_info.hide()

	_install_btn = Button.new()
	_install_btn.text = "Установить и перезапустить игру"
	_install_btn.hide()
	_install_btn.pressed.connect(_on_install_pressed)

	var check_btn := Button.new()
	check_btn.text = "Проверить обновления"
	check_btn.pressed.connect(_on_check_pressed)

	var close_btn := Button.new()
	close_btn.text = "Закрыть (F9)"
	close_btn.pressed.connect(close)

	vb.add_child(title)
	vb.add_child(_status)
	vb.add_child(_info)
	vb.add_child(_install_btn)
	vb.add_child(check_btn)
	vb.add_child(close_btn)
	margin.add_child(vb)
	root_panel.add_child(margin)
	add_child(root_panel)
	_panel = root_panel
	_center()

func _center() -> void:
	await get_tree().process_frame
	if is_instance_valid(_panel):
		var vp := get_viewport().get_visible_rect().size
		_panel.position = (vp - _panel.get_minimum_size()) * 0.5
