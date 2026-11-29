extends RefCounted
class_name NetSnapshotCodec
## Кодек батч-снапшотов врагов (Фаза 4, ССОТ «24.11.26 Кооператив (сеть).md»):
## компактная упаковка позиций всех мобов в один PackedByteArray на тик
## рассылки (20 Гц). Экономика: entry = 12 байт, 13 мобов ≈ 162 Б/батч ≈
## 3.3 КБ/с — бюджет гейта 45 КБ/с соблюдается с запасом.
##
## Байт-формат батча: [tick u32][count u16][entry × count]
## entry: [id u16][x i16][y i16][z i16][yaw i16][hp u8][flags u8]
##   координаты — метры × 100 (диапазон ±327.67 м), yaw — радианы × 10000
##   (wrapf(-PI..PI) → ±31416 < int16 max), hp — доля × 255, flags — бит 0 = dead.

const POS_SCALE := 100.0
const POS_MAX := 327.67
const YAW_SCALE := 10000.0
const HP_SCALE := 255.0
const FLAG_DEAD := 1

const ENTRY_SIZE := 12  # id u16 + x/y/z i16 + yaw i16 + hp u8 + flags u8

## Упаковать батч. entries — Array из [id:int, pos:Vector3, yaw:float,
## hp_frac:float, flags:int].
static func encode_batch(tick: int, entries: Array) -> PackedByteArray:
	var buf := StreamPeerBuffer.new()
	buf.big_endian = false
	buf.put_u32(tick & 0xFFFFFFFF)
	buf.put_u16(entries.size() & 0xFFFF)
	for e in entries:
		var id: int = int(e[0])
		var pos: Vector3 = e[1]
		var yaw: float = wrapf(float(e[2]), -PI, PI)
		var hp: float = clampf(float(e[3]), 0.0, 1.0)
		var flags: int = int(e[4]) & 0xFF
		buf.put_u16(id & 0xFFFF)
		buf.put_16(_clamp_i16(pos.x * POS_SCALE))
		buf.put_16(_clamp_i16(pos.y * POS_SCALE))
		buf.put_16(_clamp_i16(pos.z * POS_SCALE))
		buf.put_16(_clamp_i16(yaw * YAW_SCALE))
		buf.put_u8(int(roundf(hp * HP_SCALE)))
		buf.put_u8(flags)
	return buf.data_array

## Распаковать батч → {"tick": int, "entries": Array[[id, Vector3, yaw,
## hp_frac, flags], ...]}. Битый/короткий буфер → пустой словарь (честный
## отказ без исключения — unreliable-пакеты могут теряться/приходить рваными).
static func decode_batch(data: PackedByteArray) -> Dictionary:
	var buf := StreamPeerBuffer.new()
	buf.big_endian = false
	buf.data_array = data
	if buf.get_available_bytes() < 6:
		return {}
	var tick := buf.get_u32()
	var count := buf.get_u16()
	if buf.get_available_bytes() < count * ENTRY_SIZE:
		return {}
	var entries: Array = []
	for i in count:
		var id := buf.get_u16()
		var x := buf.get_16() / POS_SCALE
		var y := buf.get_16() / POS_SCALE
		var z := buf.get_16() / POS_SCALE
		var yaw := buf.get_16() / YAW_SCALE
		var hp := buf.get_u8() / HP_SCALE
		var flags := buf.get_u8()
		entries.append([id, Vector3(x, y, z), yaw, hp, flags])
	return {"tick": tick, "entries": entries}

static func _clamp_i16(v: float) -> int:
	return int(clampf(roundf(v), -32768.0, 32767.0))
