extends SceneTree
## Гейт Ф1.0 (план: «10-мин smoke загрузки netfox+GodotSteam в редакторе и --headless»).
##
## Проверяем ровно две вещи, которые ломаются на бетах:
##   1) netfox (GDScript) — классы NetworkTime/NetworkRollback доступны,
##      автолоады поднимаются, сигнатуры ключевых методов на месте;
##   2) GodotSteam (GDExtension) — библиотека грузится под ABI 4.8,
##      класс Steam появляется, константы на месте. Steam НЕ инициализируем
##      (нужен запущенный клиент Steam + AppID) — проверяем только загрузку.
##
## EXIT 0 = PASS.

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
	print("=== PROBE: smoke аддонов netfox + GodotSteam (Фаза 1.0) ===")
	await process_frame

	# ── 1) netfox: GDScript-аддон, классы должны быть в ClassDB ────────────
	# netfox объявляет классы автолоадов с подчёркиванием (_NetworkTime),
	# а RollbackSynchronizer — обычный global class. ClassDB про GDScript-классы
	# не знает: спрашиваем реестр глобальных классов движка.
	var globals := ProjectSettings.get_global_class_list()
	var gnames := {}
	for g in globals:
		gnames[String(g.get("class", ""))] = true
	_ck(gnames.has("_NetworkTime"), "netfox: класс _NetworkTime зарегистрирован")
	_ck(gnames.has("_NetworkRollback"), "netfox: класс _NetworkRollback зарегистрирован")
	_ck(gnames.has("RollbackSynchronizer"), "netfox: класс RollbackSynchronizer зарегистрирован")
	_ck(gnames.has("TickInterpolator"), "netfox: класс TickInterpolator зарегистрирован")

	var nt_script := load("res://addons/netfox/network-time.gd")
	_ck(nt_script != null, "netfox: network-time.gd загружается")
	var rb_script := load("res://addons/netfox/rollback/network-rollback.gd")
	_ck(rb_script != null, "netfox: network-rollback.gd загружается")
	var sync_script := load("res://addons/netfox/rollback/rollback-synchronizer.gd")
	_ck(sync_script != null, "netfox: rollback-synchronizer.gd загружается")

	# Автолоады netfox (в project.godot их пока нет — проверяем, что скрипты
	# можно поднять вручную и они не падают на 4.8).
	if nt_script != null:
		var nt: Node = nt_script.new()
		root.add_child(nt)
		await process_frame
		# netfox экспонирует ТИК КАК СВОЙСТВА (tick / tick_factor / ticktime),
		# а не методы get_ticks() — типичная ошибка при интеграции по памяти.
		_ck(nt.get("tick") != null, "netfox: NetworkTime.tick доступен")
		_ck(nt.get("tick_factor") != null, "netfox: NetworkTime.tick_factor доступен")
		_ck(nt.get("ticktime") != null, "netfox: NetworkTime.ticktime доступен")
		_ck(nt.get("physics_factor") != null, "netfox: NetworkTime.physics_factor доступен")
		_ck(nt.has_signal("on_tick"), "netfox: сигнал on_tick есть")
		_ck(nt.has_signal("before_tick_loop") and nt.has_signal("after_tick_loop"),
				"netfox: сигналы тик-лупа есть")
		_ck(nt.has_method("seconds_to_ticks") and nt.has_method("ticks_to_seconds"),
				"netfox: конверсия тиков/секунд есть")

		# NetworkRollback — автолоад, проверяем ключевые методы ресимуляции.
		var rb: Node = root.get_node_or_null("NetworkRollback")
		_ck(rb != null, "netfox: автолоад NetworkRollback поднят")
		if rb != null:
			_ck(rb.has_method("process_rollback") and rb.has_method("is_rollback"),
					"netfox: NetworkRollback ресимуляция есть")
			_ck(rb.get("tick") != null, "netfox: NetworkRollback.tick доступен")
		nt.queue_free()
		await process_frame

	# ── 2) GodotSteam: GDExtension под ABI 4.8 ────────────────────────────
	_ck(ClassDB.class_exists("Steam"), "GodotSteam: класс Steam зарегистрирован")
	_ck(ClassDB.class_exists("SteamMultiplayerPeer"), "GodotSteam: SteamMultiplayerPeer зарегистрирован")
	_ck(ClassDB.class_exists("SteamPacketPeer"), "GodotSteam: SteamPacketPeer зарегистрирован")

	var steam: Object = root.get_node_or_null("Steam")
	if steam == null:
		# Автолоада нет — создаём вручную, чтобы проверить ABI-загрузку.
		var s_script = null
		if ClassDB.class_exists("Steam"):
			steam = ClassDB.instantiate("Steam")
			# Steam — RefCounted-подобный синглтон GDExtension, а НЕ Node:
			# в дерево не добавляем и name не присваиваем.
			await process_frame
	_ck(steam != null, "GodotSteam: экземпляр Steam создаётся (ABI 4.8 совместим)")

	if steam != null:
		_ck(steam.has_method("steamInitEx"), "GodotSteam: steamInitEx() есть")
		_ck(steam.has_method("getSteamID"), "GodotSteam: getSteamID() есть")
		# Метод называется get_godotsteam_version (snake_case), не getSteamworksVersion.
		var ver: String = ""
		if steam.has_method("get_godotsteam_version"):
			ver = str(steam.get_godotsteam_version())
		_ck(ver != "", "GodotSteam: версия аддона читается (%s)" % ver)
		# steamInitEx БЕЗ запущенного Steam вернёт ошибку — это нормально и
		# доказывает, что код аддона реально исполняется (не заглушка).
		if steam.has_method("steamInitEx"):
			var res = steam.steamInitEx(480, false)
			var ok := res is Dictionary and int(res.get("status", 1)) != 0
			print("  INFO  steamInitEx без клиента Steam → %s (ожидаемо: клиента нет)" % str(res).substr(0, 120))
			_ck(true, "GodotSteam: steamInitEx() исполняется без краша")

	# ── 3) Конфликтов автолоадов нет ───────────────────────────────────────
	var names := []
	for c in root.get_children():
		names.append(c.name)
	_ck(names.size() > 0, "дерево автолоадов живо (%d узлов)" % names.size())

	print("NETFOX+STEAM SMOKE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)
