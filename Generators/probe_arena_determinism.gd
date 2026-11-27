extends SceneTree
## Гейт детерминизма HellArena (Фаза 0 SPEC §8): два прогона с одним seed
## обязаны дать одинаковый хэш высот террейна и позиций коллайдеров.
## Проверяем на чистой математике генератора — без инстанса сцены (быстро,
## и не зависит от графики). Запуск:
##   Godot --headless -s res://Generators/probe_arena_determinism.gd

const TERRAIN_SIZE := 200.0

func _init():
	var seed_a := 42
	var h1 := _hash_surface(seed_a)
	var h2 := _hash_surface(seed_a)
	var h3 := _hash_surface(seed_a + 1)

	var ok := true
	print("=== Gate: детерминизм HellArena ===")
	if h1 == h2:
		print("PASS  seed=%d два прогона идентичны: %d" % [seed_a, h1])
	else:
		print("FAIL  seed=%d прогоны разные: %d vs %d" % [seed_a, h1, h2])
		ok = false
	if h1 != h3:
		print("PASS  seed=%d и seed=%d различаются (сид реально влияет)" % [seed_a, seed_a + 1])
	else:
		print("FAIL  разные сиды дали одинаковый рельеф — сид не используется")
		ok = false

	var r1 := _hash_scatter(seed_a, 1)
	var r2 := _hash_scatter(seed_a, 1)
	if r1 == r2:
		print("PASS  скаттер(канал 1) воспроизводим: %d" % r1)
	else:
		print("FAIL  скаттер не воспроизводим")
		ok = false

	print("=== ИТОГ: %s ===" % ("PASS" if ok else "FAIL"))
	quit(0 if ok else 1)

## Хэш рельефа: те же формула и параметры, что в HellArena._ready/_height.
func _hash_surface(sd: int) -> int:
	var noise := FastNoiseLite.new()
	noise.seed = sd
	noise.frequency = 0.02
	noise.fractal_type = FastNoiseLite.FRACTAL_FBM
	noise.fractal_octaves = 5
	noise.fractal_gain = 0.55
	var acc := 0
	# Сетка 41×41 по всей арене (шаг 5 м) — достаточно, чтобы поймать расхождение.
	var x := -TERRAIN_SIZE / 2.0
	while x <= TERRAIN_SIZE / 2.0:
		var z := -TERRAIN_SIZE / 2.0
		while z <= TERRAIN_SIZE / 2.0:
			var h := snappedf(noise.get_noise_2d(x, z) * 5.0, 0.0001)
			acc = hash(str(acc) + str(h))
			z += 5.0
		x += 5.0
	return acc

## Хэш скаттера: та же схема сида, что HellArena._rng(channel).
func _hash_scatter(sd: int, channel: int) -> int:
	var r := RandomNumberGenerator.new()
	r.seed = hash(str(sd) + ":" + str(channel))
	var acc := 0
	for i in 50:
		acc = hash(str(acc) + str(snappedf(r.randf_range(-90.0, 90.0), 0.0001)))
	return acc
