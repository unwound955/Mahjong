class_name AiPlayer
extends RefCounted
## 山西扣点 AI（移植自 shansi_ai.ts + shansi_ai_hard.ts）
##   · easy  ：牌效（向听 + 进张）+ 有效听口即报听
##   · normal：听牌胡数期望、番型导向、报听对手的危险牌防守
##   · hard / master：点数 EV + 一向听二步看 + 危险度模型 + 鸣杠 EV
## 对外保持旧版 AiPlayer 的静态入口：
##   choose_self_action(engine, seat, difficulty, profile) -> {"action", "tile_id", "tile_type", "riichi"}
##   choose_claim_action(engine, seat, difficulty, profile) -> {"type": ...}

const HARD_TUNE := {
	"pRonRatio": 1.1,
	"delayDiscount": 0.65,
	"defenseScale": 1.9,
	"hazRonHus": 9.0,
	"rinshanUpside": 12.0,
	"flushMin": 9,
	"flushBias": 4.0,
	"chiitoiBias": 5.0,
	"dragonBias": 14.0,
	"ukeireCoef": 1.0,
	"claimMargin": 0.0,
}
const SHANTEN_PENALTY := 1000.0

static func _level(difficulty: String) -> String:
	var d := difficulty.to_lower()
	if d == "easy":
		return "easy"
	if d == "normal":
		return "normal"
	return "hard"

## 牌谱中用到的对手模型标识（阶段 1 规则陪练基线）
static func model_id(difficulty: String) -> String:
	var d := difficulty.to_lower()
	if d == "easy":
		return "rule_easy_v1"
	if d == "normal":
		return "rule_normal_v1"
	return "rule_hard_v1"

# ============================================================
# 公共入口
# ============================================================

static func choose_self_action(engine: MatchEngine, seat: int, difficulty: String, _profile = null) -> Dictionary:
	var lvl := _level(difficulty)
	var d: Dictionary
	if lvl == "hard":
		d = _hard_turn(engine, seat)
		# master 档：硬档评分打底 + 神经网络仲裁（只在与最优很接近的候选里改判，
	# 保证网络永远不会挑评分明显更差的牌；胡/杠/报听仍由规则与启发式判断）
		if difficulty == "master" and not bool(d.get("tsumo", false)) \
				and int(d.get("ankan", -1)) < 0 and int(d.get("kakan", -1)) < 0 \
				and NnAiKoudian.is_loaded():
			var nn_t := _nn_arbitrate_discard(engine, seat, d)
			if nn_t >= 0 and nn_t < 34:
				var nn_tid := -1
				for h_tid in engine.hands[seat]:
					if (int(h_tid) >> 2) == nn_t:
						nn_tid = int(h_tid)
						break
				if nn_tid >= 0:
					d["tileId"] = nn_tid
					if bool(d.get("declareTenpai", false)):
						var c2 := ShanxiRules.counts34_from_ids(engine.hands[seat])
						c2[nn_t] -= 1
						var w2 := ShanxiRules.tenpai_waits(c2, engine.melds[seat].size(), engine.get_shansi())
						d["declareTenpai"] = not w2.is_empty()
	else:
		d = _easy_normal_turn(engine, seat, lvl)
	return _pack_turn(engine, seat, d)

static func choose_claim_action(engine: MatchEngine, seat: int, difficulty: String, _profile = null) -> Dictionary:
	var lvl := _level(difficulty)
	var opts := engine.get_claim_options(seat)
	if not bool(opts.get("has_any", false)):
		return {"type": "skip"}
	if lvl == "hard":
		return _hard_claim(engine, seat, opts)
	return _easy_normal_claim(engine, seat, opts, lvl)

## 硬档前二评分差小于该值时才咨询网络（差异大的局面硬档已经确定，省掉推理开销）
const NN_CONSULT_GAP := 8.0
## 网络首选与硬档最优的评分差不超过该值才采纳网络建议（保证不会挑明显更差的牌）
const NN_ADOPT_TOL := 1.0

## master 档出牌仲裁：硬档评分表打底，网络只在接近平手的候选之间改判。
## 返回要采纳的牌型（0..33）；返回 -1 表示维持硬档选择。
static func _nn_arbitrate_discard(engine: MatchEngine, seat: int, d: Dictionary) -> int:
	var cands: Array = d.get("cands", [])
	if cands.size() < 2:
		return -1
	var best := float(cands[0]["score"])
	var second := float(cands[1]["score"])
	if best - second > NN_CONSULT_GAP:
		return -1
	var hard_pick := int(cands[0]["t"])
	var logits := NnAiKoudian.predict_logits(NnFeatures.encode(engine, seat), NnFeatures.discard_mask(engine, seat))
	if logits.is_empty():
		return -1
	var nn_t := -1
	var nn_v := -INF
	for t in range(logits.size()):
		if logits[t] > nn_v:
			nn_v = logits[t]
			nn_t = t
	if nn_t < 0 or nn_t == hard_pick:
		return -1
	var nn_score := -INF
	for c in cands:
		if int(c["t"]) == nn_t:
			nn_score = float(c["score"])
			break
	if nn_score == -INF:
		return -1
	if best - nn_score > NN_ADOPT_TOL:
		return -1
	return nn_t

## 训练采样专用：暴露硬档对每一张可切牌的完整评分（用于软标签蒸馏）
## 返回 {"cands": [{"t": 牌型, "score": 评分, "tileId": id, "declare": bool}, ...], "declare": bool}
static func hard_discard_scores(engine: MatchEngine, seat: int) -> Dictionary:
	if engine.is_riichi[seat] or engine.can_tsumo(seat):
		return {"cands": [], "declare": false}
	var d := _hard_turn(engine, seat)
	return {"cands": d.get("cands", []), "declare": bool(d.get("declareTenpai", false))}

static func _pack_turn(engine: MatchEngine, seat: int, d: Dictionary) -> Dictionary:
	if bool(d.get("tsumo", false)):
		return {"action": "tsumo"}
	if int(d.get("ankan", -1)) >= 0:
		return {"action": "ankan", "tile_type": int(d["ankan"])}
	if int(d.get("kakan", -1)) >= 0:
		var mi := int(d["kakan"])
		var tid := engine.kakan_tile_id(seat, mi)
		return {"action": "shouminkan", "tile_id": tid if tid >= 0 else int(d.get("tileId", 0))}
	return {
		"action": "discard",
		"tile_id": int(d.get("tileId", -1)),
		"riichi": bool(d.get("declareTenpai", false)),
	}

# ============================================================
# easy / normal
# ============================================================

static func _wait_quality(waits: Array, visible: Array, rules: Dictionary, passed_types: Array = []) -> Dictionary:
	var remain := 0
	var value := 0.0
	for w in waits:
		var wt := int(w)
		if wt < passed_types.size() and bool(passed_types[wt]):
			continue
		var pt := ShanxiRules.tile_point(wt)
		if pt < int(rules.get("minTsumoPoint", 3)):
			continue
		var r := maxi(0, 4 - int(visible[wt]))
		remain += r
		var expect := float(pt)
		if pt >= int(rules.get("minRonPoint", 6)):
			expect += float(pt)
		value += r * expect
	return {"remain": remain, "value": value}

static func _unique_tiles(hand: Array) -> Array[int]:
	var seen: Array[bool] = []
	seen.resize(34)
	seen.fill(false)
	var out: Array[int] = []
	for i in range(hand.size()):
		var tid := int(hand[i])
		var t := tid >> 2
		if not seen[t]:
			seen[t] = true
			out.append(tid)
	return out

static func _pattern_bonus(counts: Array, meld_count: int) -> float:
	var best := 0.0
	if meld_count == 0:
		var pairs := 0
		for t in range(34):
			if int(counts[t]) >= 2:
				pairs += 1
		if pairs >= 5:
			best = maxf(best, 4.0)
	var sc: Array[int] = [0, 0, 0]
	for t in range(27):
		sc[int(t / 9)] += int(counts[t])
	var ms: int = maxi(sc[0], maxi(sc[1], sc[2]))
	if ms >= 10:
		best = maxf(best, 3.0)
	return best

static func _danger_to_opp(engine: MatchEngine, opp: int, t: int, visible: Array) -> float:
	var river_has := false
	for d in engine.discards[opp]:
		if (int(d["tile_id"]) >> 2) == t:
			river_has = true
			break
	if river_has:
		return 0.0
	var pt := ShanxiRules.tile_point(t)
	var dval := 0.55
	if pt >= 7:
		dval = 0.9
	elif pt >= 4:
		dval = 0.5
	else:
		dval = 0.25
	if int(visible[t]) >= 3:
		dval *= 0.6
	if int(visible[t]) >= 2:
		dval *= 0.85
	return dval

static func _max_risk(engine: MatchEngine, p: int, t: int, visible: Array) -> float:
	var risk := 0.0
	for q in range(4):
		if q == p:
			continue
		if not engine.is_riichi[q]:
			continue
		var dv := _danger_to_opp(engine, q, t, visible)
		if dv > risk:
			risk = dv
	return risk

static func _acts_strings(engine: MatchEngine, seat: int) -> Array:
	var acts := engine.get_self_actions(seat)
	var out: Array = []
	for t in acts["ankan_types"]:
		out.append("ankan:%d" % int(t))
	for tid in acts["shouminkan_tiles"]:
		var mi := _find_pon_meld_index(engine, seat, int(tid) >> 2)
		if mi >= 0:
			out.append("kakan:%d" % mi)
	return out

static func _find_pon_meld_index(engine: MatchEngine, seat: int, t: int) -> int:
	for i in range(engine.melds[seat].size()):
		var m: Dictionary = engine.melds[seat][i]
		if str(m.get("type", "")) == "pon":
			var tiles: Array = m.get("tiles", [])
			if not tiles.is_empty() and (int(tiles[0]) >> 2) == t:
				return i
	return -1

static func _easy_normal_turn(engine: MatchEngine, p: int, level: String) -> Dictionary:
	var rules: Dictionary = engine.get_shansi()
	if engine.can_tsumo(p):
		return {"tsumo": true, "tileId": engine.drawn_tile_id, "declareTenpai": false, "ankan": -1, "kakan": -1}
	var acts := _acts_strings(engine, p)
	var pl_tenpai: bool = engine.is_riichi[p]
	# 杠：normal 或已报听者都考虑（合法听口由 get_self_actions 过滤）
	if level == "normal" or pl_tenpai:
		for a in acts:
			if str(a).begins_with("ankan:"):
				var t := int(str(a).substr(6))
				return {"tsumo": false, "tileId": -1, "declareTenpai": false, "ankan": t, "kakan": -1}
		var any_tenpai := false
		for q in range(4):
			if q != p and engine.is_riichi[q]:
				any_tenpai = true
		if not any_tenpai:
			for a in acts:
				if str(a).begins_with("kakan:"):
					var mi := int(str(a).substr(6))
					return {"tsumo": false, "tileId": -1, "declareTenpai": false, "ankan": -1, "kakan": mi}

	if pl_tenpai:
		return {"tsumo": false, "tileId": engine.drawn_tile_id, "declareTenpai": false, "ankan": -1, "kakan": -1}

	var visible: Array = engine.get_visible_counts34(p)
	var meld_count: int = engine.melds[p].size()
	var cands := _unique_tiles(engine.hands[p])
	var best_tile: int = cands[0]
	var best_score := -1e9
	var best_declare := false
	var hand_counts := ShanxiRules.counts34_from_ids(engine.hands[p])
	var allow_k: bool = bool(rules.get("allowKokushi", false))

	for id in cands:
		var t := id >> 2
		var counts: Array[int] = hand_counts.duplicate()
		var have: int = counts[t]
		counts[t] -= 1
		var sh := ShanxiRules.shanten(counts, meld_count, allow_k)
		var uk := ShanxiRules.ukeire(counts, meld_count, visible, rules)
		var score := float(-sh * 1000 + uk * 8)
		var declare := false
		if sh == 0:
			var waits := ShanxiRules.tenpai_waits(counts, meld_count, rules)
			var q := _wait_quality(waits, visible, rules, engine.passed[p])
			if int(q["remain"]) > 0:
				score += 400.0 + float(q["value"]) * 12.0
				declare = true
			else:
				score -= 600.0
		if level == "easy":
			if have == 1 and (ShanxiRules.is_honor(t) or ShanxiRules.is_yaochu(t)):
				score += 3.0
			score += randf() * 0.5
		else:
			score += _pattern_bonus(counts, meld_count) * 25.0
			var risk := _max_risk(engine, p, t, visible)
			score -= risk * 260.0
		if score > best_score:
			best_score = score
			best_tile = id
			best_declare = declare
	return {"tsumo": false, "tileId": best_tile, "declareTenpai": best_declare, "ankan": -1, "kakan": -1}

static func _easy_normal_claim(engine: MatchEngine, p: int, opts: Dictionary, level: String) -> Dictionary:
	if bool(opts.get("can_ron", false)):
		return {"type": "ron"}
	if engine.is_riichi[p]:
		return {"type": "skip"}
	if engine.melds[p].size() >= 4:
		return {"type": "skip"}
	var rules: Dictionary = engine.get_shansi()
	var visible: Array = engine.get_visible_counts34(p)
	var allow_k: bool = bool(rules.get("allowKokushi", false))
	var before := ShanxiRules.shanten(ShanxiRules.counts34_from_ids(engine.hands[p]), engine.melds[p].size(), allow_k)
	var tid: int = engine.last_discard_tile_id
	var t := tid >> 2
	var hand_counts := ShanxiRules.counts34_from_ids(engine.hands[p])

	if bool(opts.get("can_pon", false)):
		var counts: Array[int] = hand_counts.duplicate()
		counts[t] -= 2
		var after := ShanxiRules.shanten(counts, engine.melds[p].size() + 1, allow_k)
		if after < before:
			return {"type": "pon"}
		if level == "normal" and after == before and before <= 1:
			var uk_before := ShanxiRules.ukeire(hand_counts, engine.melds[p].size(), visible, rules)
			var uk_after := ShanxiRules.ukeire(counts, engine.melds[p].size() + 1, visible, rules)
			if uk_after >= uk_before + 4:
				return {"type": "pon"}
	if bool(opts.get("can_daiminkan", false)):
		var c2: Array[int] = hand_counts.duplicate()
		c2[t] -= 3
		var after2 := ShanxiRules.shanten(c2, engine.melds[p].size() + 1, allow_k)
		if after2 <= before:
			return {"type": "daiminkan"}
	return {"type": "skip"}

# ============================================================
# hard（点数 EV + 二步看 + 危险度模型）
# ============================================================

static func _build_ctx(engine: MatchEngine, p: int, melds: Array) -> Dictionary:
	var rules: Dictionary = engine.get_shansi()
	var visible: Array = engine.get_visible_counts34(p)
	var draws_left := maxi(0, engine.wall.size() - engine.reserved_tiles())
	var my_draws := maxf(1.0, float(draws_left) / 4.0)
	var vis_sum := 0
	for v in visible:
		vis_sum += int(v)
	var unseen := maxf(1.0, 136.0 - float(vis_sum))
	var p_t := minf(0.35, my_draws / unseen)
	var opp_tenpai: Array[bool] = [false, false, false, false]
	var o_t := 0
	for q in range(4):
		if q == p:
			continue
		opp_tenpai[q] = engine.is_riichi[q]
		if opp_tenpai[q]:
			o_t += 1
	var ron_mult := 1.0
	if bool(rules.get("baoPai", true)):
		ron_mult = float(o_t * 1 + (3 - o_t) * 3) / 3.0
	return {
		"m": engine, "p": p, "rules": rules, "visible": visible, "melds": melds,
		"drawsLeft": draws_left, "myDraws": my_draws, "unseen": unseen,
		"pT": p_t, "pR": p_t * float(HARD_TUNE["pRonRatio"]), "ronMult": ron_mult,
		"oppTenpai": opp_tenpai,
	}

static func _tenpai_equity(counts13: Array, waits: Array, ctx: Dictionary) -> float:
	var rules: Dictionary = ctx["rules"]
	var m: MatchEngine = ctx["m"]
	var p: int = ctx["p"]
	var melds: Array = ctx["melds"]
	var visible: Array = ctx["visible"]
	var p_t: float = ctx["pT"]
	var p_r: float = ctx["pR"]
	var ron_mult: float = ctx["ronMult"]
	var ev := 0.0
	for w in waits:
		var wt := int(w)
		if bool(m.passed[p][wt]):
			continue
		var pt := ShanxiRules.tile_point(wt)
		if pt < int(rules.get("minTsumoPoint", 3)):
			continue
		var rem := maxi(0, 4 - int(visible[wt]))
		if rem <= 0:
			continue
		var c2: Array[int] = []
		for i in range(34):
			c2.append(int(counts13[i]))
		c2[wt] += 1
		var pi := ShanxiRules.evaluate_pattern(c2, melds, rules)
		var base: int = pt * int(pi.get("mult", 1)) + int(pi.get("add", 0))
		var tsumo_gain: float = float(base * 2 * 3) if bool(rules.get("tsumoDouble", true)) else float(base * 3)
		var g: float = p_t * tsumo_gain
		if pt >= int(rules.get("minRonPoint", 6)):
			var unpassed := 0
			for q in range(4):
				if q == p:
					continue
				if not bool(m.passed[q][wt]):
					unpassed += 1
			var frac := float(unpassed) / 3.0
			var o_t := 0
			for q in range(4):
				if q != p and bool(ctx["oppTenpai"][q]):
					o_t += 1
			var defense_frac := 1.0 - 0.10 * float(o_t)
			g += p_r * frac * defense_frac * float(base) * ron_mult
		ev += float(rem) * g
	return ev

static func _has_valid_wait(waits: Array, ctx: Dictionary) -> bool:
	var rules: Dictionary = ctx["rules"]
	var visible: Array = ctx["visible"]
	var am: MatchEngine = ctx["m"]
	var ap: int = ctx["p"]
	for w in waits:
		var wt := int(w)
		if bool(am.passed[ap][wt]):
			continue
		if ShanxiRules.tile_point(wt) < int(rules.get("minTsumoPoint", 3)):
			continue
		if 4 - int(visible[wt]) > 0:
			return true
	return false

static func _one_shanten_equity(counts13: Array, ctx: Dictionary) -> float:
	var meld_count: int = (ctx["melds"] as Array).size()
	var rules: Dictionary = ctx["rules"]
	var visible: Array = ctx["visible"]
	var allow_k: bool = bool(rules.get("allowKokushi", false))
	var c: Array[int] = []
	for i in range(34):
		c.append(int(counts13[i]))
	var sum_rem := 0
	var sum_val := 0.0
	for t in range(34):
		if c[t] >= 4:
			continue
		var rem := 4 - int(visible[t])
		if rem <= 0:
			continue
		c[t] += 1
		if ShanxiRules.shanten(c, meld_count, allow_k) == 0:
			var best_e := 0.0
			for d in range(34):
				if c[d] == 0:
					continue
				c[d] -= 1
				var waits := ShanxiRules.tenpai_waits(c, meld_count, rules)
				if not waits.is_empty():
					var e := _tenpai_equity(c, waits, ctx)
					if e > best_e:
						best_e = e
				c[d] += 1
			sum_rem += rem
			sum_val += float(rem) * best_e
		c[t] -= 1
	if sum_rem <= 0:
		return 0.0
	var avg := sum_val / float(sum_rem)
	var p_hit := 1.0 - pow(1.0 - float(sum_rem) / float(ctx["unseen"]), float(ctx["myDraws"]))
	return p_hit * avg * float(HARD_TUNE["delayDiscount"])

static func _best_flush_info(counts: Array, melds: Array) -> int:
	var meld_suit := -1
	for m in melds:
		var st: int = int(m["start"])
		if st >= 27:
			return -1
		var s: int = int(st / 9)
		if meld_suit < 0:
			meld_suit = s
		elif meld_suit != s:
			return -1
	var best := -1
	for s in range(3):
		if meld_suit >= 0 and s != meld_suit:
			continue
		var sc := 0
		for r in range(9):
			sc += int(counts[s * 9 + r])
		for m in melds:
			if int(int(m["start"]) / 9) == s:
				sc += 3
		if sc > best:
			best = sc
	return best

static func _proxy_equity(counts13: Array, meld_count: int, melds: Array, ctx: Dictionary) -> float:
	var rules: Dictionary = ctx["rules"]
	var visible: Array = ctx["visible"]
	var eq := float(ShanxiRules.ukeire(counts13, meld_count, visible, rules)) * float(HARD_TUNE["ukeireCoef"])
	if meld_count == 0:
		var csh := ShanxiRules.chiitoi_shanten(counts13)
		if csh <= 4:
			eq += float(5 - csh) * float(HARD_TUNE["chiitoiBias"])
		for s in range(3):
			var distinct := 0
			for r in range(9):
				if int(counts13[s * 9 + r]) > 0:
					distinct += 1
			if distinct >= 8:
				eq += float(HARD_TUNE["dragonBias"]) + float(distinct - 8) * 10.0
	var fl := _best_flush_info(counts13, melds)
	if fl >= int(HARD_TUNE["flushMin"]) and fl < 13:
		eq += float(fl - int(HARD_TUNE["flushMin"]) + 1) * float(HARD_TUNE["flushBias"])
	return eq

static func _eval_state(counts13: Array, melds: Array, ctx: Dictionary) -> Dictionary:
	var meld_count: int = melds.size()
	var rules: Dictionary = ctx["rules"]
	var allow_k: bool = bool(rules.get("allowKokushi", false))
	var saved: Array = ctx["melds"]
	ctx["melds"] = melds
	var sh := ShanxiRules.shanten(counts13, meld_count, allow_k)
	if sh == 0:
		var waits := ShanxiRules.tenpai_waits(counts13, meld_count, rules)
		if _has_valid_wait(waits, ctx) and ShanxiRules.can_declare_tenpai(waits, rules):
			var e := _tenpai_equity(counts13, waits, ctx)
			ctx["melds"] = saved
			return {"sh": 0, "equity": e, "declare": true}
		var e2 := _proxy_equity(counts13, meld_count, melds, ctx)
		ctx["melds"] = saved
		return {"sh": 1, "equity": e2, "declare": false}
	if sh == 1:
		var e3 := _one_shanten_equity(counts13, ctx)
		ctx["melds"] = saved
		return {"sh": 1, "equity": e3, "declare": false}
	var e4 := _proxy_equity(counts13, meld_count, melds, ctx)
	ctx["melds"] = saved
	return {"sh": sh, "equity": e4, "declare": false}

static func _state_score(counts13: Array, melds: Array, ctx: Dictionary) -> Dictionary:
	var ev := _eval_state(counts13, melds, ctx)
	ev["score"] = -float(ev["sh"]) * SHANTEN_PENALTY + float(ev["equity"])
	return ev

static func _hazard_vs_opp(engine: MatchEngine, q: int, t: int, ctx: Dictionary) -> float:
	if not engine.is_riichi[q]:
		return 0.0
	var rules: Dictionary = ctx["rules"]
	if ShanxiRules.tile_point(t) < int(rules.get("minRonPoint", 6)):
		return 0.0
	if bool(engine.passed[q][t]):
		return 0.0
	var river: Array = engine.discards[q]
	var tp: int = engine.tenpai_turn[q]
	# 报听之后打出的牌不可能是听口
	for i in range(tp + 1, river.size()):
		if (int(river[i]["tile_id"]) >> 2) == t:
			return 0.0
	var visible: Array = ctx["visible"]
	var rem := maxi(0, 4 - int(visible[t]))
	var h := 0.0
	if t >= 27:
		if rem >= 3:
			h = 0.052
		elif rem == 2:
			h = 0.004
		else:
			return 0.0
		for i in range(0, mini(tp + 1, river.size())):
			if (int(river[i]["tile_id"]) >> 2) == t:
				h *= 0.5
				break
		return h
	var rank: int = t % 9
	var rank_base := 1.0
	if rank == 7:
		rank_base = 0.78
	elif rank == 8:
		rank_base = 0.58
	var rem_f := 0.18
	if rem >= 3:
		rem_f = 1.0
	elif rem == 2:
		rem_f = 0.70
	elif rem == 1:
		rem_f = 0.27
	h = 0.11 * rank_base * rem_f
	var base := t - rank
	var p1 := rank - 3
	var p2 := rank + 3
	var suji := false
	for i in range(river.size()):
		var rt: int = int(river[i]["tile_id"]) >> 2
		if rt >= base and rt < base + 9:
			var rr := rt - base
			if rr == p1 or rr == p2:
				suji = true
				break
	if suji:
		h *= 0.85 if rank == 8 else 0.70
	for i in range(0, mini(tp + 1, river.size())):
		if (int(river[i]["tile_id"]) >> 2) == t:
			h *= 0.8
			break
	return h

static func _defense_cost(t: int, ctx: Dictionary, will_be_tenpai: bool) -> float:
	var engine: MatchEngine = ctx["m"]
	var p: int = ctx["p"]
	var rules: Dictionary = ctx["rules"]
	var cost := 0.0
	var mult: float = (3.0 if (bool(rules.get("baoPai", true)) and not will_be_tenpai) else 1.0)
	for q in range(4):
		if q == p:
			continue
		if not bool(ctx["oppTenpai"][q]):
			continue
		var hz := _hazard_vs_opp(engine, q, t, ctx)
		if hz > 0.0:
			cost += hz * float(HARD_TUNE["hazRonHus"]) * mult * float(HARD_TUNE["defenseScale"])
	return cost

static func _hard_turn(engine: MatchEngine, p: int) -> Dictionary:
	if engine.can_tsumo(p):
		return {"tsumo": true, "tileId": engine.drawn_tile_id, "declareTenpai": false, "ankan": -1, "kakan": -1}
	var acts := _acts_strings(engine, p)
	var mlist := ShanxiRules.meld_infos(engine.melds[p])
	var ctx := _build_ctx(engine, p, mlist)
	var rules: Dictionary = ctx["rules"]
	var hand_counts := ShanxiRules.counts34_from_ids(engine.hands[p])
	var pl_tenpai: bool = engine.is_riichi[p]

	# 已报听：摸切；暗杠 / 低风险加杠可做
	if pl_tenpai:
		for a in acts:
			if str(a).begins_with("ankan:"):
				return {"tsumo": false, "tileId": -1, "declareTenpai": false, "ankan": int(str(a).substr(6)), "kakan": -1}
		for a in acts:
			if str(a).begins_with("kakan:"):
				var mi := int(str(a).substr(6))
				var mld: Dictionary = engine.melds[p][mi]
				var tiles: Array = mld.get("tiles", [])
				var t: int = (int(tiles[0]) >> 2) if not tiles.is_empty() else 0
				var risk := 0.0
				if ShanxiRules.tile_point(t) >= int(rules.get("minChankanPoint", 6)):
					for q in range(4):
						if q == p or not bool(ctx["oppTenpai"][q]):
							continue
						risk += _hazard_vs_opp(engine, q, t, ctx) * float(HARD_TUNE["hazRonHus"]) * float(HARD_TUNE["defenseScale"])
				var profit := float(ShanxiRules.tile_point(t) * 3) + float(HARD_TUNE["rinshanUpside"])
				if risk < profit:
					return {"tsumo": false, "tileId": -1, "declareTenpai": false, "ankan": -1, "kakan": mi}
		return {"tsumo": false, "tileId": engine.drawn_tile_id, "declareTenpai": false, "ankan": -1, "kakan": -1}

	# 未报听：普通打牌候选
	var seen: Array[bool] = []
	seen.resize(34)
	seen.fill(false)
	var cands: Array = []
	for tid_v in engine.hands[p]:
		var id := int(tid_v)
		var t := id >> 2
		if seen[t]:
			continue
		seen[t] = true
		var c13: Array[int] = []
		for i in range(34):
			c13.append(int(hand_counts[i]))
		c13[t] -= 1
		var ev := _state_score(c13, mlist, ctx)
		var def := _defense_cost(t, ctx, bool(ev["declare"]) or pl_tenpai)
		cands.append({"tileId": id, "t": t, "score": float(ev["score"]) - def, "declare": bool(ev["declare"])})
	cands.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["score"]) > float(b["score"])
	)
	var best: Dictionary = cands[0]

	# 暗杠 / 加杠
	for a in acts:
		var sa := str(a)
		if sa.begins_with("ankan:"):
			var t := int(sa.substr(6))
			var c10: Array[int] = []
			for i in range(34):
				c10.append(int(hand_counts[i]))
			c10[t] -= 4
			var nm: Array = mlist.duplicate(true)
			nm.append({"kind": "ankan", "start": t, "from": p})
			var ev2 := _state_score(c10, nm, ctx)
			var profit := float(ShanxiRules.tile_point(t) * 2 * 3)
			var score := float(ev2["score"]) + profit + float(HARD_TUNE["rinshanUpside"])
			if score > float(best["score"]):
				return {"tsumo": false, "tileId": -1, "declareTenpai": false, "ankan": t, "kakan": -1, "cands": cands}
		elif sa.begins_with("kakan:"):
			var mi := int(sa.substr(6))
			var mld: Dictionary = engine.melds[p][mi]
			var tiles: Array = mld.get("tiles", [])
			var t2: int = (int(tiles[0]) >> 2) if not tiles.is_empty() else 0
			var c13b: Array[int] = []
			for i in range(34):
				c13b.append(int(hand_counts[i]))
			c13b[t2] -= 1
			var ev3 := _state_score(c13b, mlist, ctx)
			var profit2 := float(ShanxiRules.tile_point(t2) * 3) + float(HARD_TUNE["rinshanUpside"])
			var risk2 := 0.0
			if ShanxiRules.tile_point(t2) >= int(rules.get("minChankanPoint", 6)):
				var mult: float = 3.0 if bool(rules.get("baoPai", true)) else 1.0
				for q in range(4):
					if q == p or not bool(ctx["oppTenpai"][q]):
						continue
					risk2 += _hazard_vs_opp(engine, q, t2, ctx) * float(HARD_TUNE["hazRonHus"]) * mult * float(HARD_TUNE["defenseScale"])
			var score2 := float(ev3["score"]) + profit2 - risk2
			if score2 > float(best["score"]):
				return {"tsumo": false, "tileId": -1, "declareTenpai": false, "ankan": -1, "kakan": mi, "cands": cands}
	return {"tsumo": false, "tileId": int(best["tileId"]), "declareTenpai": bool(best["declare"]), "ankan": -1, "kakan": -1, "cands": cands}

static func _hard_claim(engine: MatchEngine, p: int, opts: Dictionary) -> Dictionary:
	if bool(opts.get("can_ron", false)):
		return {"type": "ron"}
	if engine.is_riichi[p]:
		return {"type": "skip"}
	if engine.melds[p].size() >= 4:
		return {"type": "skip"}
	var mlist := ShanxiRules.meld_infos(engine.melds[p])
	var ctx := _build_ctx(engine, p, mlist)
	var rules: Dictionary = ctx["rules"]
	var hand_counts := ShanxiRules.counts34_from_ids(engine.hands[p])
	var pre := _state_score(hand_counts, mlist, ctx)
	var best_opt := "skip"
	var best_score: float = float(pre["score"])
	var tid: int = engine.last_discard_tile_id
	var t := tid >> 2

	var kinds: Array[String] = []
	if bool(opts.get("can_pon", false)):
		kinds.append("pon")
	if bool(opts.get("can_daiminkan", false)):
		kinds.append("minkan")
	for kind in kinds:
		var need: int = 2 if kind == "pon" else 3
		if int(hand_counts[t]) < need:
			continue
		var rest: Array[int] = []
		for i in range(34):
			rest.append(int(hand_counts[i]))
		rest[t] -= need
		var nm: Array = mlist.duplicate(true)
		nm.append({"kind": kind, "start": t, "from": p})
		var best_post := -1e9
		for d in range(34):
			if rest[d] == 0:
				continue
			rest[d] -= 1
			var ev := _state_score(rest, nm, ctx)
			var val := float(ev["score"]) - _defense_cost(d, ctx, bool(ev["declare"]))
			if val > best_post:
				best_post = val
			rest[d] += 1
		if best_post <= -1e9:
			continue
		var profit := float(ShanxiRules.tile_point(t) * 3) if kind == "minkan" else 0.0
		var score := best_post + profit
		var margin: float = float(HARD_TUNE["claimMargin"]) if kind == "pon" else 0.0
		if score > best_score + margin:
			best_score = score
			best_opt = "pon" if kind == "pon" else "daiminkan"
	return {"type": best_opt}

# ============================================================
# 旧版兼容桩（供未使用的 nn_ai_*.gd 静态解析）
# ============================================================

static func _choose_self_action_hard(engine: MatchEngine, seat: int, _acts = null, _profile = null) -> Dictionary:
	return choose_self_action(engine, seat, "hard", null)

static func _choose_claim_action_hard(engine: MatchEngine, seat: int, _opts = null, _profile = null) -> Dictionary:
	return choose_claim_action(engine, seat, "hard", null)

static func _score_placement_context(_engine, _seat) -> Dictionary:
	return {}

static func _build_defense_context(_engine, _seat) -> Dictionary:
	return {}