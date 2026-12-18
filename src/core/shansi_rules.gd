class_name ShanxiRules
extends RefCounted
## 山西扣点（朔州版）规则内核：牌点、向听、胡牌分解、番型、胡牌计分、杠分。
## 移植自 shansi_koudian_ai/shansi_rules.ts，纯逻辑，不依赖场景树。

const ENGINE_VERSION := "shansi-koudian-v5.0.0"
const RULE_VARIANT := "shuozhou"

const MELD_PON := "pon"
const MELD_MINKAN := "daiminkan"
const MELD_ANKAN := "ankan"
const MELD_KAKAN := "shouminkan"

static var _suit_cache: Dictionary = {}

static func default_rules() -> Dictionary:
	return {
		"patternMode": "koudian",    # koudian / pointOnly
		"minRonPoint": 6,            # 点炮/抢杠：需 >=6 点
		"minTsumoPoint": 3,          # 自摸：需 >=3 点（十三幺 1 点可自摸）
		"minChankanPoint": 6,        # 抢杠按点炮门槛
		"minDeclarePoint": 6,        # 报听要求至少有一个 >=6 点的听口
		"tsumoDouble": true,
		"baoPai": true,              # 点炮者未报听 -> 包胡（付三家）
		"gangBaoKang": true,         # 点杠放杠者未报听 -> 包杠（付三家）
		"passRonLock": true,         # 过水不胡：放过的牌整局锁死（点炮/自摸均不可），其他听口正常
		"liujuDun": 0,
		"kanExtraDun": 0,
		"allowKokushi": true,
		"allowChi": false,
		# 玩法选项（多选，默认全开）
		"patSevenPairs": true,       # 七对
		"patDragon": true,           # 一条龙
		"patFlush": true,            # 清一色（不含风牌）
		"patKokushi": true,          # 十三幺
		"patLuxurySeven": true,      # 豪华七对
		"patWindFlush": true,        # 风一色
		"patFlushDragon": true,      # 清一色一条龙
	}

# ---------- 牌 ----------

static func is_honor(t: int) -> bool:
	return t >= 27

static func is_yaochu(t: int) -> bool:
	if t >= 27:
		return true
	var r: int = t % 9
	return r == 0 or r == 8

## 牌点：万筒索 1-9，风字 10
static func tile_point(t: int) -> int:
	return 10 if t >= 27 else (t % 9) + 1

static func tile_name(t: int) -> String:
	if t < 9:
		return "%d万" % (t + 1)
	if t < 18:
		return "%d筒" % (t - 8)
	if t < 27:
		return "%d索" % (t - 17)
	return ["东", "南", "西", "北", "中", "发", "白"][t - 27]

static func tile_type(id: int) -> int:
	return id >> 2

static func counts34_from_ids(ids: Array) -> Array[int]:
	var c: Array[int] = []
	c.resize(34)
	c.fill(0)
	for tid in ids:
		if int(tid) >= 0:
			c[int(tid) >> 2] += 1
	return c

static func sum_counts(c: Array) -> int:
	var n := 0
	for i in range(34):
		n += int(c[i])
	return n

## 把引擎里的副露（{"type": "pon"/"ankan"/"daiminkan"/"shouminkan", "tiles": [...]}）
## 转换成规则层使用的 {"kind": "...", "start": type, "from": seat}
static func meld_infos(melds: Array) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for m in melds:
		var mt := str(m.get("type", "pon"))
		var kind := mt
		if mt == "minkan":
			kind = MELD_MINKAN
		elif mt == "kakan":
			kind = MELD_KAKAN
		var tiles: Array = m.get("tiles", [])
		var start := 0
		if not tiles.is_empty():
			start = int(tiles[0]) >> 2
		out.append({"kind": kind, "start": start, "from": int(m.get("from_seat", 0))})
	return out

# ---------- 向听（标准型 + 七对，可选十三幺） ----------

static func _suit_mt(c: Array, offset: int) -> Array:
	var key := 0
	for i in range(9):
		key = key * 5 + int(c[offset + i])
	if _suit_cache.has(key):
		return _suit_cache[key]

	var arr: Array[int] = []
	for i in range(9):
		arr.append(int(c[offset + i]))
	var best_t: Array[int] = [-1, -1, -1, -1, -1]
	_suit_dfs(arr, 0, 0, 0, best_t)

	var out: Array = []
	for m in range(4, -1, -1):
		if best_t[m] < 0:
			continue
		var dominated := false
		for prev in out:
			if int(prev[0]) >= m and (int(prev[0]) + int(prev[1])) >= (m + best_t[m]) \
					and (2 * int(prev[0]) + int(prev[1])) >= (2 * m + best_t[m]):
				dominated = true
				break
		if not dominated:
			out.append([m, best_t[m]])
	if out.is_empty():
		out.append([0, 0])
	_suit_cache[key] = out
	return out

static func _suit_dfs(arr: Array[int], idx_in: int, m: int, t: int, best_t: Array[int]) -> void:
	var idx := idx_in
	while idx < 9 and arr[idx] == 0:
		idx += 1
	if idx >= 9:
		if t > best_t[m]:
			best_t[m] = t
		return
	if arr[idx] >= 3:
		arr[idx] -= 3
		_suit_dfs(arr, idx, m + 1, t, best_t)
		arr[idx] += 3
	if idx <= 6 and arr[idx + 1] > 0 and arr[idx + 2] > 0:
		arr[idx] -= 1
		arr[idx + 1] -= 1
		arr[idx + 2] -= 1
		_suit_dfs(arr, idx, m + 1, t, best_t)
		arr[idx] += 1
		arr[idx + 1] += 1
		arr[idx + 2] += 1
	if m + t < 4:
		if arr[idx] >= 2:
			arr[idx] -= 2
			_suit_dfs(arr, idx, m, t + 1, best_t)
			arr[idx] += 2
		if idx <= 7 and arr[idx + 1] > 0:
			arr[idx] -= 1
			arr[idx + 1] -= 1
			_suit_dfs(arr, idx, m, t + 1, best_t)
			arr[idx] += 1
			arr[idx + 1] += 1
		if idx <= 6 and arr[idx + 2] > 0:
			arr[idx] -= 1
			arr[idx + 2] -= 1
			_suit_dfs(arr, idx, m, t + 1, best_t)
			arr[idx] += 1
			arr[idx + 2] += 1
	var saved: int = arr[idx]
	arr[idx] = 0
	_suit_dfs(arr, idx + 1, m, t, best_t)
	arr[idx] = saved

static func _eval_no_fixed_pair(c: Array, meld_count: int, has_pair: int) -> int:
	var h_m := meld_count
	var h_t := 0
	for t in range(27, 34):
		if int(c[t]) >= 3:
			h_m += 1
		elif int(c[t]) == 2:
			h_t += 1
	var s0: Array = _suit_mt(c, 0)
	var s1: Array = _suit_mt(c, 9)
	var s2: Array = _suit_mt(c, 18)
	var best := 8
	for a in s0:
		for b in s1:
			var m01: int = h_m + int(a[0]) + int(b[0])
			var t01: int = h_t + int(a[1]) + int(b[1])
			for k in s2:
				var mm: int = m01 + int(k[0])
				var ta: int = mini(t01 + int(k[1]), 4 - mm)
				var sh: int = 8 - 2 * mm - ta - has_pair
				if sh < best:
					best = sh
	return best

static func chiitoi_shanten(c: Array) -> int:
	var pairs := 0
	var kinds := 0
	for t in range(34):
		if int(c[t]) >= 2:
			pairs += 1
		if int(c[t]) >= 1:
			kinds += 1
	var sh: int = 6 - pairs
	if kinds < 7:
		sh += 7 - kinds
	return sh

static func kokushi_shanten(c: Array) -> int:
	var kinds := 0
	var has_pair := false
	for t in range(34):
		if not is_yaochu(t):
			continue
		if int(c[t]) >= 1:
			kinds += 1
			if int(c[t]) >= 2:
				has_pair = true
	return 13 - kinds - (1 if has_pair else 0)

static func shanten(c: Array, meld_count: int, allow_kokushi: bool = false) -> int:
	var best: int = _eval_no_fixed_pair(c, meld_count, 0)
	for t in range(34):
		if int(c[t]) >= 2:
			c[t] = int(c[t]) - 2
			var sh: int = _eval_no_fixed_pair(c, meld_count, 1)
			c[t] = int(c[t]) + 2
			if sh < best:
				best = sh
	if meld_count == 0:
		best = mini(best, chiitoi_shanten(c))
		if allow_kokushi:
			best = mini(best, kokushi_shanten(c))
	return best

# ---------- 和牌分解 ----------

static func _enum_sets(c: Array, from_in: int, need: int, acc: Array, out: Array) -> void:
	var idx := from_in
	while idx < 34 and int(c[idx]) == 0:
		idx += 1
	if need == 0:
		for i in range(idx, 34):
			if int(c[i]) != 0:
				return
		var copy: Array = []
		for s in acc:
			copy.append({"kind": int(s["kind"]), "start": int(s["start"])})
		out.append(copy)
		return
	if idx >= 34:
		return
	if int(c[idx]) >= 3:
		c[idx] = int(c[idx]) - 3
		acc.append({"kind": 1, "start": idx})
		_enum_sets(c, idx, need - 1, acc, out)
		acc.pop_back()
		c[idx] = int(c[idx]) + 3
	if idx < 27 and (idx % 9) <= 6 and int(c[idx + 1]) > 0 and int(c[idx + 2]) > 0:
		c[idx] = int(c[idx]) - 1
		c[idx + 1] = int(c[idx + 1]) - 1
		c[idx + 2] = int(c[idx + 2]) - 1
		acc.append({"kind": 0, "start": idx})
		_enum_sets(c, idx, need - 1, acc, out)
		acc.pop_back()
		c[idx] = int(c[idx]) + 1
		c[idx + 1] = int(c[idx + 1]) + 1
		c[idx + 2] = int(c[idx + 2]) + 1

static func decompose(c: Array, meld_count: int) -> Array:
	var out: Array = []
	var need_sets: int = 4 - meld_count
	if need_sets < 0:
		return out
	for p in range(34):
		if int(c[p]) < 2:
			continue
		c[p] = int(c[p]) - 2
		var sets_out: Array = []
		_enum_sets(c, 0, need_sets, [], sets_out)
		c[p] = int(c[p]) + 2
		for s in sets_out:
			out.append({"pair": p, "sets": s})
	return out

static func is_seven_pairs(c: Array) -> bool:
	if sum_counts(c) != 14:
		return false
	for t in range(34):
		if int(c[t]) % 2 != 0:
			return false
	return true

static func is_kokushi_counts(c: Array) -> bool:
	var kinds := 0
	var pairs := 0
	for t in range(34):
		if not is_yaochu(t):
			if int(c[t]) > 0:
				return false
			continue
		if int(c[t]) == 0:
			continue
		kinds += 1
		if int(c[t]) >= 2:
			pairs += 1
	return kinds == 13 and pairs == 1

static func is_flush_with_melds(counts: Array, melds: Array) -> bool:
	var suit := -1
	for t in range(34):
		if int(counts[t]) == 0:
			continue
		if t >= 27:
			return false
		var s: int = int(t / 9)
		if suit < 0:
			suit = s
		elif suit != s:
			return false
	for m in melds:
		var st: int = int(m["start"])
		if st >= 27:
			return false
		var s2: int = int(st / 9)
		if suit < 0:
			suit = s2
		elif suit != s2:
			return false
	return suit >= 0

static func is_luxury_seven_pairs(c: Array) -> bool:
	if sum_counts(c) != 14 or not is_seven_pairs(c):
		return false
	for t in range(34):
		if int(c[t]) == 4:
			return true
	return false

## 风一色：全部由风牌（东南西北）和箭牌（中发白）组成
static func is_wind_flush(hand_counts: Array, melds: Array) -> bool:
	for t in range(27):
		if int(hand_counts[t]) > 0:
			return false
	var any := false
	for t in range(27, 34):
		if int(hand_counts[t]) > 0:
			any = true
	for m in melds:
		var st := int(m.get("start", 0))
		if st < 27:
			return false
		any = true
	return any

## 一条龙（允许 1 副副露，副露均为刻子/杠）：同花色 1-9 各一张
## 无副露时剩余 5 张须为 1 面子 + 1 将；1 副副露时剩余 2 张须为将。
static func is_dragon(c: Array, melds: Array = []) -> bool:
	var mc: int = melds.size()
	if mc >= 2:
		return false
	for s in range(3):
		var b: int = s * 9
		var ok := true
		for r in range(9):
			if int(c[b + r]) < 1:
				ok = false
				break
		if not ok:
			continue
		var rest: Array[int] = []
		for t in range(34):
			rest.append(int(c[t]))
		for r in range(9):
			rest[b + r] -= 1
		var total := 0
		for t in range(34):
			total += rest[t]
		if mc == 1:
			# 只剩将牌 2 张
			if total == 2:
				for t in range(34):
					if rest[t] == 2:
						return true
			continue
		# 无副露：剩余 5 张 = 1 面子 + 1 将
		if total != 5:
			continue
		for p in range(34):
			if rest[p] < 2:
				continue
			rest[p] -= 2
			for t in range(34):
				if rest[t] == 3:
					rest[p] += 2
					return true
			for t in range(27):
				if (t % 9) <= 6 and rest[t] > 0 and rest[t + 1] > 0 and rest[t + 2] > 0:
					var ok_run := true
					for x in range(34):
						var need: int = rest[x] - 1 if (x == t or x == t + 1 or x == t + 2) else rest[x]
						if need != 0:
							ok_run = false
							break
					if ok_run:
						rest[p] += 2
						return true
			rest[p] += 2
	return false

## 报听门槛：至少有一个听口牌点 >= 6
static func can_declare_tenpai(waits: Array, rules: Dictionary) -> bool:
	if waits.is_empty():
		return false
	var need: int = int(rules.get("minDeclarePoint", 6))
	for w in waits:
		if tile_point(int(w)) >= need:
			return true
	return false

## 牌型（扣点规则，分数不叠加，取最大）：
##   十三幺：底分 +50
##   豪华七对 / 风一色 / 清一色一条龙：底分 ×4
##   七对 / 一条龙 / 清一色（不含风牌）：底分 ×2
## 返回 {"name","mult","add","is_pattern","hus"}；hus 仅为兼容旧调用保留为 0/倍率标记，请用 mult/add 计算。
static func evaluate_pattern(hand_counts: Array, melds: Array, rules: Dictionary) -> Dictionary:
	if str(rules.get("patternMode", "koudian")) == "pointOnly":
		return {"name": "", "mult": 1, "add": 0, "hus": 0, "is_pattern": false}
	var meld_count: int = melds.size()
	var flush: bool = bool(rules.get("patFlush", true)) and is_flush_with_melds(hand_counts, melds)
	var seven: bool = bool(rules.get("patSevenPairs", true)) and meld_count == 0 and is_seven_pairs(hand_counts)
	var luxury: bool = bool(rules.get("patLuxurySeven", true)) and meld_count == 0 and is_luxury_seven_pairs(hand_counts)
	var dragon: bool = bool(rules.get("patDragon", true)) and is_dragon(hand_counts, melds)
	var wind_flush: bool = bool(rules.get("patWindFlush", true)) and is_wind_flush(hand_counts, melds)
	var kokushi: bool = bool(rules.get("patKokushi", true)) and meld_count == 0 and is_kokushi_counts(hand_counts)

	# 按优先级从高到低取最大牌型
	if kokushi:
		return {"name": "十三幺", "mult": 1, "add": 50, "hus": 0, "is_pattern": true}
	if wind_flush:
		return {"name": "风一色", "mult": 4, "add": 0, "hus": 0, "is_pattern": true}
	if luxury:
		return {"name": "豪华七对", "mult": 4, "add": 0, "hus": 0, "is_pattern": true}
	if bool(rules.get("patFlushDragon", true)) and flush and dragon:
		return {"name": "清一色一条龙", "mult": 4, "add": 0, "hus": 0, "is_pattern": true}
	if seven:
		return {"name": "七对", "mult": 2, "add": 0, "hus": 0, "is_pattern": true}
	if dragon:
		return {"name": "一条龙", "mult": 2, "add": 0, "hus": 0, "is_pattern": true}
	if flush:
		return {"name": "清一色", "mult": 2, "add": 0, "hus": 0, "is_pattern": true}
	return {"name": "", "mult": 1, "add": 0, "hus": 0, "is_pattern": false}

static func can_win_shape(counts: Array, meld_count: int, rules: Dictionary) -> bool:
	if sum_counts(counts) != 14 - meld_count * 3:
		return false
	if meld_count == 0 and is_seven_pairs(counts):
		return true
	if bool(rules.get("allowKokushi", false)) and meld_count == 0 and is_kokushi_counts(counts):
		return true
	return not decompose(counts, meld_count).is_empty()

static func tenpai_waits(counts: Array, meld_count: int, rules: Dictionary) -> Array[int]:
	var waits: Array[int] = []
	if shanten(counts, meld_count, bool(rules.get("allowKokushi", false))) != 0:
		return waits
	for t in range(34):
		if int(counts[t]) >= 4:
			continue
		counts[t] = int(counts[t]) + 1
		if can_win_shape(counts, meld_count, rules):
			waits.append(t)
		counts[t] = int(counts[t]) - 1
	return waits

## 进张数（按可见张数扣除）
static func ukeire(counts: Array, meld_count: int, visible34: Array, rules: Dictionary) -> int:
	var allow_k: bool = bool(rules.get("allowKokushi", false))
	var sh: int = shanten(counts, meld_count, allow_k)
	var n := 0
	for t in range(34):
		if int(counts[t]) >= 4:
			continue
		counts[t] = int(counts[t]) + 1
		var next: int = shanten(counts, meld_count, allow_k)
		counts[t] = int(counts[t]) - 1
		if next < sh:
			n += maxi(0, 4 - int(visible34[t]))
	return n

# ---------- 胡牌评估 ----------

static func _eval_fail(reason: String, shape_valid: bool) -> Dictionary:
	return {
		"valid": false, "shape_valid": shape_valid, "reason": reason,
		"pattern": "", "base_hus": 0, "hus": 0, "tile_point": 0, "doubled": false,
	}

static func evaluate_hand(
	hand_counts: Array, melds: Array, win_tile_type: int, tsumo: bool,
	rinshan_from_ankan: bool, rinshan_from_minkan: bool, chankan: bool, rules: Dictionary
) -> Dictionary:
	var meld_count: int = melds.size()
	var tp: int = tile_point(win_tile_type)
	if sum_counts(hand_counts) != 14 - meld_count * 3:
		return _eval_fail("牌数不符", false)
	var shape_ok: bool = can_win_shape(hand_counts, meld_count, rules)
	if not shape_ok:
		return _eval_fail("不成型", false)

	var is_kokushi: bool = meld_count == 0 and is_kokushi_counts(hand_counts)
	# 点数门槛：1/2 不能胡；3/4/5 仅自摸；6+ 可点炮可自摸；十三幺 1 点可自摸
	if tsumo:
		var min_tsumo: int = int(rules.get("minTsumoPoint", 3))
		var tsumo_ok: bool = tp >= min_tsumo or (is_kokushi and tp == 1)
		if not tsumo_ok:
			return _eval_fail("自摸牌点不足 %d 点（1/2 不能胡）" % min_tsumo, true)
	else:
		var need: int = int(rules.get("minChankanPoint", 6)) if chankan else int(rules.get("minRonPoint", 6))
		if tp < need:
			return _eval_fail("点炮牌点不足 %d 点（只能自摸）" % need, true)

	var pi: Dictionary = evaluate_pattern(hand_counts, melds, rules)
	var mult: int = int(pi.get("mult", 1))
	var add: int = int(pi.get("add", 0))
	var base: int = tp * mult + add
	var doubled := tsumo and bool(rules.get("tsumoDouble", true))
	var hus: int = base * 2 if doubled else base
	return {
		"valid": true, "shape_valid": true, "reason": "", "pattern": str(pi["name"]),
		"base_hus": base, "hus": hus, "tile_point": tp, "doubled": doubled,
		"pattern_mult": mult, "pattern_add": add,
	}

## 杠几点算几胡；暗杠翻倍；自摸不翻倍；三家各出
static func gang_hus(tile_type_num: int, is_ankan: bool) -> int:
	var p: int = tile_point(tile_type_num)
	return p * 2 if is_ankan else p