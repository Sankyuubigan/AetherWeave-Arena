extends SceneTree
## Гейт PRP Фаза 1 (физ-слои): SSOT-имена ↔ биты ↔ ФАКТИЧЕСКИЕ значения физики.
## Печатает реальные collision_layer/mask игрока/врага/снаряда и сверяет с
## PhysicsLayers — «переназвал слои» без этого недоказуемо (спец п.7).
## Одиночный процесс, без сети. EXIT 0 = ALL PASS.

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
	print("=== PROBE: физические слои (PRP Фаза 1) ===")

	# ── 1) SSOT: имена слоёв project.godot ↔ биты PhysicsLayers ──────────
	var names := ["world", "enemies", "player_body", "hurtboxes",
			"projectiles", "interactables", "nav_blockers", "reserved"]
	var bits := [PhysicsLayers.WORLD, PhysicsLayers.ENEMIES,
			PhysicsLayers.PLAYER_BODY, PhysicsLayers.HURTBOXES,
			PhysicsLayers.PROJECTILES, PhysicsLayers.INTERACTABLES,
			PhysicsLayers.NAV_BLOCKERS, PhysicsLayers.RESERVED]
	for i in range(8):
		var setting: String = ProjectSettings.get_setting(
				"layer_names/3d_physics/layer_%d" % (i + 1), "")
		_ck(setting == names[i],
				"layer_%d имя=%s (ожидалось %s)" % [i + 1, setting, names[i]])
		_ck(int(bits[i]) == 1 << i,
				"бит слоя %d = %d (1 << %d)" % [i + 1, bits[i], i])

	# ── 2) Маски ──────────────────────────────────────────────────────────
	_ck(PhysicsLayers.MASK_PROJECTILE == (1 | 8),
			"MASK_PROJECTILE == WORLD|HURTBOXES")
	_ck(PhysicsLayers.MASK_SHOOTABLE == (1 | 2 | 8),
			"MASK_SHOOTABLE == WORLD|ENEMIES|HURTBOXES")
	_ck(PhysicsLayers.MASK_GROUNDCHECK == 1, "MASK_GROUNDCHECK == WORLD")

	# ── 3) ФАКТ: снаряды ─────────────────────────────────────────────────
	var proj: Area3D = load("res://Logic/ProjectileComponent.gd").new()
	root.add_child(proj)
	await process_frame
	print("  ФАКТ  ProjectileComponent layer=%d mask=%d"
			% [proj.collision_layer, proj.collision_mask])
	_ck(proj.collision_mask == PhysicsLayers.MASK_PROJECTILE,
			"снаряд маскирует WORLD|HURTBOXES")
	proj.free()

	for path in ["res://Logic/HomingProjectileComponent.gd",
			"res://Logic/HomingHealProjectileComponent.gd"]:
		var h: Area3D = load(path).new()
		root.add_child(h)
		await process_frame
		print("  ФАКТ  %s layer=%d mask=%d"
				% [path.get_file(), h.collision_layer, h.collision_mask])
		_ck(h.collision_mask == PhysicsLayers.MASK_PROJECTILE,
				"%s маскирует WORLD|HURTBOXES" % path.get_file())
		h.free()

	# ── 4) ФАКТ: Hurtbox (легаси-апгрейд слоя) ────────────────────────────
	var hb: Area3D = load("res://Logic/Combat/Hurtbox.gd").new()
	root.add_child(hb)
	await process_frame
	print("  ФАКТ  Hurtbox layer=%d mask=%d" % [hb.collision_layer, hb.collision_mask])
	_ck(hb.collision_layer == PhysicsLayers.PLAYER_BODY, "Hurtbox дефолт → PLAYER_BODY")
	_ck(hb.collision_mask == 0, "Hurtbox mask 0")
	hb.free()
	var hb2: Area3D = load("res://Logic/Combat/Hurtbox.gd").new()
	hb2.collision_layer = PhysicsLayers.INTERACTABLES # сцене/сборщику виднее
	root.add_child(hb2)
	await process_frame
	_ck(hb2.collision_layer == PhysicsLayers.INTERACTABLES,
			"Hurtbox: выставленный сценой слой НЕ перезаписывается")
	hb2.free()

	# ── 5) ФАКТ: JellyHitbox (AnimatableBody3D-обёртка, НЕ Area3D!) ──────
	var jh: AnimatableBody3D = load("res://Logic/JellyHitbox.gd").new()
	root.add_child(jh)
	await process_frame
	print("  ФАКТ  JellyHitbox layer=%d mask=%d" % [jh.collision_layer, jh.collision_mask])
	_ck(jh.collision_layer == PhysicsLayers.HURTBOXES, "JellyHitbox слой HURTBOXES")
	_ck(jh.collision_mask == 0, "JellyHitbox mask 0 (детект-only)")
	jh.free()

	# ── 6) ФАКТ: JellyMonster (тело + мувер + хитбокс) ───────────────────
	var jelly: Node3D = load("res://Logic/JellyMonster.gd").new()
	root.add_child(jelly)
	for i in range(3):
		await process_frame
	var mover: PhysicsBody3D = jelly.get("_mover")
	var jhb: Node = jelly.get_node_or_null("JellyHitbox")
	print("  ФАКТ  JellyMonster layer=%d mask=%d"
			% [jelly.collision_layer, jelly.collision_mask])
	if mover != null:
		print("  ФАКТ  JellyMover layer=%d mask=%d"
				% [mover.collision_layer, mover.collision_mask])
	if jhb != null:
		print("  ФАКТ  JellyHitbox(в желе) layer=%d mask=%d"
				% [jhb.collision_layer, jhb.collision_mask])
	_ck(jelly.collision_layer == PhysicsLayers.ENEMIES, "тело желе — слой ENEMIES")
	_ck(jelly.collision_mask == PhysicsLayers.ENEMIES,
			"тело желе маскирует ENEMIES (пол/мувер исключены)")
	_ck(mover != null and mover.collision_layer == PhysicsLayers.WORLD,
			"мувер желе — слой WORLD")
	_ck(jhb != null and jhb.collision_layer == PhysicsLayers.HURTBOXES,
			"хитбокс желе — слой HURTBOXES")
	jelly.free()

	# ── 7) ФАКТ: игрок (player.tscn) ─────────────────────────────────────
	var ps: PackedScene = load("res://Scenes/player.tscn")
	_ck(ps != null, "player.tscn загрузилась")
	if ps != null:
		var player: Node = ps.instantiate()
		root.add_child(player)
		await process_frame
		await process_frame
		print("  ФАКТ  Player body layer=%d mask=%d"
				% [player.collision_layer, player.collision_mask])
		_ck(player is CharacterBody3D, "корень игрока CharacterBody3D")
		# Тело игрока — легаси-дефолт на слое мира (tscn слой не ставит);
		# зона урона игрока живёт на PLAYER_BODY. Фиксируем текущую реальность.
		_ck(player.collision_layer == PhysicsLayers.WORLD,
				"тело игрока — слой WORLD (легаси-дефолт)")
		_ck(player.collision_mask == PhysicsLayers.WORLD,
				"тело игрока маскирует WORLD")
		player.free()

	print("PHYS LAYERS GATE: " + ("ALL PASS" if _fails == 0 else "FAIL %d" % _fails))
	quit(0 if _fails == 0 else 1)
