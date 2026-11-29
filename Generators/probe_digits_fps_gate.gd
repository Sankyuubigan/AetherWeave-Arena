extends SceneTree
## Гейт багов 6-7 (репорт юзера 28.11.26, второй заход). ОКОННЫЙ прогон.
##   godot -s res://Generators/probe_digits_fps_gate.gd
##
## Баг 6: «цифры хп выше, в центре экрана прямо на прицеле».
##   Корни (найдены СКРИНШОТОМ, не догадкой):
##   (а) PlayerHud.hp_label был PRESET_FULL_RECT+центровка → «100/100» в ЦЕНТРЕ
##       экрана; теперь якоря/оффсеты = прямоугольник полоски (низ экрана).
##   (б) Легаси-адаптер HealthComponent держал show_percentage=true и плашку на
##       2.5 м — единственный враг с процентом; теперь false и 2.05 м.
## Баг 7: «фпс 60 и выше не поднимается». Корень: vsync включён по умолчанию
##   → fps = частота монитора. Фикс: project.godot vsync_mode=0 + тумблер F2.
##   Гейт: окно стартует с vsync ВЫКЛ и fps заметно > 60.
## EXIT 0 = PASS.

var fails := 0

func _ck(cond: bool, label: String) -> void:
	if cond:
		print("  PASS  %s" % label)
	else:
		fails += 1
		print("  FAIL  %s" % label)

func _init() -> void:
	call_deferred("_run")

func _run() -> void:
	print("=== ГЕЙТ: цифры HP в HUD/над жертвой + fps без vsync-потолка ===")
	var arena = load("res://Scenes/MainArena.tscn").instantiate()
	root.add_child(arena)
	current_scene = arena
	for i in 40:
		await physics_frame

	# ── Баг 7: vsync-режим окна и живой fps ─────────────────────────────────
	var vs := DisplayServer.window_get_vsync_mode(0)
	print("  DIAG  vsync_mode=%d (0=off,1=on) | max_fps=%d | экран %s Гц" % [
			vs, Engine.max_fps, str(DisplayServer.screen_get_refresh_rate(0))])
	_ck(vs == DisplayServer.VSYNC_DISABLED,
			"vsync выключен в окне (было: on → ровно 60 fps)")
	var n0 := Engine.get_frames_drawn()
	var t0 := Time.get_ticks_msec()
	while Time.get_ticks_msec() - t0 < 2000:
		await process_frame
	var fps := float(Engine.get_frames_drawn() - n0) \
			/ (float(Time.get_ticks_msec() - t0) / 1000.0)
	print("  DIAG  живой fps=%.0f" % fps)
	_ck(fps > 90.0, "fps не заперт на 60 (%.0f > 90)" % fps)

	# ── Баг 6а: HUD-цифры HP на полоске, не в центре экрана ─────────────────
	var player = arena.get_node_or_null("Player")
	_ck(player != null, "игрок найден")
	if player == null:
		quit(1)
		return
	var hud = player.get_node_or_null("PlayerHUD")
	_ck(hud != null, "PlayerHUD на месте")
	if hud == null:
		quit(1)
		return
	var bar: Control = hud.get("hp_bar")
	var lbl: Control = hud.get("hp_label")
	_ck(bar != null and lbl != null, "полоска HP и метка созданы")
	if bar != null and lbl != null:
		var center := Vector2(root.get_visible_rect().size) * 0.5
		var lb_rect := lbl.get_global_rect()
		var br_rect := bar.get_global_rect()
		print("  DIAG  label rect=%s | bar rect=%s | центр экрана=%s"
				% [lb_rect, br_rect, center])
		_ck(absf(lb_rect.get_center().y - br_rect.get_center().y) < 4.0,
				"метка лежит НА полоске HP (Δy %.1f px)" % absf(lb_rect.get_center().y - br_rect.get_center().y))
		_ck(not lb_rect.has_point(center),
				"метка НЕ в центре экрана (на прицеле)")
		_ck(lb_rect.get_center().y > root.get_visible_rect().size.y * 0.75,
				"метка в нижней части экрана (y=%.0f)" % lb_rect.get_center().y)

	# ── Баг 6б: плашка манекена без процента и на уровне головы ─────────────
	var dummy = arena.get_node_or_null("Dummy")
	_ck(dummy != null, "манекен найден")
	if dummy != null:
		var hp_bar = dummy.get("hp_bar")
		var fs = dummy.get("floating_sprite")
		_ck(hp_bar != null and not hp_bar.show_percentage,
				"процент на плашке манекена ВЫКЛЮЧЕН (был единственным в игре)")
		_ck(fs != null and absf(float(fs.position.y) - 2.05) < 0.01,
				"плашка на уровне головы 2.05 м (было 2.5)")

	# ── Баг 6в: цифра урона над жертвой, не выше головы ─────────────────────
	var feedback = dummy.get_node_or_null("CombatFeedback") if dummy else null
	if feedback != null:
		var want: Vector3 = dummy.global_position + Vector3(0, 1.6, 0)
		var got: Vector3 = feedback.call("_number_pos")
		_ck(got.distance_to(want) < 0.01, "точка цифр урона = якорь + 1.6 м")

	print("DIGITS+FPS GATE: " + ("ALL PASS" if fails == 0 else "FAIL %d" % fails))
	quit(0 if fails == 0 else 1)
