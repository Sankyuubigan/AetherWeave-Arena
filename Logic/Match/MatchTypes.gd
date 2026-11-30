class_name MatchTypes
extends RefCounted
## Единые типы матча. Один общий сервер (решение спеца, 07-ответ md):
## режимов больше нет — PvP включается ПРОСТРАНСТВОМ (PvpZone на арене),
## а не выбором в меню. GameMode.OPEN_WORLD = 0 сохранён как совместимый
## идентификатор для старых логов/снапшотов.

enum GameMode {
	OPEN_WORLD = 0,
}

enum MatchState {
	LOBBY = 0,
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

## Спавн: кольцо r=4 вокруг центра. PvP — это зона на карте, а не режим,
## поэтому отдельных PvP-смещений больше нет.
static func spawn_offsets(_mode: int = 0, _team_id: int = 0, slot_index: int = 0) -> Vector3:
	var ang := TAU * float(slot_index) / 4.0
	return Vector3(cos(ang) * 4.0, 0.0, sin(ang) * 4.0)
