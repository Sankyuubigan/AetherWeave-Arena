extends RefCounted
## Хирургия клипов: производные анимации из готовых клипов библиотеки.
##
## Вынесено из Graphics/PlayerAnimationComponent.gd (файл перевалил за 500 строк).
## Все функции статические и чистые: исходный клип не мутируется, возвращается
## копия. Использование:
##     const CLIP_SURGERY := preload("res://Graphics/AnimClipSurgery.gd")
##     var a := CLIP_SURGERY.cut_range(lib.get_animation("Jump"), 0.33, 0.75)

## Копия клипа без отрезка [0, off): ключи ДО off удаляются, ОСТАЛЬНЫЕ
## сдвигаются назад на off. НЕ сдвигать ключи на месте: track_set_key_time
## пересортировывает трек, и цикл по индексам сбивается — ключи сдвигаются
## дважды/теряются (Jump_Launch схлопывался в 6 ключей с временами
## 0.32–0.41 и обрывом позы вниз = «не прыгает, сразу падает», 18.11.26;
## зонд probe_cut_range.gd: старый алгоритм 6 ключей, безопасный 26).
## Безопасно: собрать (время, значение, transition) ДО правок, очистить
## трек, вставить заново по возрастанию. Квирик 4.8: track_clear нет.
static func cut_from(src: Animation, off: float) -> Animation:
    var a: Animation = src.duplicate(true)
    for i in a.get_track_count():
        var times: Array = []
        var payloads: Array = []
        for k in a.track_get_key_count(i):
            var t: float = a.track_get_key_time(i, k)
            if t < off:
                continue
            times.append(t - off)
            payloads.append([a.track_get_key_value(i, k), a.track_get_key_transition(i, k)])
        for k in range(a.track_get_key_count(i) - 1, -1, -1):
            a.track_remove_key(i, k)
        for j in times.size():
            a.track_insert_key(i, times[j], payloads[j][0], payloads[j][1])
    a.length = maxf(a.length - off, 0.01)
    return a

## Копия клипа в диапазоне [start..end): голова срезается как в cut_from,
## хвост — ключи позже длины сегмента удаляются. Границы — по дампам ключей
## (Hips Y): Jump 0.75 = пик дуги, Landing 0.47 = низ приседа-удара.
static func cut_range(src: Animation, start: float, end: float) -> Animation:
    var a := cut_from(src, start)
    var seg := minf(end, src.length) - start
    for i in a.get_track_count():
        for k in range(a.track_get_key_count(i) - 1, -1, -1):
            if a.track_get_key_time(i, k) > seg:
                a.track_remove_key(i, k)
    a.length = maxf(seg, 0.01)
    return a

## Копия клипа, растянутая/сжатая до target_len (бывший custom_speed сальто)
static func stretched(src: Animation, target_len: float) -> Animation:
    var a: Animation = src.duplicate(true)
    var k: float = target_len / a.length
    for i in a.get_track_count():
        var times: Array = []
        var vals: Array = []
        for j in a.track_get_key_count(i):
            times.append(a.track_get_key_time(i, j) * k)
            vals.append(a.track_get_key_value(i, j))
        for j in range(a.track_get_key_count(i) - 1, -1, -1):
            a.track_remove_key(i, j)
        for j in times.size():
            a.track_insert_key(i, times[j], vals[j])
    a.length = target_len
    return a
