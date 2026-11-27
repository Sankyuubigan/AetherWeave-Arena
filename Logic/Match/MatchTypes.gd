class_name MatchTypes
extends RefCounted
## Единые типы матча (SPEC_NETWORK_ARCH §4.1). Только данные — без логики,
## чтобы один и тот же файл читали сервер, клиент и headless.

enum GameMode {
	COOP_PVE = 0,     ## Все игроки в TEAM_ALPHA, мобы враждебны. Разрешены дуэли.
	PVP_1V1 = 1,      ## 1 на 1, мобы не спавнятся.
	PVP_2V2 = 2,      ## 2 на 2, мобы не спавнятся.
	PVPVE_TEAMS = 3,  ## Команды + мобы, враждебные обеим командам.
}

enum MatchState {
	LOBBY = 0,
	LOADING_ARENA = 1,
	COUNTDOWN = 2,
	PLAYING = 3,
	ROUND_END = 4,
	MATCH_END = 5,
}

enum TeamId {
	NEUTRAL = 0,
	TEAM_ALPHA = 1,
	TEAM_BRAVO = 2,
	TEAM_MOBS = 100,
}

enum DuelState {
	NONE = 0,
	REQUESTED = 1,
	COUNTDOWN = 2,
	ACTIVE = 3,
	FINISHED = 4,
}

## Спавн-позиции по режиму (§7.4): кооп — кольцо r=4 вокруг центра,
## PvP — две группы по сторонам, лицом к центру.
static func spawn_offsets(mode: int, team_id: int, slot_index: int) -> Vector3:
	if mode == GameMode.COOP_PVE:
		var ang := TAU * float(slot_index) / 4.0
		return Vector3(cos(ang) * 4.0, 0.0, sin(ang) * 4.0)
	var side := -1.0 if team_id == TeamId.TEAM_ALPHA else 1.0
	var z_off := -3.0 if slot_index % 2 == 0 else 3.0
	return Vector3(24.0 * side, 0.0, z_off)
