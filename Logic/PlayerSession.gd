extends Node

## Персист состояния скиллов между картами (19.11.26) — расширен В3
## (ССОТ «24.11.26 Кооператив (сеть).md»): здесь живёт ЕДИНЫЙ PlayerRecord
## рантайма. Между запусками игры профиль персистится в LocalProfileStore
## (user://profiles/offline_profile.json): загрузка в _ready, сохранение при
## каждом capture. Геймплей читает записи по peer_id через
## NetworkManager.get_player_record(peer_id) — без ветвления «if offline»
## по коду (в оффлайне NetworkManager отдаёт наш record, peer_id = 1).
##
## Легаси-API сохранён: capture/restore зовут
## PlayerSpawner._remove_builtin_player (F3.1: capture ДО queue_free) и
## PlayerController._exit_tree. Зеркала unlocked_skills/skill_points/bar
## оставлены совместимости ради — истина теперь в record.

var has_state: bool = false
var unlocked_skills: Dictionary = {}
var skill_points: int = 50
var bar: Array = []  # skill_id по слотам ActionBar (зеркало record.equipped_bar)
## Единая запись рантайма (SPEC В3): снапшотится с живого игрока, применяется
## к новому инстансу, сериализуется в LocalProfileStore.
var record: PlayerRecord = PlayerRecord.new()
## Запись профиля на диск. Пробники (-s) НЕ пишут реальный профиль: их
## capture-манипуляции (разлоченные скиллы/очки) протекли в
## offline_profile.json — вопрос юзера 28.11.26 «почему при старте скиллы
## уже куплены». Реальная игра и серверный билд запускаются без -s; тест
## персиста (probe_b3_profile_persist) включает запись явно.
var save_enabled := "-s" not in OS.get_cmdline_args()

func _ready() -> void:
	if LocalProfileStore.has_profile():
		var loaded := LocalProfileStore.load_record()
		if loaded != null:
			record = loaded
			has_state = true
			_mirror_from_record()

func capture(player: Node) -> void:
	record.capture_from(player, _my_peer_id())
	has_state = true
	_mirror_from_record()
	# Профиль между запусками: пишем при каждом снапшоте (выход/смена карты).
	if save_enabled:
		LocalProfileStore.save(record)

func restore(player: Node) -> void:
	if not has_state:
		return
	# Чужие/устаревшие id молча пропускаются внутри record.apply_to —
	# у нового инстанса только ключи SkillDB (заполняются в _ready до restore).
	record.apply_to(player)

func _mirror_from_record() -> void:
	unlocked_skills = record.unlocked_skills.duplicate()
	skill_points = record.skill_points
	bar = record.equipped_bar.duplicate()

func _my_peer_id() -> int:
	var api := get_tree().get_multiplayer()
	if api == null or api.multiplayer_peer == null:
		return 1
	return api.get_unique_id()
