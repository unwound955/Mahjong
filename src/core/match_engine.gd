class_name MatchEngine
extends RefCounted
## 山西扣点（朔州版）对局状态机（四人 / 136 张 / 无吃）。
## 移植自 shansi_koudian_ai/shansi_match.ts，保留原日麻 MatchEngine 的字段与方法名，
## 以便牌桌 UI 与局域网协议直接复用。
##
## 规则要点：
##   · 牌点：万筒索 1-9 点，风字 10 点；1/2/3 不能胡，4/5/6 只能自摸，7 点以上可点炮
##   · 必须报听（扣牌），报听后只能摸切、不能碰/明杠；可暗杠/加杠但听口不能变
##   · 不能吃；可碰 / 明杠 / 暗杠 / 加杠；截胡按逆时针离出牌人最近者优先
##   · 一包三：未报听者点炮给已报听者，放铳者付 3 份
##   · 过胡：放过某张听口牌后，本局同一张牌型只能自摸
##   · 抢杠：加杠牌点 ≥7 且被听口者要 → 按点炮结算；暗杠包胡：未报听者暗杠被听口者要 → 包胡
##   · 杠分即时结算（明杠牌点、暗杠牌点×2，三家各出）
##   · 黄庄：牌墙剩 6 墩（12 张）+ 每开一杠多留 1 墩（2 张）起不能摸
##   · 坐庄（扣点轮庄）：庄家胡牌或黄庄则连庄；闲家胡牌由庄家下家坐庄
##   · 一圈 = 四家各坐一次庄（连庄只加打、不换庄、不推进一圈）；一圈 = 4 个庄次，两圈 = 8 个庄次

enum Phase {
	IDLE,
	WAIT_SELF_ACTION,
	WAIT_CLAIMS,
	ROUND_OVER,
	MATCH_OVER,
}

const MELD_PON := "pon"
const MELD_MINKAN := "daiminkan"
const MELD_ANKAN := "ankan"
const MELD_KAKAN := "shouminkan"

var rules: RulesConfig = RulesConfig.new()
var rng: RandomNumberGenerator = RandomNumberGenerator.new()
var player_count: int = 4

# Match-level state
var scores: Array[int] = [10000, 10000, 10000, 10000]
var round_wind: int = 0
var round_index: int = 0
var dealer_seat: int = 0
var honba: int = 0
var riichi_sticks: int = 0
var hand_index: int = 0

# Round-level state
var phase: Phase = Phase.IDLE
var wall: Array[int] = []
var dead_wall: Array[int] = []
var dora_count: int = 1
var total_kans: int = 0
var kan_owners: Dictionary = {}

var hands: Array = [[], [], [], []]
var melds: Array = [[], [], [], []]
var discards: Array = [[], [], [], []]
var kitas: Array = [[], [], [], []]          # 山西扣点无拔北，保留空数组兼容 UI
var is_riichi: Array[bool] = [false, false, false, false]   # 山西规则中表示「已报听」
var is_double_riichi: Array[bool] = [false, false, false, false]
var ippatsu_active: Array[bool] = [false, false, false, false]
var temp_furiten: Array[bool] = [false, false, false, false]
var riichi_furiten: Array[bool] = [false, false, false, false]
var riichi_discard_index: Array[int] = [-1, -1, -1, -1]

var turn_seat: int = 0
var drawn_tile_id: int = -1
var drawn_rinshan_ankan: bool = false
var drawn_rinshan_minkan: bool = false
var last_discard_tile_id: int = -1
var last_discard_seat: int = -1
var rinshan_pending: bool = false
var first_turn_intact: bool = true
var turns_taken: Array[int] = [0, 0, 0, 0]
var forbidden_discard_types: Array[int] = []

# 山西扣点专属状态
var shansi: Dictionary = {}
var passed: Array = [[], [], [], []]         # passed[seat][type] = true 表示过胡锁定
var wait_types: Array = [[], [], [], []]     # 报听时的听口牌型
var tenpai_turn: Array[int] = [-1, -1, -1, -1]  # 报听舍牌在牌河中的下标（扣牌位置）
var _pending_gang: Array[int] = [0, 0, 0, 0]

# Claim window state
var pending_claim_seats: Array[int] = []
var submitted_claims: Dictionary = {}
var chankan_mode: bool = false
var chankan_is_kita: bool = false
var chankan_tile_id: int = -1
var chankan_seat: int = -1

# Last round outcome & replay log
var last_round_result: Dictionary = {}
var replay_log: Array[Dictionary] = []

# 可选的轻量 JSONL 牌谱记录器（由游戏场景挂载；headless 测试可为 null）
var recorder = null
var match_seed: int = 0
var round_seed: int = 0
## 本局累计分数变动（含杠分等即时结算）与其中的杠分部分
var hand_deltas: Array[int] = [0, 0, 0, 0]
var gang_deltas: Array[int] = [0, 0, 0, 0]

func _init() -> void:
	shansi = rules.shansi_rules

func get_shansi() -> Dictionary:
	return shansi

func _make_passed() -> Array:
	var arr: Array = []
	for s in range(4):
		var b: Array[bool] = []
		b.resize(34)
		b.fill(false)
		arr.append(b)
	return arr

func start_match(cfg: RulesConfig = null, seed_val: int = 0) -> void:
	rules = cfg if cfg != null else RulesConfig.new()
	shansi = rules.shansi_rules
	player_count = 4
	if seed_val != 0:
		match_seed = seed_val
	else:
		rng.randomize()
		match_seed = int(rng.randi()) & 0x7fffffff
		if match_seed == 0:
			match_seed = 1
	rng.seed = match_seed
	scores.clear()
	scores.resize(player_count)
	scores.fill(rules.starting_points)
	round_wind = 0
	round_index = 0
	dealer_seat = 0
	hand_index = 0
	honba = 0
	riichi_sticks = 0
	replay_log.clear()
	start_round()

## 从单局牌谱的 seed / 庄家 / 起始分数重开一局（用于牌谱重放验证）
func start_replay_round(cfg: RulesConfig, seed_val: int, p_dealer: int, p_scores: Array) -> void:
	rules = cfg if cfg != null else RulesConfig.new()
	shansi = rules.shansi_rules
	player_count = 4
	match_seed = seed_val
	hand_index = 0
	round_wind = 0
	round_index = 0
	dealer_seat = p_dealer
	scores.clear()
	for v in p_scores:
		scores.append(int(v))
	while scores.size() < player_count:
		scores.append(rules.starting_points)
	honba = 0
	riichi_sticks = 0
	replay_log.clear()
	start_round()

func start_round() -> void:
	wall.clear()
	dead_wall.clear()
	dora_count = 0
	total_kans = 0
	kan_owners.clear()
	hands = []
	melds = []
	discards = []
	kitas = []
	is_riichi = []
	is_double_riichi = []
	ippatsu_active = []
	temp_furiten = []
	riichi_furiten = []
	riichi_discard_index = []
	turns_taken = []
	wait_types = []
	tenpai_turn = []
	for _s in range(player_count):
		var h: Array[int] = []
		var ml: Array = []
		var dc: Array = []
		var kt: Array = []
		hands.append(h)
		melds.append(ml)
		discards.append(dc)
		kitas.append(kt)
		is_riichi.append(false)
		is_double_riichi.append(false)
		ippatsu_active.append(false)
		temp_furiten.append(false)
		riichi_furiten.append(false)
		riichi_discard_index.append(-1)
		turns_taken.append(0)
		wait_types.append([])
		tenpai_turn.append(-1)
	passed = _make_passed()
	_pending_gang = [0, 0, 0, 0]
	first_turn_intact = true
	rinshan_pending = false
	drawn_rinshan_ankan = false
	drawn_rinshan_minkan = false
	chankan_mode = false
	chankan_is_kita = false
	chankan_tile_id = -1
	chankan_seat = -1
	forbidden_discard_types.clear()
	pending_claim_seats.clear()
	submitted_claims.clear()
	last_discard_tile_id = -1
	last_discard_seat = -1
	last_round_result = {}
	phase = Phase.IDLE
	hand_deltas = []
	hand_deltas.resize(player_count)
	hand_deltas.fill(0)
	gang_deltas = []
	gang_deltas.resize(player_count)
	gang_deltas.fill(0)

	# 每局独立派生洗牌种子：单局 seed = 本局洗牌种子，可直接独立重放
	round_seed = (match_seed + hand_index * 1000003) & 0x7fffffff
	if round_seed == 0:
		round_seed = 1
	rng.seed = round_seed

	# 洗牌：136 张
	var deck: Array[int] = []
	for i in range(136):
		deck.append(i)
	for i in range(deck.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var tmp := deck[i]
		deck[i] = deck[j]
		deck[j] = tmp

	# 发牌：每人 13 张
	for seat in range(player_count):
		var h: Array[int] = []
		for _k in range(13):
			h.append(deck.pop_back())
		MahjongTile.sort_ids(h)
		hands[seat] = h
	# 牌墙从数组尾部摸牌（与旧版 UI 的余牌计数统一用 wall.size()）
	wall = deck

	var init_hands: Array = []
	for s in range(player_count):
		init_hands.append(hands[s].duplicate())
	replay_log.append({
		"event": "round_start",
		"player_count": player_count,
		"match_mode": rules.match_mode,
		"dealer": dealer_seat,
		"honba": 0,
		"riichi_sticks": 0,
		"wall_remaining": wall.size(),
		"dora_indicators": [],
		"scores": scores.duplicate(),
		"hands": init_hands,
	})

	if recorder != null:
		recorder.begin_hand(round_seed, hand_index, dealer_seat, str(rules.match_mode), scores.duplicate())
		for s in range(player_count):
			recorder.on_deal(s, hands[s])

	turn_seat = dealer_seat
	_draw_for_turn(turn_seat, false)

func seat_wind_of(seat: int) -> int:
	return (seat - dealer_seat + player_count) % player_count

func get_dora_indicators() -> Array[int]:
	return []

func get_ura_dora_indicators() -> Array[int]:
	return []

func get_wall_remaining() -> int:
	return wall.size()

## 黄庄保留张数：6 墩（12 张）+ 每杠多留 1 墩（2 张）
func reserved_tiles() -> int:
	return int(shansi.get("liujuDun", 6)) * 2 + total_kans * int(shansi.get("kanExtraDun", 1)) * 2

func get_visible_counts34(perspective_seat: int = -1) -> Array[int]:
	var c: Array[int] = []
	c.resize(34)
	c.fill(0)
	for s in range(player_count):
		for d in discards[s]:
			c[int(d["tile_id"]) >> 2] += 1
		for m in melds[s]:
			var mt := str(m.get("type", "pon"))
			var add := 3
			if mt == "ankan":
				add = 4
			elif mt == "pon":
				add = 2
			var tiles: Array = m.get("tiles", [])
			if not tiles.is_empty():
				c[int(tiles[0]) >> 2] += add
	if perspective_seat >= 0 and perspective_seat < player_count:
		for tid in hands[perspective_seat]:
			if int(tid) >= 0:
				c[int(tid) >> 2] += 1
	return c

func _draw_for_turn(seat: int, is_rinshan: bool) -> void:
	turn_seat = seat
	forbidden_discard_types.clear()
	if is_rinshan:
		if wall.is_empty():
			_finish_exhaustive_draw()
			return
		drawn_tile_id = wall.pop_back()
		rinshan_pending = true
	else:
		if wall.size() <= reserved_tiles():
			_finish_exhaustive_draw()
			return
		drawn_tile_id = wall.pop_back()
		rinshan_pending = false
		drawn_rinshan_ankan = false
		drawn_rinshan_minkan = false

	var h: Array[int] = hands[seat]
	h.append(drawn_tile_id)
	# 过水不胡：放过的牌整局锁定，摸牌不清除
	phase = Phase.WAIT_SELF_ACTION
	replay_log.append({
		"event": "draw",
		"seat": seat,
		"tile": drawn_tile_id,
		"rinshan": is_rinshan,
		"wall_remaining": wall.size(),
	})
	if recorder != null:
		recorder.on_draw(seat, drawn_tile_id, is_rinshan)

# ---------- 胡牌评估 ----------

func _eval_win(seat: int, t: int, tsumo: bool, chankan: bool, _tile_id: int, ignore_furiten: bool = false) -> Dictionary:
	if not is_riichi[seat]:
		return {"valid": false, "shape_valid": false, "reason": "未报听，不能胡",
			"pattern": "", "base_hus": 0, "hus": 0, "tile_point": 0, "doubled": false}
	# 过水不胡：放过的牌整局不能再胡（点炮、自摸都不行），其他听口不受影响
	if not ignore_furiten and seat < passed.size() and bool(passed[seat][t]):
		return {"valid": false, "shape_valid": false, "reason": "过水不胡：这张牌已放过",
			"pattern": "", "base_hus": 0, "hus": 0, "tile_point": 0, "doubled": false}
	var counts := ShanxiRules.counts34_from_ids(hands[seat])
	if not tsumo:
		counts[t] += 1
	var minfo := ShanxiRules.meld_infos(melds[seat])
	return ShanxiRules.evaluate_hand(
		counts, minfo, t, tsumo,
		tsumo and drawn_rinshan_ankan,
		tsumo and drawn_rinshan_minkan,
		chankan, shansi
	)

func check_win(seat: int, tile_id: int, tsumo: bool, chankan: bool = false) -> Dictionary:
	return _eval_win(seat, tile_id >> 2, tsumo, chankan, tile_id)

func can_tsumo(seat: int) -> bool:
	if drawn_tile_id < 0 or turn_seat != seat or phase != Phase.WAIT_SELF_ACTION:
		return false
	if not is_riichi[seat]:
		return false
	return bool(_eval_win(seat, drawn_tile_id >> 2, true, false, drawn_tile_id)["valid"])

func is_furiten(seat: int) -> bool:
	# 过水不胡期间（存在被锁的牌）
	return bool(temp_furiten[seat])

## 该牌型当前是否因「过水不胡」被锁定不能荣和（只锁同一张牌）
func is_wait_passed(seat: int, tile_type: int) -> bool:
	return seat < passed.size() and tile_type >= 0 and tile_type < passed[seat].size() and bool(passed[seat][tile_type])

static func is_post_discard_furiten(
	hand_after: Array[int],
	meld_count: int,
	seat_discards: Array,
	extra_discard_tid: int = -1,
	riichi_furi: bool = false
) -> bool:
	# 山西扣点没有日麻「振听」，只有靠引擎 passed 标记的「过胡」
	if riichi_furi:
		return true
	return false

func _ron_listeners(kan_seat: int, t: int) -> Array[int]:
	var out: Array[int] = []
	for step in range(1, 4):
		var q := (kan_seat + step) % player_count
		if not is_riichi[q] or (t >= 0 and t < passed[q].size() and bool(passed[q][t])):
			continue
		var ev := _eval_win(q, t, false, false, t * 4)
		if bool(ev["valid"]):
			out.append(q)
	return out

func _same_waits(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	var sa: Array = a.duplicate()
	var sb: Array = b.duplicate()
	sa.sort()
	sb.sort()
	for i in range(sa.size()):
		if int(sa[i]) != int(sb[i]):
			return false
	return true

# ---------- 自家动作 ----------

func get_self_actions(seat: int) -> Dictionary:
	var res := {
		"can_tsumo": false,
		"tsumo_eval": {},
		"can_riichi": false,
		"riichi_discards": [],
		"ankan_types": [],
		"shouminkan_tiles": [],
		"kita_tiles": [],
		"can_kyuushu": false,
		"forbidden_discard_types": [],
	}
	if phase != Phase.WAIT_SELF_ACTION or seat != turn_seat:
		return res

	var h: Array = hands[seat]
	var m_list: Array = melds[seat]

	# 1. 自摸
	if drawn_tile_id != -1 and is_riichi[seat]:
		var ev := _eval_win(seat, drawn_tile_id >> 2, true, false, drawn_tile_id)
		if bool(ev["valid"]):
			res["can_tsumo"] = true
			res["tsumo_eval"] = ev

	# 2. 报听：打出一张后听牌即可宣告。
	# 碰/吃之后 drawn_tile_id == -1（手牌 3n+2，只是没有“摸到的那张”），
	# 同样允许打一张并报听；否则副露后就永远无法报听 / 胡牌。
	if not is_riichi[seat] and h.size() % 3 == 2:
		var counts := ShanxiRules.counts34_from_ids(h)
		var tenpai_tids: Array[int] = []
		var checked_types := {}
		for tid in h:
			var t: int = int(tid) >> 2
			if checked_types.has(t):
				if bool(checked_types[t]):
					tenpai_tids.append(int(tid))
				continue
			counts[t] -= 1
			var waits := ShanxiRules.tenpai_waits(counts, m_list.size(), shansi)
			counts[t] += 1
			var ok := ShanxiRules.can_declare_tenpai(waits, shansi)
			checked_types[t] = ok
			if ok:
				tenpai_tids.append(int(tid))
		if not tenpai_tids.is_empty():
			res["can_riichi"] = true
			res["riichi_discards"] = tenpai_tids

	# 3. 暗杠 / 加杠（报听者听口不能变；未报听者会被包胡的暗杠不列出）
	if m_list.size() < 4 and drawn_tile_id != -1:
		var counts2 := ShanxiRules.counts34_from_ids(h)
		for t in range(34):
			if counts2[t] != 4:
				continue
			if is_riichi[seat]:
				var c2 := counts2.duplicate()
				c2[t] -= 4
				var w := ShanxiRules.tenpai_waits(c2, m_list.size() + 1, shansi)
				if not _same_waits(w, wait_types[seat]):
					continue
				if w.is_empty():
					continue
			res["ankan_types"].append(t)
		for mi in range(m_list.size()):
			var kid := kakan_tile_id(seat, mi)
			if kid >= 0:
				res["shouminkan_tiles"].append(kid)
	return res

func get_legal_discards(seat: int) -> Array[int]:
	var h: Array = hands[seat]
	if is_riichi[seat] and drawn_tile_id != -1:
		return [drawn_tile_id]
	var out: Array[int] = []
	for tid in h:
		out.append(int(tid))
	return out

func do_discard(seat: int, tile_id: int, declare_tenpai: bool = false) -> bool:
	if phase != Phase.WAIT_SELF_ACTION or seat != turn_seat:
		return false
	var h: Array = hands[seat]
	# 报听后只能摸切
	if is_riichi[seat] and drawn_tile_id >= 0 and tile_id != drawn_tile_id:
		tile_id = drawn_tile_id
	var idx := h.find(tile_id)
	if idx == -1:
		return false

	var was_tsumogiri := (tile_id == drawn_tile_id)
	h.remove_at(idx)
	MahjongTile.sort_ids(h)
	drawn_tile_id = -1

	var declared := false
	if declare_tenpai and not is_riichi[seat]:
		var counts := ShanxiRules.counts34_from_ids(h)
		var waits := ShanxiRules.tenpai_waits(counts, melds[seat].size(), shansi)
		# 报听要求：至少有一个听口牌点 >= 6
		if ShanxiRules.can_declare_tenpai(waits, shansi):
			is_riichi[seat] = true
			wait_types[seat] = waits
			tenpai_turn[seat] = discards[seat].size()
			riichi_discard_index[seat] = discards[seat].size()
			declared = true

	discards[seat].append({
		"tile_id": tile_id,
		"is_riichi_tile": declared,
		"is_tsumogiri": was_tsumogiri,
		"called": false,
	})
	turns_taken[seat] += 1
	last_discard_tile_id = tile_id
	last_discard_seat = seat
	drawn_rinshan_ankan = false
	drawn_rinshan_minkan = false

	replay_log.append({
		"event": "discard", "seat": seat, "tile": tile_id,
		"riichi": declared, "tsumogiri": was_tsumogiri,
		"scores": scores.duplicate(),
		"passed": passed.duplicate(true),
	})
	if recorder != null:
		recorder.on_discard(seat, tile_id, was_tsumogiri)
		if declared:
			recorder.on_riichi(seat, tile_id)

	# 打开鸣牌/荣和窗口
	_open_claim_window(seat, tile_id, false, false)
	return true

func do_tsumo(seat: int) -> bool:
	if phase != Phase.WAIT_SELF_ACTION or seat != turn_seat or drawn_tile_id == -1:
		return false
	if not is_riichi[seat]:
		return false
	var ev := _eval_win(seat, drawn_tile_id >> 2, true, false, drawn_tile_id)
	if not bool(ev["valid"]):
		return false
	_settle_win(seat, seat, true, ev, drawn_tile_id, false, false)
	return true

func do_ankan(seat: int, tile_type: int) -> bool:
	if phase != Phase.WAIT_SELF_ACTION or seat != turn_seat:
		return false
	if melds[seat].size() >= 4:
		return false
	var h: Array = hands[seat]
	var counts := ShanxiRules.counts34_from_ids(h)
	if counts[tile_type] != 4:
		return false
	if is_riichi[seat]:
		var c2 := counts.duplicate()
		c2[tile_type] -= 4
		var w := ShanxiRules.tenpai_waits(c2, melds[seat].size() + 1, shansi)
		if not _same_waits(w, wait_types[seat]):
			return false
		if w.is_empty():
			return false

	var kan_tiles: Array[int] = []
	var need := 4
	for i in range(h.size() - 1, -1, -1):
		if int(h[i]) >> 2 == tile_type and need > 0:
			kan_tiles.append(int(h[i]))
			h.remove_at(i)
			need -= 1
	MahjongTile.sort_ids(h)
	kan_tiles.sort()
	melds[seat].append({"type": "ankan", "tiles": kan_tiles, "called_tile": -1, "from_seat": seat})
	total_kans += 1
	kan_owners[seat] = int(kan_owners.get(seat, 0)) + 1
	_pay_gang(seat, tile_type, true)
	replay_log.append({
		"event": "kan", "seat": seat, "kan_kind": "ankan",
		"tiles": kan_tiles.duplicate(), "total_kans": total_kans, "scores": scores.duplicate(),
	})
	if recorder != null:
		recorder.on_kan(seat, int(kan_tiles[0]), "ankan")
	turn_seat = seat
	drawn_tile_id = -1
	_draw_for_turn(seat, true)
	return true

func kakan_tile_id(seat: int, meld_index: int) -> int:
	var pl_melds: Array = melds[seat]
	if meld_index < 0 or meld_index >= pl_melds.size():
		return -1
	var m: Dictionary = pl_melds[meld_index]
	if str(m.get("type", "")) != "pon":
		return -1
	var tiles: Array = m.get("tiles", [])
	if tiles.is_empty():
		return -1
	var t: int = int(tiles[0]) >> 2
	var h: Array = hands[seat]
	if is_riichi[seat]:
		var counts := ShanxiRules.counts34_from_ids(h)
		counts[t] -= 1
		var w := ShanxiRules.tenpai_waits(counts, pl_melds.size(), shansi)
		if not _same_waits(w, wait_types[seat]):
			return -1
	for tid in h:
		if int(tid) >> 2 == t:
			return int(tid)
	return -1

func do_shouminkan(seat: int, tile_id: int) -> bool:
	if phase != Phase.WAIT_SELF_ACTION or seat != turn_seat:
		return false
	var pl_melds: Array = melds[seat]
	var target_idx := -1
	var t: int = tile_id >> 2
	for i in range(pl_melds.size()):
		var m: Dictionary = pl_melds[i]
		if str(m.get("type", "")) == "pon":
			var tiles: Array = m.get("tiles", [])
			if not tiles.is_empty() and (int(tiles[0]) >> 2) == t:
				target_idx = i
				break
	if target_idx < 0:
		return false
	var kid := kakan_tile_id(seat, target_idx)
	if kid < 0:
		return false
	# 抢杠：听口者要这张且 ≥6 点 → 按点炮结算（截胡逆时针最近优先）
	if ShanxiRules.tile_point(t) >= int(shansi.get("minChankanPoint", 6)):
		var ls := _ron_listeners(seat, t)
		if not ls.is_empty():
			var ev := _eval_win(ls[0], t, false, true, kid)
			if bool(ev["valid"]):
				_settle_win(ls[0], seat, false, ev, kid, true, false)
				return true

	var h: Array = hands[seat]
	var idx := h.find(kid)
	if idx == -1:
		return false
	h.remove_at(idx)
	var target_meld: Dictionary = pl_melds[target_idx]
	target_meld["type"] = "shouminkan"
	var mt: Array = target_meld["tiles"]
	mt.append(kid)
	total_kans += 1
	kan_owners[seat] = int(kan_owners.get(seat, 0)) + 1
	_pay_gang(seat, t, false)
	replay_log.append({
		"event": "kan", "seat": seat, "kan_kind": "kakan",
		"tiles": mt.duplicate(), "total_kans": total_kans, "scores": scores.duplicate(),
	})
	if recorder != null:
		recorder.on_kan(seat, kid, "kakan")
	turn_seat = seat
	drawn_tile_id = -1
	_draw_for_turn(seat, true)
	return true

func do_kita(_seat: int, _tile_id: int) -> bool:
	return false

func do_kyuushu_draw(_seat: int) -> bool:
	return false

# ---------- 杠分 / 结算 ----------

func _change_score(seat: int, delta: int, is_gang: bool = false) -> void:
	if delta == 0:
		return
	scores[seat] += delta
	if seat < hand_deltas.size():
		hand_deltas[seat] += delta
	if is_gang and seat < gang_deltas.size():
		gang_deltas[seat] += delta

func _pay_gang(p: int, t: int, is_ankan: bool, from_seat: int = -1) -> void:
	if from_seat >= 0:
		# 点杠：杠的牌点 ×1；放杠者未报听 -> 包杠（付三家），已报听 -> 三家各付
		var point := ShanxiRules.tile_point(t)
		if bool(shansi.get("gangBaoKang", true)) and not is_riichi[from_seat]:
			_change_score(from_seat, -point * 3, true)
			_change_score(p, point * 3, true)
		else:
			for q in range(player_count):
				if q == p:
					continue
				_change_score(q, -point, true)
				_change_score(p, point, true)
		return
	var hus := ShanxiRules.gang_hus(t, is_ankan)
	if hus <= 0:
		return
	if bool(shansi.get("gangFollowWin", false)):
		_pending_gang[p] += hus
		return
	for q in range(player_count):
		if q == p:
			continue
		_change_score(q, -hus, true)
		_change_score(p, hus, true)

func _add_compat_fields(ev: Dictionary, total_points: int) -> Dictionary:
	var out := ev.duplicate(true)
	var hus := int(ev.get("hus", 0))
	out["han"] = hus
	out["fu"] = 0
	out["yakuman_mult"] = 0
	out["yaku"] = []
	out["limit_key"] = ""
	out["base_points"] = hus
	out["ron_points"] = hus
	out["tsumo_dealer"] = hus
	out["tsumo_non_dealer"] = hus
	out["total_win_points"] = total_points
	return out

func _settle_win(winner: int, from_player: int, tsumo: bool, ev: Dictionary, win_tile: int, chankan: bool, gang_bao: bool) -> void:
	var hus := int(ev.get("hus", 0))
	var deltas: Array[int] = [0, 0, 0, 0]
	var bao_pai := false
	if tsumo:
		for p in range(player_count):
			if p == winner:
				continue
			deltas[p] -= hus
			deltas[winner] += hus
	else:
		# 一包三：赢家已报听、放铳者未报听 → 放铳者替三家付（×3）
		bao_pai = bool(shansi.get("baoPai", true)) and is_riichi[winner] and not is_riichi[from_player]
		var pay: int = hus * 3 if bao_pai else hus
		deltas[from_player] -= pay
		deltas[winner] += pay
	# 先结算胡牌分，再处理可选的“杠随胡走”挂起杠分（默认即时结算已记在 hand_deltas）
	for p in range(player_count):
		_change_score(p, deltas[p], false)
	if bool(shansi.get("gangFollowWin", false)):
		for g in range(player_count):
			var ghus := _pending_gang[g]
			if ghus <= 0:
				continue
			for q in range(player_count):
				if q == g:
					continue
				_change_score(q, -ghus, true)
				_change_score(g, ghus, true)
	_pending_gang = [0, 0, 0, 0]
	var total := deltas[winner]

	var win_hand: Array = hands[winner].duplicate()
	if not tsumo:
		win_hand.append(win_tile)
		var sorted_wh: Array[int] = []
		for tid in win_hand:
			sorted_wh.append(int(tid))
		MahjongTile.sort_ids(sorted_wh)
		win_hand = sorted_wh

	var compat_eval := _add_compat_fields(ev, total)
	compat_eval["bao_pai"] = bao_pai
	compat_eval["chankan"] = chankan
	compat_eval["gang_bao"] = gang_bao
	compat_eval["tsumo"] = tsumo

	last_round_result = {
		"type": "tsumo" if tsumo else "ron",
		"winners": [{
			"seat": winner,
			"eval": compat_eval,
			"hand": win_hand,
			"melds": melds[winner].duplicate(true),
			"kitas": [],
			"win_tile": win_tile,
			"is_riichi": is_riichi[winner],
		}],
		"loser_seat": -1 if tsumo else from_player,
		"deltas": hand_deltas.duplicate(),
		"win_deltas": deltas.duplicate(),
		"gang_deltas": gang_deltas.duplicate(),
		"dealer_repeats": false,
		"dora_indicators": [],
		"ura_dora_indicators": [],
		# 山西扣点结算明细
		"shansi": true,
		"winner": winner,
		"from_player": from_player,
		"tsumo": tsumo,
		"pattern": str(ev.get("pattern", "")),
		"hus": hus,
		"base_hus": int(ev.get("base_hus", hus)),
		"tile_point": int(ev.get("tile_point", 0)),
		"doubled": bool(ev.get("doubled", false)),
		"bao_pai": bao_pai,
		"chankan": chankan,
		"gang_bao": gang_bao,
		"total": total,
		"reason": "",
	}
	phase = Phase.ROUND_OVER
	replay_log.append({
		"event": "tsumo" if tsumo else "ron",
		"seat": winner,
		"winners": [winner],
		"loser": from_player,
		"deltas": hand_deltas.duplicate(),
		"scores": scores.duplicate(),
		"result": last_round_result.duplicate(true),
	})
	if recorder != null:
		recorder.on_hora(winner, win_tile, from_player, tsumo, win_hand, chankan)
		recorder.end_hand(last_round_result, scores)

# ---------- 鸣牌 / 荣和 ----------

func _open_claim_window(source_seat: int, tile_id: int, is_chankan: bool, is_kita: bool = false) -> void:
	chankan_mode = is_chankan
	chankan_is_kita = is_chankan and is_kita
	chankan_tile_id = tile_id if is_chankan else -1
	chankan_seat = source_seat if is_chankan else -1
	pending_claim_seats.clear()
	submitted_claims.clear()

	for offset in range(1, player_count):
		var s: int = (source_seat + offset) % player_count
		var opts := _compute_claim_options(s, source_seat, tile_id)
		if bool(opts["has_any"]):
			pending_claim_seats.append(s)

	if pending_claim_seats.is_empty():
		_resolve_no_claims(source_seat)
	else:
		phase = Phase.WAIT_CLAIMS

func get_claim_options(seat: int) -> Dictionary:
	var empty := {"has_any": false, "can_ron": false, "ron_eval": {}, "can_pon": false,
		"pon_tiles": [], "pon_combos": [], "can_daiminkan": false, "daiminkan_tiles": [], "chi_combos": []}
	if phase != Phase.WAIT_CLAIMS or not (seat in pending_claim_seats):
		return empty
	return _compute_claim_options(seat, last_discard_seat, last_discard_tile_id)

func _compute_claim_options(seat: int, _source_seat: int, tile_id: int) -> Dictionary:
	var opts := {
		"has_any": false,
		"can_ron": false,
		"ron_eval": {},
		"can_pon": false,
		"pon_tiles": [],
		"pon_combos": [],
		"can_daiminkan": false,
		"daiminkan_tiles": [],
		"chi_combos": [],
	}
	var h: Array = hands[seat]
	var t: int = tile_id >> 2

	# 1. 荣和：必须已报听且这张牌未处于「过水不胡」锁定
	if is_riichi[seat] and not (seat < passed.size() and bool(passed[seat][t])):
		var ev := _eval_win(seat, t, false, false, tile_id)
		if bool(ev["valid"]):
			opts["can_ron"] = true
			opts["ron_eval"] = _add_compat_fields(ev, int(ev.get("hus", 0)))
			opts["has_any"] = true

	if melds[seat].size() >= 4:
		return opts

	var same_tiles: Array[int] = []
	for hid in h:
		if (int(hid) >> 2) == t:
			same_tiles.append(int(hid))
	# 报听后：不能碰，可以杠，但不能影响听口（明杠也遵循）
	if is_riichi[seat]:
		if same_tiles.size() == 3:
			var c2 := ShanxiRules.counts34_from_ids(h)
			c2[t] -= 3
			var w2 := ShanxiRules.tenpai_waits(c2, melds[seat].size() + 1, shansi)
			if not w2.is_empty() and _same_waits(w2, wait_types[seat]):
				opts["can_daiminkan"] = true
				opts["daiminkan_tiles"] = same_tiles.duplicate()
				opts["has_any"] = true
		return opts
	if same_tiles.size() >= 2:
		var combos: Array = [[same_tiles[0], same_tiles[1]]]
		opts["can_pon"] = true
		opts["pon_combos"] = combos
		opts["pon_tiles"] = combos[0]
		opts["has_any"] = true
	if same_tiles.size() == 3:
		opts["can_daiminkan"] = true
		opts["daiminkan_tiles"] = same_tiles.duplicate()
		opts["has_any"] = true
		# 风牌/字牌可以杠时不能碰（不显示碰按钮）
		if t >= 27:
			opts["can_pon"] = false
			opts["pon_tiles"] = []
			opts["pon_combos"] = []
	return opts

func get_claim_priority(seat: int) -> int:
	if phase != Phase.WAIT_CLAIMS or not (seat in pending_claim_seats) or submitted_claims.has(seat):
		return 0
	var o := _compute_claim_options(seat, last_discard_seat, last_discard_tile_id)
	if bool(o.get("can_ron", false)):
		return 3
	if bool(o.get("can_daiminkan", false)):
		return 2
	if bool(o.get("can_pon", false)):
		return 1
	return 0

## 胡 > 杠 > 碰：低优先级玩家在高优先级玩家表态前按钮不可用
func is_claim_blocked(seat: int) -> bool:
	if phase != Phase.WAIT_CLAIMS or not (seat in pending_claim_seats) or submitted_claims.has(seat):
		return false
	var my := get_claim_priority(seat)
	for q in pending_claim_seats:
		if q == seat or submitted_claims.has(q):
			continue
		if get_claim_priority(q) > my:
			return true
	return false

func _submitted_claim_max_priority() -> int:
	var mx := 0
	for q in submitted_claims:
		var ct := str(submitted_claims[q].get("type", "skip"))
		if ct == "ron":
			mx = maxi(mx, 3)
		elif ct == "daiminkan" or ct == "minkan":
			mx = maxi(mx, 2)
		elif ct == "pon":
			mx = maxi(mx, 1)
	return mx

func _unsubmitted_claim_max_priority() -> int:
	var mx := 0
	for q in pending_claim_seats:
		if submitted_claims.has(q):
			continue
		mx = maxi(mx, get_claim_priority(q))
	return mx

func submit_claim(seat: int, claim: Dictionary) -> bool:
	if phase != Phase.WAIT_CLAIMS or not (seat in pending_claim_seats):
		return false
	if submitted_claims.has(seat):
		return false
	if is_claim_blocked(seat):
		return false
	submitted_claims[seat] = claim
	var ctype := str(claim.get("type", "skip"))
	if ctype == "skip" and recorder != null:
		recorder.on_skip(seat)
	# 过水不胡：能炮胡却放过 → 只锁放过的这一张牌，整局有效（点炮、自摸均不可）
	if ctype != "ron":
		var t := last_discard_tile_id >> 2
		var ev := _eval_win(seat, t, false, false, last_discard_tile_id, true)
		if bool(ev["valid"]) and is_riichi[seat] and bool(shansi.get("passRonLock", true)):
			if seat < passed.size():
				passed[seat][t] = true
			temp_furiten[seat] = true
	if submitted_claims.size() == pending_claim_seats.size() or _submitted_claim_max_priority() > _unsubmitted_claim_max_priority():
		_resolve_claims()
	return true

func _resolve_claims() -> void:
	var src_seat := last_discard_seat
	var tid := last_discard_tile_id

	# 优先级 1：荣和（截胡：逆时针离出牌人最近者优先，一炮单响）
	for offset in range(1, player_count):
		var s: int = (src_seat + offset) % player_count
		if submitted_claims.has(s) and str(submitted_claims[s].get("type", "")) == "ron":
			var ev := _eval_win(s, tid >> 2, false, false, tid)
			if bool(ev["valid"]):
				_settle_win(s, src_seat, false, ev, tid, false, false)
				return

	# 优先级 2：杠（点杠）优先于碰，同类按逆时针最近者
	for offset in range(1, player_count):
		var s: int = (src_seat + offset) % player_count
		if not submitted_claims.has(s):
			continue
		var ctype := str(submitted_claims[s].get("type", "skip"))
		if ctype == "daiminkan" or ctype == "minkan":
			_execute_open_meld(s, src_seat, tid, MELD_MINKAN)
			return
	# 优先级 3：碰
	for offset in range(1, player_count):
		var s: int = (src_seat + offset) % player_count
		if not submitted_claims.has(s):
			continue
		if str(submitted_claims[s].get("type", "")) == "pon":
			_execute_open_meld(s, src_seat, tid, MELD_PON)
			return

	_resolve_no_claims(src_seat)

func _resolve_no_claims(source_seat: int) -> void:
	var next_seat := (source_seat + 1) % player_count
	_draw_for_turn(next_seat, false)

func _execute_open_meld(seat: int, from_seat: int, called_tid: int, mtype: String) -> void:
	var h: Array = hands[seat]
	var meld_tiles: Array[int] = [called_tid]
	var need: int = 2 if mtype == MELD_PON else 3
	var t := called_tid >> 2
	for i in range(h.size() - 1, -1, -1):
		if (int(h[i]) >> 2) == t and need > 0:
			meld_tiles.append(int(h[i]))
			h.remove_at(i)
			need -= 1
	MahjongTile.sort_ids(meld_tiles)
	if not discards[from_seat].is_empty():
		discards[from_seat][-1]["called"] = true

	melds[seat].append({
		"type": mtype,
		"tiles": meld_tiles,
		"called_tile": called_tid,
		"from_seat": from_seat,
	})
	replay_log.append({
		"event": mtype, "seat": seat, "from": from_seat,
		"called_tile": called_tid, "tiles": meld_tiles.duplicate(),
		"scores": scores.duplicate(),
	})
	if recorder != null:
		if mtype == MELD_PON:
			recorder.on_pon(seat, called_tid, from_seat)
		elif mtype == MELD_MINKAN:
			recorder.on_kan(seat, called_tid, "minkan", from_seat)
	turn_seat = seat
	drawn_tile_id = -1
	if mtype == MELD_MINKAN:
		total_kans += 1
		kan_owners[seat] = int(kan_owners.get(seat, 0)) + 1
		_pay_gang(seat, t, false, from_seat)
		# 明杠杠分在写日志后结算：把日志里的 scores 快照更新为结算后的值，保证回放重建分数一致
		if not replay_log.is_empty():
			(replay_log[replay_log.size() - 1] as Dictionary)["scores"] = scores.duplicate()
		_draw_for_turn(seat, true)
	else:
		phase = Phase.WAIT_SELF_ACTION

# ---------- 黄庄 ----------

func _finish_exhaustive_draw() -> void:
	var tenpai: Array[bool] = [false, false, false, false]
	var revealed: Array = []
	for s in range(player_count):
		var tp := is_riichi[s]
		if not tp:
			var counts := ShanxiRules.counts34_from_ids(hands[s])
			if not ShanxiRules.tenpai_waits(counts, melds[s].size(), shansi).is_empty():
				tp = true
		tenpai[s] = tp
		if tp and is_riichi[s]:
			var sh: Array[int] = []
			for tid in hands[s]:
				sh.append(int(tid))
			MahjongTile.sort_ids(sh)
			revealed.append({
				"seat": s,
				"hand": sh,
				"melds": melds[s].duplicate(true),
				"kitas": [],
				"waits": wait_types[s].duplicate(),
			})
	var deltas: Array[int] = [0, 0, 0, 0]
	last_round_result = {
		"type": "draw",
		"draw_reason_key": "res_draw",
		"tenpai": tenpai,
		"revealed_hands": revealed,
		"deltas": hand_deltas.duplicate(),
		"win_deltas": deltas,
		"gang_deltas": gang_deltas.duplicate(),
		"dealer_repeats": false,
		"dora_indicators": [],
		"ura_dora_indicators": [],
		"shansi": true,
		"hus": 0,
		"pattern": "",
		"total": 0,
		"reason": "黄庄",
	}
	_pending_gang = [0, 0, 0, 0]
	phase = Phase.ROUND_OVER
	replay_log.append({
		"event": "round_draw", "tenpai": tenpai, "deltas": hand_deltas.duplicate(),
		"scores": scores.duplicate(), "result": last_round_result.duplicate(true),
	})
	if recorder != null:
		recorder.on_ryuukyoku(tenpai)
		recorder.end_hand(last_round_result, scores)

func advance_next_round() -> bool:
	if phase != Phase.ROUND_OVER:
		return false
	# 一局战 / 快速模式：一局结束比赛
	if rules.match_mode in ["single", "4p_single", "3p_single", "4p_single_round"]:
		phase = Phase.MATCH_OVER
		return false
	# 扣点轮庄：庄家胡牌或黄庄继续连庄；闲家胡牌则庄家下家坐庄。
	# 连庄只加打一局，不换庄、不推进一圈；只有换庄才会推进一圈计数。
	var rtype := str(last_round_result.get("type", ""))
	var renchan := true
	if rtype == "tsumo" or rtype == "ron":
		var winner := int(last_round_result.get("winner", dealer_seat))
		renchan = (winner == dealer_seat)
	honba = 0
	riichi_sticks = 0
	hand_index += 1
	if renchan:
		start_round()
		return true
	dealer_seat = (dealer_seat + 1) % player_count
	round_index += 1
	if round_index >= rules.max_rounds_in_wind():
		round_index = 0
		round_wind += 1
		if round_wind > rules.max_round_wind():
			phase = Phase.MATCH_OVER
			return false
	start_round()
	return true

func get_final_standings() -> Array[Dictionary]:
	var arr: Array[Dictionary] = []
	for s in range(player_count):
		arr.append({"seat": s, "score": scores[s]})
	arr.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a["score"] != b["score"]:
			return a["score"] > b["score"]
		return a["seat"] < b["seat"]
	)
	return arr
## ============================================================
## P2b：状态快照 / 回滚（用于搜索前瞻；不影响正常对局流程）
## 保存全部会在一局内变化的字段（深拷贝），restore 后引擎与快照时刻逐字段一致（含 rng、replay_log）。
## ============================================================
func snapshot() -> Dictionary:
	return {
		"rng_state": int(rng.state),
		"scores": scores.duplicate(),
		"round_wind": round_wind, "round_index": round_index, "dealer_seat": dealer_seat,
		"honba": honba, "riichi_sticks": riichi_sticks, "hand_index": hand_index,
		"phase": int(phase),
		"wall": wall.duplicate(), "dead_wall": dead_wall.duplicate(),
		"dora_count": dora_count, "total_kans": total_kans, "kan_owners": kan_owners.duplicate(true),
		"hands": hands.duplicate(true), "melds": melds.duplicate(true), "discards": discards.duplicate(true),
		"kitas": kitas.duplicate(true),
		"is_riichi": is_riichi.duplicate(), "is_double_riichi": is_double_riichi.duplicate(),
		"ippatsu_active": ippatsu_active.duplicate(), "temp_furiten": temp_furiten.duplicate(),
		"riichi_furiten": riichi_furiten.duplicate(), "riichi_discard_index": riichi_discard_index.duplicate(),
		"turn_seat": turn_seat, "drawn_tile_id": drawn_tile_id,
		"drawn_rinshan_ankan": drawn_rinshan_ankan, "drawn_rinshan_minkan": drawn_rinshan_minkan,
		"last_discard_tile_id": last_discard_tile_id, "last_discard_seat": last_discard_seat,
		"rinshan_pending": rinshan_pending, "first_turn_intact": first_turn_intact,
		"turns_taken": turns_taken.duplicate(), "forbidden_discard_types": forbidden_discard_types.duplicate(),
		"passed": passed.duplicate(true), "wait_types": wait_types.duplicate(true),
		"tenpai_turn": tenpai_turn.duplicate(), "_pending_gang": _pending_gang.duplicate(),
		"pending_claim_seats": pending_claim_seats.duplicate(), "submitted_claims": submitted_claims.duplicate(true),
		"chankan_mode": chankan_mode, "chankan_is_kita": chankan_is_kita,
		"chankan_tile_id": chankan_tile_id, "chankan_seat": chankan_seat,
		"last_round_result": last_round_result.duplicate(true),
		"replay_log": replay_log.duplicate(true),
		"hand_deltas": hand_deltas.duplicate(), "gang_deltas": gang_deltas.duplicate(),
	}

func restore(snap: Dictionary) -> void:
	rng.state = int(snap["rng_state"])
	scores.assign(snap["scores"])
	round_wind = int(snap["round_wind"]); round_index = int(snap["round_index"]); dealer_seat = int(snap["dealer_seat"])
	honba = int(snap["honba"]); riichi_sticks = int(snap["riichi_sticks"]); hand_index = int(snap["hand_index"])
	phase = int(snap["phase"]) as Phase
	wall.clear(); wall.assign(snap["wall"])
	dead_wall.clear(); dead_wall.assign(snap["dead_wall"])
	dora_count = int(snap["dora_count"]); total_kans = int(snap["total_kans"]); kan_owners = (snap["kan_owners"] as Dictionary).duplicate(true)
	hands = (snap["hands"] as Array).duplicate(true)
	melds = (snap["melds"] as Array).duplicate(true)
	discards = (snap["discards"] as Array).duplicate(true)
	kitas = (snap["kitas"] as Array).duplicate(true)
	is_riichi.assign(snap["is_riichi"]); is_double_riichi.assign(snap["is_double_riichi"])
	ippatsu_active.assign(snap["ippatsu_active"]); temp_furiten.assign(snap["temp_furiten"])
	riichi_furiten.assign(snap["riichi_furiten"]); riichi_discard_index.assign(snap["riichi_discard_index"])
	turn_seat = int(snap["turn_seat"]); drawn_tile_id = int(snap["drawn_tile_id"])
	drawn_rinshan_ankan = bool(snap["drawn_rinshan_ankan"]); drawn_rinshan_minkan = bool(snap["drawn_rinshan_minkan"])
	last_discard_tile_id = int(snap["last_discard_tile_id"]); last_discard_seat = int(snap["last_discard_seat"])
	rinshan_pending = bool(snap["rinshan_pending"]); first_turn_intact = bool(snap["first_turn_intact"])
	turns_taken.assign(snap["turns_taken"])
	forbidden_discard_types.clear(); forbidden_discard_types.assign(snap["forbidden_discard_types"])
	passed = (snap["passed"] as Array).duplicate(true)
	wait_types = (snap["wait_types"] as Array).duplicate(true)
	tenpai_turn.assign(snap["tenpai_turn"]); _pending_gang.assign(snap["_pending_gang"])
	pending_claim_seats.clear(); pending_claim_seats.assign(snap["pending_claim_seats"])
	submitted_claims = (snap["submitted_claims"] as Dictionary).duplicate(true)
	chankan_mode = bool(snap["chankan_mode"]); chankan_is_kita = bool(snap["chankan_is_kita"])
	chankan_tile_id = int(snap["chankan_tile_id"]); chankan_seat = int(snap["chankan_seat"])
	last_round_result = (snap["last_round_result"] as Dictionary).duplicate(true)
	replay_log = (snap["replay_log"] as Array).duplicate(true)
	hand_deltas.assign(snap["hand_deltas"]); gang_deltas.assign(snap["gang_deltas"])
