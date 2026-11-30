class_name CombatIdentity
extends Node
## Идентичность бойца для арбитра урона (SPEC §4.2). Висит на каждом, кто
## может получать/наносить урон: игрок, моб, дамми. Только данные — правила
## в CombatRules, чтобы не дублировать `if team != team` по снарядам/скиллам.

## Уникальный id сущности в матче (сервер выдаёт при спавне, оффлайн = 0).
@export var entity_id: int = 0
## Владелец-пир (в оффлайне 1). Нужен для RPC и персиста профиля.
@export var peer_id: int = 1
@export var team_id: int = MatchTypes.TeamId.NEUTRAL
## Активная дуэль: 0 = нет. У обоих дуэлянтов одинаковый ненулевой id —
## CombatRules по нему разрешает урон сквозь команду.
@export var active_duel_id: int = 0
## Включён ли friendly-fire внутри команды (для будущих режимов).
@export var allow_friendly_fire: bool = false
## PvP-флаг: true, пока игрок в PvP-зоне или в 3-секундном grace после выхода.
## Ставит сервер (PvpZones), клиент получает снимком; у мобов всегда false.
@export var pvp_flagged: bool = false
## Абсолютное время (мс, Time.get_ticks_msec()), до которого держится флаг.
@export var pvp_grace_until_ms: int = 0

func is_alive() -> bool:
	var hc := get_parent().get_node_or_null("HealthComponent") if get_parent() else null
	if hc == null:
		var pl := get_parent()
		if pl != null and pl.has_method("get"):
			var hp = pl.get("player_hp")
			return hp == null or int(hp) > 0
		return true
	return not bool(hc.get("is_dead"))
