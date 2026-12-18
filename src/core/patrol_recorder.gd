class_name PatrolRecorder
extends RefCounted
## 轻量 JSONL 牌谱记录器（每局一条记录）。
## 由 MatchEngine 在状态变更时同步调用；只在每局结束时追加写一行，不在事件循环里做磁盘 I/O。
##
## 字段：
##   schema / game_id / rule_variant / app_version / engine_version / seed
##   seats / events / result
## 牌名采用紧凑写法：1m-9m 万、1p-9p 筒、1s-9s 索、1z-7z 东..白。
## seed 为本局洗牌种子；同一规则版本 + 同一 seed + 同一事件动作序列可完整重放。

const SCHEMA := 1
const APP_VERSION := "1.3.0"
const RULE_VARIANT := "shuozhou"   # 当前游戏为山西扣点朔州版
const ENGINE_VERSION := "shansi-koudian-v5.0.0"

var enabled: bool = true
var record_dir: String = "user://patrols"

var seats: Array = []
var match_seed: int = 0
var round_seed: int = 0
var hand_index: int = 0
var dealer: int = 0
var match_mode: String = "4p_single"
var events: Array = []

var _active: bool = false
var _game_id: String = ""
var _start_scores: Array = []

func configure(p_seats: Array, p_match_seed: int = 0) -> void:
	seats = p_seats.duplicate(true)
	match_seed = p_match_seed

func begin_hand(p_round_seed: int, p_hand_index: int, p_dealer: int, p_match_mode: String, p_scores: Array) -> void:
	if not enabled:
		return
	round_seed = p_round_seed
	hand_index = p_hand_index
	dealer = p_dealer
	match_mode = p_match_mode
	events = []
	_start_scores = []
	for v in p_scores:
		_start_scores.append(int(v))
	_game_id = _new_uuid()
	_active = true

static func tile_str(tile_id: int) -> String:
	var t: int = int(tile_id) >> 2
	if t < 9:
		return "%dm" % (t + 1)
	if t < 18:
		return "%dp" % (t - 8)
	if t < 27:
		return "%ds" % (t - 17)
	return "%dz" % (t - 26)

static func _ids_to_strings(ids: Array) -> Array:
	var out: Array = []
	for tid in ids:
		out.append(tile_str(int(tid)))
	return out

static func _new_uuid() -> String:
	var b: PackedByteArray = Crypto.new().generate_random_bytes(16)
	var hx := ""
	for v in b:
		hx += "%02x" % int(v)
	# RFC 4122 v4 格式标记，便于外部工具当普通 UUID 解析
	var variant := "%x" % ((hx.substr(16, 1).hex_to_int() & 0x3) | 0x8)
	return "%s-%s-4%s-%s%s-%s" % [
		hx.substr(0, 8), hx.substr(8, 4), hx.substr(13, 3),
		variant, hx.substr(17, 3), hx.substr(20, 12)
	]

func on_deal(seat: int, hand_ids: Array) -> void:
	if not _active:
		return
	events.append({"t": "deal", "seat": seat, "hand": _ids_to_strings(hand_ids)})

func on_draw(seat: int, tile_id: int, rinshan: bool = false) -> void:
	if not _active:
		return
	var ev := {"t": "draw", "seat": seat, "tile": tile_str(tile_id)}
	if rinshan:
		ev["rinshan"] = true
	events.append(ev)

func on_discard(seat: int, tile_id: int, tsumogiri: bool) -> void:
	if not _active:
		return
	events.append({
		"t": "discard", "seat": seat, "tile": tile_str(tile_id),
		"tsumogiri": bool(tsumogiri),
	})

func on_riichi(seat: int, tile_id: int) -> void:
	if not _active:
		return
	events.append({"t": "riichi", "seat": seat, "tile": tile_str(tile_id)})

func on_pon(seat: int, tile_id: int, from_seat: int) -> void:
	if not _active:
		return
	events.append({"t": "pon", "seat": seat, "tile": tile_str(tile_id), "from": from_seat})

## kind: ankan / kakan / minkan
func on_kan(seat: int, tile_id: int, kind: String, from_seat: int = -1) -> void:
	if not _active:
		return
	var ev := {"t": "kan", "seat": seat, "tile": tile_str(tile_id), "kind": kind}
	if from_seat >= 0:
		ev["from"] = from_seat
	events.append(ev)

## 记录鸣牌/荣和窗口里的跳过（用于过水锁定与精确重放）
func on_skip(seat: int) -> void:
	if not _active:
		return
	events.append({"t": "skip", "seat": seat})

func on_hora(seat: int, win_tile_id: int, from_seat: int, tsumo: bool, hand_ids: Array, chankan: bool = false) -> void:
	if not _active:
		return
	var ev := {
		"t": "hora", "seat": seat, "tile": tile_str(win_tile_id),
		"from": -1 if tsumo else from_seat,
		"tsumo": bool(tsumo),
		"hand": _ids_to_strings(hand_ids),
	}
	if chankan:
		ev["chankan"] = true
	events.append(ev)

func on_ryuukyoku(tenpai: Array = []) -> void:
	if not _active:
		return
	var ev := {"t": "ryuukyoku"}
	if not tenpai.is_empty():
		var tp: Array = []
		for v in tenpai:
			tp.append(bool(v))
		ev["tenpai"] = tp
	events.append(ev)

func end_hand(result: Dictionary, final_scores: Array) -> void:
	if not enabled or not _active:
		return
	var deltas: Array = []
	for v in result.get("deltas", []):
		deltas.append(int(v))
	var sc: Array = []
	for v in final_scores:
		sc.append(int(v))
	var record := {
		"schema": SCHEMA,
		"game_id": _game_id,
		"rule_variant": RULE_VARIANT,
		"app_version": APP_VERSION,
		"engine_version": ENGINE_VERSION,
		"seed": round_seed,
		"hand_index": hand_index,
		"match_seed": match_seed,
		"match_mode": match_mode,
		"dealer": dealer,
		"start_scores": _start_scores,
		"seats": seats.duplicate(true),
		"events": events,
		"result": {
			"type": str(result.get("type", "draw")),
			"deltas": deltas,
			"scores": sc,
		},
	}
	_append_line(record)
	_active = false
	events = []

func get_record_dir() -> String:
	return ProjectSettings.globalize_path(record_dir)

func today_path() -> String:
	var d := Time.get_datetime_dict_from_system()
	return "%s/patrols_%04d%02d%02d.jsonl" % [record_dir, int(d["year"]), int(d["month"]), int(d["day"])]

func _append_line(record: Dictionary) -> void:
	var dir_abs := get_record_dir()
	if not DirAccess.dir_exists_absolute(dir_abs):
		var err := DirAccess.make_dir_recursive_absolute(dir_abs)
		if err != OK:
			push_warning("PatrolRecorder: cannot create dir %s (%d)" % [dir_abs, err])
			return
	var path := today_path()
	var mode := FileAccess.READ_WRITE if FileAccess.file_exists(path) else FileAccess.WRITE
	var f := FileAccess.open(path, mode)
	if f == null:
		push_warning("PatrolRecorder: cannot open %s" % path)
		return
	f.seek_end()
	f.store_line(JSON.stringify(record))
	f.close()