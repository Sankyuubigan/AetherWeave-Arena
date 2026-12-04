extends RefCounted
## SSOT-АРБИТР ЗОН ВЗАИМОДЕЙСТВИЯ: «это игрок, которым управляет ЭТА машина».
##
## Зачем (баг t_0046, 04.12.26): «в серверном режиме не работают кнопки рядом с
## объектами — у портала не нажимается Z». Причина найдена по коду: триггеры зон
## (NPCTeleporter, SkillForge) сравнивали ИМЯ узла с литералом "Player":
##     if body.name == "Player":
## А PlayerSpawner в сети УДАЛЯЕТ штатный узел "Player" (_remove_builtin_player)
## и спавнит копии с именами "Player_<peer_id>" (Logic/Network/PlayerSpawner.gd,
## _spawn_for_peer). Итог: в серверном режиме узла с именем "Player" не существует
## вовсе → тело игрока никогда не совпадало → _player_near навсегда false →
## подсказка [Z] не появлялась и клавиша не обрабатывалась. Серверная валидация
## и репликация тут не при чём (они вообще не вызывались).
##
## Правило: имя узла — НЕ идентичность. Проверяем:
##   1) тело в группе "player" (группу ставит PlayerController, L127);
##   2) local_control == true — иначе диалог открывался бы на моём экране от
##      ЧУЖОЙ марионетки (она тоже в группе "player"/"players").
## На выделенном сервере у всех копий local_control = false ⇒ UI молчит, что верно:
## окна взаимодействия — клиентский UI.
##
## Файл намеренно без `class_name` и без внешних зависимостей: зоны грузят его
## через preload, поэтому арбитр не тянет тяжёлые модули (CombatRules и т.п.).


## true — зоне можно показывать подсказку и открывать окно по Z.
static func is_local_player(body: Node) -> bool:
	if body == null or not is_instance_valid(body):
		return false
	# Копия PlayerController всегда имеет свойство local_control (дефолт true).
	var lc = body.get("local_control")
	if lc != null:
		return body.is_in_group("player") and bool(lc)
	# Легаси/тестовые тела без PlayerController (простые CharacterBody3D в старых
	# сценах и пробах): решает группа, в крайнем случае — имя узла.
	return body.is_in_group("player") or body.name == "Player"
