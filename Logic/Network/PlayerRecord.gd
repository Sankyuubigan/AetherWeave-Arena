class_name PlayerRecord
extends RefCounted
## Рантайм-профиль игрока (SPEC §В3). Геймплей НИКОГДА не читает файлы
## напрямую и не ветвится по `if offline`: он берёт запись через
## NetworkManager.get_player_record(peer_id). Откуда запись пришла —
## решает ProfileStore (локальный файл / Steam P2P / серверный профиль).

var peer_id: int = 1
var steam_id: int = 0
var display_name: String = ""
var team_id: int = MatchTypes.TeamId.TEAM_ALPHA
var unlocked_skills: Dictionary = {}
var skill_points: int = 50
var equipped_bar: Array = []      # skill_id по слотам ActionBar
var kills: int = 0
var deaths: int = 0
var ready: bool = false
var duel_opt_in: bool = false

func to_dict() -> Dictionary:
	return {
		"peer_id": peer_id,
		"steam_id": steam_id,
		"display_name": display_name,
		"team_id": team_id,
		"unlocked_skills": unlocked_skills.duplicate(),
		"skill_points": skill_points,
		"equipped_bar": equipped_bar.duplicate(),
		"kills": kills,
		"deaths": deaths,
	}

static func from_dict(d: Dictionary) -> PlayerRecord:
	var r := PlayerRecord.new()
	r.peer_id = int(d.get("peer_id", 1))
	r.steam_id = int(d.get("steam_id", 0))
	r.display_name = str(d.get("display_name", ""))
	r.team_id = int(d.get("team_id", MatchTypes.TeamId.TEAM_ALPHA))
	var us = d.get("unlocked_skills", {})
	r.unlocked_skills = us.duplicate() if us is Dictionary else {}
	r.skill_points = int(d.get("skill_points", 50))
	var bar = d.get("equipped_bar", [])
	r.equipped_bar = bar.duplicate() if bar is Array else []
	r.kills = int(d.get("kills", 0))
	r.deaths = int(d.get("deaths", 0))
	return r

## Снимок с живого игрока (совместим с прежним PlayerSession.capture).
## peer_id передаётся снаружи: RefCounted не имеет доступа к `multiplayer`.
func capture_from(player: Node, owner_peer_id: int = 1) -> void:
	if player == null:
		return
	var us = player.get("unlocked_skills")
	if us is Dictionary:
		unlocked_skills = us.duplicate()
	var sp = player.get("skill_points")
	if sp != null:
		skill_points = int(sp)
	equipped_bar = []
	var bar := player.get_node_or_null("ActionBar")
	if bar != null:
		var slots = bar.get("slots")
		if slots is Array:
			for slot in slots:
				equipped_bar.append(slot.get("skill_id"))
	peer_id = owner_peer_id

## Применение к живому игроку (совместим с прежним PlayerSession.restore).
func apply_to(player: Node) -> void:
	if player == null:
		return
	var us = player.get("unlocked_skills")
	if us is Dictionary:
		for sid in unlocked_skills:
			if us.has(sid):     # чужие/устаревшие id молча пропускаем
				us[sid] = unlocked_skills[sid]
	if player.get("skill_points") != null:
		player.set("skill_points", skill_points)
	# БАГ 29.11.26 «при подключении пропадают умения с нижней панели»:
	# restore применял только unlocked_skills/SP — equipped_bar НЕ ехал,
	# а PlayerSpawner._ensure_local_loadout видел has_state и пропускал
	# дефолт. Итог: слоты ActionBar пустые при входе в сеть.
	# PlayerSession.capture снимает bar ДО queue_free старого игрока — здесь
	# кладём его обратно в свежего. set_skill(id) — единственный легальный
	# способ наполнить слот (ActionBar.gd:304), пустая строка = слот пуст.
	var bar_node := player.get_node_or_null("ActionBar")
	if bar_node != null and not equipped_bar.is_empty():
		var slots = bar_node.get("slots")
		if slots is Array:
			for i in (slots as Array).size():
				var sid := "" if i >= equipped_bar.size() else str(equipped_bar[i])
				var slot_node = slots[i]
				if slot_node is Node:
					(slot_node as Node).call("set_skill", sid)
				elif slots[i] is Dictionary:
					(slots[i] as Dictionary)["skill_id"] = sid
