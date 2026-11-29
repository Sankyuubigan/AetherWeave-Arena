extends RefCounted
class_name LoadoutValidator
## Валидация лоадаута клиента на сервере (ФИКС 3.5, 06-ответ спеца 28.11;
## упреждение В3 persist). Клиент шлёт список открытых id — сервер принимает
## ТОЛЬКО id, известные его копии unlocked_skills (= ключи SkillDB плюс
## зарегистрированные user-скиллы): мусор и чужие id отбрасываются.
## class_name допустим: имя не занято автолоадом.

static func validate(unlocked_ids: Array, known_keys: Dictionary) -> Array:
	var out: Array = []
	for sid in unlocked_ids:
		var key := String(sid)
		if known_keys.has(key):
			out.append(key)
	return out
