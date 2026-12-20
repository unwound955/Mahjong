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

# ============================================================
# v6 教师增强（hard_v3b）：只作用于 difficulty="hard_v3b"（不影响 hard_v3/master 旧路径）
# 参数可用环境变量 MAHJONG_V3B 覆盖（逗号分隔 key=value）做消融：
#   dang_all=1    已报听对手也用 DANG 放铳概率接管软威胁（统一口径）
#   coef=3.0      DANG 概率 → 防守成本增益
#   rankutil=1    顺位效用：领先更保守/落后更激进（0.45 斜率替代 0.35）
#   defscale=0    覆盖 defenseScale（0=不覆盖）
#   haz=0         覆盖 hazRonHus（0=不覆盖）
# ============================================================
static var _v3b_active: bool = false
static var _v3b_cfg_cache: Dictionary = {}
static var _v3b_cfg_loaded: bool = false
# P2a 轻量重排（仅 difficulty="master_p2a" 激活；bench 配对对照用）：
#   NN logits 取 top-K（MAHJONG_P2A，默认 3）且在 logit 间隔 P2A_MARGIN 内、v3 评分在 NN_ADOPT_TOL 内的候选，
#   再按 v3 教师评分（含 DANG 风险/顺位）取最高。K=1 退化为原 argmax。
static var _p2a_active: bool = false
static var _p2a_k_cache: int = -1
# P2b 价值前瞻搜索（仅 difficulty="master_search" 激活；bench 配对对照用）：
#   NN top-K（MAHJONG_SEARCH_K 默认 3，间隔 P2A_MARGIN 内、规则容差内）候选逐个在引擎快照上执行，
#   用对手策略（MAHJONG_SEARCH_POL 默认 hard_v3）推进到己方下一次自回合或本局结束，用价值头 NnValue 评估；
#   最终排序分 = 价值效用 + BETA * (logit - 最高 logit)。价值头未加载时退化为 master。
const P2A_MARGIN := 2.0
static var _search_active: bool = false
static var _search_k_cache: int = -1
static var _search_beta_cache: float = NAN
static var _search_pol_cache: String = ""
static var search_calls: int = 0
static var search_candidates: int = 0
const NnValueRes = preload("res://src/core/nn_value.gd")
# P5-B 动作级 Q 头档位（difficulty="master_q"，仅实验/bench 用；master 原路径零改动）：
#   NN top-K（MAHJONG_Q_K 默认 3，间隔 P2A_MARGIN、规则容差 NN_ADOPT_TOL 同 P2a）候选内按
#   logit + ETA * A(s, slot) 排序，A 来自 QADV 动作级优势头（assets/ai/mahjong_qadv.bin）；未加载退化 master。
const NnQRes = preload("res://src/core/nn_q.gd")
static var _q_active: bool = false
static var _q_eta_cache: float = NAN
static var _q_k_cache: int = -1

static func _q_eta() -> float:
	if is_nan(_q_eta_cache):
		var s := OS.get_environment("MAHJONG_Q_ETA").strip_edges()
		_q_eta_cache = float(s) if s != "" else 2.0
	return _q_eta_cache

static func _q_topk() -> int:
	if _q_k_cache >= 0:
		return _q_k_cache
	var s := OS.get_environment("MAHJONG_Q_K").strip_edges()
	_q_k_cache = clampi(int(s), 2, 6) if s != "" else 3
	return _q_k_cache

static func _p2a_topk() -> int:
	if not _p2a_active:
		return 1
	if _p2a_k_cache >= 0:
		return _p2a_k_cache
	var s := OS.get_environment("MAHJONG_P2A").strip_edges().to_lower()
	_p2a_k_cache = 3
	if s != "" and s != "on" and s != "off":
		_p2a_k_cache = clampi(int(s), 1, 6)
	elif s == "off":
		_p2a_k_cache = 1
	return _p2a_k_cache

static func _search_topk() -> int:
	if _search_k_cache >= 0:
		return _search_k_cache
	var s := OS.get_environment("MAHJONG_SEARCH_K").strip_edges()
	_search_k_cache = clampi(int(s), 2, 6) if s != "" else 3
	return _search_k_cache

static func _search_beta() -> float:
	if is_nan(_search_beta_cache):
		var s := OS.get_environment("MAHJONG_SEARCH_BETA").strip_edges()
		_search_beta_cache = float(s) if s != "" else 0.12
	return _search_beta_cache

static func _search_rollout_pol() -> String:
	if _search_pol_cache == "":
		var s := OS.get_environment("MAHJONG_SEARCH_POL").strip_edges().to_lower()
		_search_pol_cache = s if s != "" else "hard_v3"
	return _search_pol_cache

## 终局效用：按当前分数排名的名次效用（与价值头 u=[1,0.25,-0.25,-1] 同口径）
static func _terminal_utility(m: MatchEngine, seat: int) -> float:
	var sc: Array = m.scores
	var better := 0
	for i in range(sc.size()):
		if i != seat and int(sc[i]) > int(sc[seat]):
			better += 1
	var u := [1.0, 0.25, -0.25, -1.0]
	return float(u[clampi(better, 0, 3)])

## 模拟推进到己方下一次自回合或本局结束。返回 "me" / "over" / "stuck" / "cap"
static func _sim_forward_until_my_turn(m: MatchEngine, me: int, max_steps: int = 160) -> String:
	var pol := _search_rollout_pol()
	for _st in range(max_steps):
		if m.phase == MatchEngine.Phase.ROUND_OVER or m.phase == MatchEngine.Phase.MATCH_OVER:
			return "over"
		if m.phase == MatchEngine.Phase.WAIT_SELF_ACTION:
			var s := m.turn_seat
			if s == me:
				return "me"
			var act := choose_self_action(m, s, pol, null)
			var done := false
			match str(act.get("action", "")):
				"tsumo":
					done = m.do_tsumo(s)
				"ankan":
					done = m.do_ankan(s, int(act.get("tile_type", -1)))
				"shouminkan":
					done = m.do_shouminkan(s, int(act.get("tile_id", -1)))
				_:
					done = m.do_discard(s, int(act.get("tile_id", -1)), bool(act.get("riichi", false)))
			if not done:
				return "stuck"
		elif m.phase == MatchEngine.Phase.WAIT_CLAIMS:
			var pending: Array = m.pending_claim_seats.duplicate()
			pending.sort_custom(func(a, b) -> bool: return m.get_claim_priority(int(a)) > m.get_claim_priority(int(b)))
			for sv in pending:
				var s2 := int(sv)
				if m.submitted_claims.has(s2):
					continue
				var dec := choose_claim_action(m, s2, pol, null)
				m.submit_claim(s2, dec)
				if m.phase == MatchEngine.Phase.ROUND_OVER or m.phase == MatchEngine.Phase.MATCH_OVER:
					break
		else:
			return "stuck"
	return "cap"

## 候选动作前瞻价值（不修改 engine 实况：快照 → 执行 → 推进 → 评估 → 回滚）
static func _lookahead_value(engine: MatchEngine, seat: int, slot: Dictionary) -> float:
	var snap := engine.snapshot()
	var action := str(slot.get("action", ""))
	var ok := false
	if action == "discard" or action == "riichi":
		var tid := int(slot.get("tile_id", -1))
		if tid < 0:
			for h in engine.hands[seat]:
				if (int(h) >> 2) == int(slot.get("tile_type", -1)):
					tid = int(h)
					break
		if tid >= 0:
			ok = engine.do_discard(seat, tid, action == "riichi")
	elif action == "ankan":
		ok = engine.do_ankan(seat, int(slot.get("tile_type", -1)))
	elif action == "shouminkan":
		var tid2 := int(slot.get("tile_id", -1))
		if tid2 < 0:
			for h in engine.hands[seat]:
				if (int(h) >> 2) == int(slot.get("tile_type", -1)):
					tid2 = int(h)
					break
		if tid2 >= 0:
			ok = engine.do_shouminkan(seat, tid2)
	var v := NAN
	if ok:
		var res := _sim_forward_until_my_turn(engine, seat)
		if res == "over":
			v = _terminal_utility(engine, seat)
		elif res == "me":
			var feats := NnFeatures.encode_v3(engine, seat)
			v = NnValueRes.expected_utility(feats)
	engine.restore(snap)
	return v

static func _v3b_cfg() -> Dictionary:
	if _v3b_cfg_loaded:
		return _v3b_cfg_cache
	_v3b_cfg_loaded = true
	var c := {"dang_all": 1, "coef": 3.0, "rankutil": 1, "defscale": 0.0, "haz": 0.0}
	var s := OS.get_environment("MAHJONG_V3B").strip_edges()
	if s != "" and s != "default":
		for tok in s.split(",", false):
			var kv := str(tok).strip_edges().split("=", true, 1)
			if kv.size() == 2:
				c[kv[0]] = float(kv[1])
	_v3b_cfg_cache = c
	return c

static func v3b_reset_cfg() -> void:
	_v3b_cfg_loaded = false
	_v3b_cfg_cache = {}

static func _v3b_tunes() -> Dictionary:
	# 教师档位参数覆盖（仅在 hard_v3b 激活时生效）
	var t := {"defScale": 0.0, "hazRonHus": 0.0}
	if _v3b_active:
		var c := _v3b_cfg()
		t["defScale"] = float(c.get("defscale", 0.0))
		t["hazRonHus"] = float(c.get("haz", 0.0))
	return t

## 采样器用：以 hard_v3b（v6 教师增强）口径计算 v3 教师评分表
static func v3b_self_action_scores(engine, seat: int, prof) -> Array:
	var prev_b := _v3b_active
	_v3b_active = true
	var r: Array = v3_self_action_scores(engine, seat, prof)
	_v3b_active = prev_b
	return r

static func v3b_claim_scores(engine, seat: int, opts: Dictionary, prof) -> Dictionary:
	var prev_b := _v3b_active
	_v3b_active = true
	var r: Dictionary = v3_claim_scores(engine, seat, opts, prof)
	_v3b_active = prev_b
	return r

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

static func choose_self_action(engine: MatchEngine, seat: int, difficulty: String, profile = null) -> Dictionary:
	var dl := difficulty.to_lower()
	var prof = _active_profile(profile)
	# master_alt：仅 bench_ai 对照用（备用权重槽加载另一份 KDN3）；未加载时回退主档 master
	if dl == "master_alt":
		if NnAiKoudian.is_alt_kdn3():
			return _slot_to_public(_master_turn_slot(engine, seat, prof, true), engine, seat)
		dl = "master"
	# v3 档位：v3 教师直接贪心（不报听 / 读牌软威胁 / 顺位防守）
	if dl == "hard_v3b":
		var prev_b := _v3b_active
		_v3b_active = true
		var slot_b := _v3_greedy_slot(engine, seat, prof)
		_v3b_active = prev_b
		return _slot_to_public(slot_b, engine, seat)
	if dl == "hard_v3" or dl == "v3":
		return _slot_to_public(_v3_greedy_slot(engine, seat, prof), engine, seat)
	# master：KDN3（v3 特征）在场时走全动作 NN 仲裁闭环（自回合 136 槽 + 鸣牌 3 槽）
	if dl == "master_p2a" and NnAiKoudian.is_kdn3():
		var prev_p := _p2a_active
		_p2a_active = true
		var slot_p := _master_turn_slot(engine, seat, prof)
		_p2a_active = prev_p
		return _slot_to_public(slot_p, engine, seat)
	if dl == "master_search" and NnAiKoudian.is_kdn3():
		var prev_s := _search_active
		_search_active = NnValueRes.is_loaded()
		var slot_s := _master_turn_slot(engine, seat, prof)
		_search_active = prev_s
		return _slot_to_public(slot_s, engine, seat)
	if dl == "master_q" and NnAiKoudian.is_kdn3():
		var prev_q := _q_active
		_q_active = NnQRes.is_loaded()
		var slot_qq := _master_turn_slot(engine, seat, prof)
		_q_active = prev_q
		return _slot_to_public(slot_qq, engine, seat)
	if dl == "master" and NnAiKoudian.is_kdn3():
		return _slot_to_public(_master_turn_slot(engine, seat, prof), engine, seat)
	var lvl := _level(difficulty)
	var d: Dictionary
	if lvl == "hard":
		d = _hard_turn(engine, seat, prof)
		# master 档（KDNN v1 回退路径）：硬档评分打底 + 神经网络仲裁（只在接近平手的候选里改判，
		# 保证网络永远不会挑评分明显更差的牌；胡/杠/报听仍由规则与启发式判断）
		if dl == "master" and not bool(d.get("tsumo", false)) \
				and int(d.get("ankan", -1)) < 0 and int(d.get("kakan", -1)) < 0 \
				and NnAiKoudian.is_loaded() and NnAiKoudian.loaded_version() == 1:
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
		# 陪玩层：角色 ai_profile 的 dama_bias / riichi_aggression（默认权重与传 null 时逐位一致）
		if prof != null and not bool(d.get("tsumo", false)):
			d = _profile_turn_adjust(engine, seat, d, prof)
	else:
		d = _easy_normal_turn(engine, seat, lvl, prof)
	# 陪玩层：温度采样 / 拟人失误率（profile 未给出时原样返回）
	if prof != null:
		d = _profile_sample_turn(engine, seat, d, prof)
	return _pack_turn(engine, seat, d)

static func choose_claim_action(engine: MatchEngine, seat: int, difficulty: String, profile = null) -> Dictionary:
	var dl := difficulty.to_lower()
	var prof = _active_profile(profile)
	var opts := engine.get_claim_options(seat)
	if not bool(opts.get("has_any", false)):
		return {"type": "skip"}
	if dl == "hard_v3b":
		var prev_b := _v3b_active
		_v3b_active = true
		var r_b := _v3_greedy_claim(engine, seat, opts, prof)
		_v3b_active = prev_b
		return r_b
	if dl == "hard_v3" or dl == "v3":
		return _v3_greedy_claim(engine, seat, opts, prof)
	if dl == "master_alt":
		if NnAiKoudian.is_alt_kdn3():
			return _master_claim_v3(engine, seat, opts, prof, true)
		dl = "master"
	if dl == "master_p2a" and NnAiKoudian.is_kdn3():
		var prev_p2 := _p2a_active
		_p2a_active = true
		var r_p2 := _master_claim_v3(engine, seat, opts, prof)
		_p2a_active = prev_p2
		return r_p2
	if (dl == "master" or dl == "master_search" or dl == "master_q") and NnAiKoudian.is_kdn3():
		return _master_claim_v3(engine, seat, opts, prof)
	var lvl := _level(difficulty)
	if lvl == "hard":
		return _hard_claim(engine, seat, opts, prof)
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

# ============================================================
# v2 回放分析：全动作统一评分表（只读接口，不改变 _hard_turn / _hard_claim 的既有决策）
#   自回合 136 槽：discard:t → t (0..33) / riichi:t → 34+t / ankan:t → 68+t / shouminkan:t → 102+t
#   鸣牌 3 槽：0 = skip，1 = pon，2 = daiminkan
# ============================================================

const SELF_SLOT_COUNT := 136
const CLAIM_SLOT_COUNT := 3
const SLOT_DISCARD_BASE := 0
const SLOT_RIICHI_BASE := 34
const SLOT_ANKAN_BASE := 68
const SLOT_SHOUMINKAN_BASE := 102
## 不报听分支与报听分支同牌时的最小强制间隔（保证「报听分 > 不报听分」）
const NO_RIICHI_MARGIN := 1.0

static func self_slot_index(action: String, tile_type: int) -> int:
	if tile_type < 0 or tile_type >= 34:
		return -1
	match action:
		"discard":
			return SLOT_DISCARD_BASE + tile_type
		"riichi":
			return SLOT_RIICHI_BASE + tile_type
		"ankan":
			return SLOT_ANKAN_BASE + tile_type
		"shouminkan":
			return SLOT_SHOUMINKAN_BASE + tile_type
	return -1

## 自回合全动作导师评分表（硬档口径，只读）。返回每个合法槽位一条：
##   {"key": "discard:5" / "riichi:5" / "ankan:12" / "shouminkan:3",
##    "action": ..., "tile_type": t, "tile_id": 代表牌 id, "score": float}
## 合法性 / 槽位与回放契约一致：
##   discard = engine.get_legal_discards(seat) 去重牌型（已报听且摸牌存在时只有摸到的那张）
##   riichi  = engine.get_self_actions(seat).riichi_discards 去重牌型（仅未报听）
##   ankan   = acts.ankan_types；shouminkan = acts.shouminkan_tiles 的 tile_id>>2
## can_tsumo 为真（回放直接跳过）或不在自己的回合时返回空数组。
static func hard_self_action_scores(engine: MatchEngine, seat: int) -> Array:
	var out: Array = []
	if engine.phase != MatchEngine.Phase.WAIT_SELF_ACTION or engine.turn_seat != seat:
		return out
	if engine.can_tsumo(seat):
		return out
	var acts := engine.get_self_actions(seat)
	var mlist := ShanxiRules.meld_infos(engine.melds[seat])
	var ctx := _build_ctx(engine, seat, mlist)
	var rules: Dictionary = ctx["rules"]
	var hand_counts := ShanxiRules.counts34_from_ids(engine.hands[seat])
	var pl_tenpai: bool = engine.is_riichi[seat]

	# 合法出牌（去重牌型，保留首个代表牌 id）
	var rep_id := {}
	var order: Array[int] = []
	for tid_v in engine.get_legal_discards(seat):
		var id := int(tid_v)
		var tt := id >> 2
		if not rep_id.has(tt):
			rep_id[tt] = id
			order.append(tt)
	# 可报听牌型集合
	var riichi_set := {}
	if not pl_tenpai:
		for tid_v in acts.get("riichi_discards", []):
			var rt := int(tid_v) >> 2
			if rep_id.has(rt):
				riichi_set[rt] = true

	# 引擎允许报听、但 _eval_state 判定「无有效听口」（听口全过水/已无剩余；死听）的牌型：
	# 硬档启发式此时不宣告报听（按 1 向听代理分走普通出牌分支），所以这些牌的槽位要等所有
	# 普通候选分算完后再统一封顶，保证评分表 argmax 恒等于硬档实际动作。
	var deferred: Array = []
	for t in order:
		var c13: Array[int] = []
		for i in range(34):
			c13.append(int(hand_counts[i]))
		c13[t] -= 1
		var ev := _state_score(c13, mlist, ctx)
		if pl_tenpai:
			# 已报听：摸切（不改变听牌态，不包胡）
			var sc_t := float(ev["score"]) - _defense_cost(t, ctx, true)
			out.append({"key": "discard:%d" % t, "action": "discard", "tile_type": t, "tile_id": int(rep_id[t]), "score": sc_t})
			continue
		if bool(ev["declare"]):
			# 报听分支：与 _hard_turn 自动报听所走分支同式（听牌收益 − 按已报听计防守）
			var sc_r := float(ev["score"]) - _defense_cost(t, ctx, true)
			out.append({"key": "riichi:%d" % t, "action": "riichi", "tile_type": t, "tile_id": int(rep_id[t]), "score": sc_r})
			# 不报听分支：未报听不能胡，听牌也不算胡 → 按 sh=1 代理分（与 _eval_state 无可报听口时同口径），并保证严格低于报听分
			var saved_melds: Array = ctx["melds"]
			ctx["melds"] = mlist
			var proxy := _proxy_equity(c13, mlist.size(), mlist, ctx)
			ctx["melds"] = saved_melds
			var sc_nd := -SHANTEN_PENALTY + proxy - _defense_cost(t, ctx, false)
			if sc_nd >= sc_r:
				sc_nd = sc_r - NO_RIICHI_MARGIN
			out.append({"key": "discard:%d" % t, "action": "discard", "tile_type": t, "tile_id": int(rep_id[t]), "score": sc_nd})
		elif riichi_set.has(t):
			# 引擎认为可报听（有听口牌点 >= 6）但 _eval_state 不自动报（听口全被自己过水锁死/已无剩余 → 死听）：
			# 硬档把这张牌当普通出牌候选（不报听分支分 = ev.score − def(false)），延迟到循环后出槽。
			deferred.append({"t": t, "raw_d": float(ev["score"]) - _defense_cost(t, ctx, false)})
		else:
			var sc_d2 := float(ev["score"]) - _defense_cost(t, ctx, false)
			out.append({"key": "discard:%d" % t, "action": "discard", "tile_type": t, "tile_id": int(rep_id[t]), "score": sc_d2})

	# 暗杠
	for tv in acts.get("ankan_types", []):
		var t_a := int(tv)
		var c10: Array[int] = []
		for i in range(34):
			c10.append(int(hand_counts[i]))
		c10[t_a] -= 4
		var nm: Array = mlist.duplicate(true)
		nm.append({"kind": "ankan", "start": t_a, "from": seat})
		var ev2 := _state_score(c10, nm, ctx)
		var sc_a := float(ev2["score"]) + float(ShanxiRules.tile_point(t_a) * 2 * 3) + float(HARD_TUNE["rinshanUpside"])
		var rep_a := -1
		for h_tid in engine.hands[seat]:
			if (int(h_tid) >> 2) == t_a:
				rep_a = int(h_tid)
				break
		out.append({"key": "ankan:%d" % t_a, "action": "ankan", "tile_type": t_a, "tile_id": rep_a, "score": sc_a})

	# 加杠
	for tid_v in acts.get("shouminkan_tiles", []):
		var kid := int(tid_v)
		var t_k := kid >> 2
		var c13b: Array[int] = []
		for i in range(34):
			c13b.append(int(hand_counts[i]))
		c13b[t_k] -= 1
		var ev3 := _state_score(c13b, mlist, ctx)
		var profit2 := float(ShanxiRules.tile_point(t_k) * 3) + float(HARD_TUNE["rinshanUpside"])
		var risk2 := 0.0
		if ShanxiRules.tile_point(t_k) >= int(rules.get("minChankanPoint", 6)):
			# 已报听不包胡（与 _hard_turn 已报听分支同口径）；未报听按包胡 x3（与 _hard_turn 未报听分支同口径）
			var mult: float = 1.0 if pl_tenpai else (3.0 if bool(rules.get("baoPai", true)) else 1.0)
			for q in range(4):
				if q == seat or not bool(ctx["oppTenpai"][q]):
					continue
				risk2 += _hazard_vs_opp(engine, q, t_k, ctx) * float(HARD_TUNE["hazRonHus"]) * mult * float(HARD_TUNE["defenseScale"])
		var sc_k := float(ev3["score"]) + profit2 - risk2
		out.append({"key": "shouminkan:%d" % t_k, "action": "shouminkan", "tile_type": t_k, "tile_id": kid, "score": sc_k})

	# 死听牌型补槽：不报听分支 = 硬档普通出牌分 raw_d（≤ 硬档最高分 hard_best）；
	# 报听分支 = min(raw_d + NO_RIICHI_MARGIN, hard_best)，即「死听报听不优于硬档当前最优动作」，
	# 同牌报听分 ≥ 不报听分；极端情况下硬档本就选这张死听牌时二者并列（raw_d == hard_best）。
	if not deferred.is_empty():
		var hard_best := -INF
		for e in out:
			if float(e["score"]) > hard_best:
				hard_best = float(e["score"])
		for d in deferred:
			if float(d["raw_d"]) > hard_best:
				hard_best = float(d["raw_d"])
		for d in deferred:
			var t_d: int = int(d["t"])
			var raw_d: float = float(d["raw_d"])
			var sc_r3 := raw_d
			if raw_d < hard_best - 1e-6:
				sc_r3 = minf(raw_d + NO_RIICHI_MARGIN, hard_best)
			out.append({"key": "riichi:%d" % t_d, "action": "riichi", "tile_type": t_d, "tile_id": int(rep_id[t_d]), "score": sc_r3})
			out.append({"key": "discard:%d" % t_d, "action": "discard", "tile_type": t_d, "tile_id": int(rep_id[t_d]), "score": raw_d})
	return out

## 鸣牌三候选的硬档评分（只读，与 _hard_claim 共用同一段计算）：返回
##   {"scores": [skip, pon, daiminkan], "legal": [true, can_pon, can_daiminkan]}
## 非法/不存在的候选分数为 0.0（采样只对 legal 槽位计算评分差）。
static func hard_claim_scores(engine: MatchEngine, seat: int, opts: Dictionary) -> Dictionary:
	var legal: Array = [true, bool(opts.get("can_pon", false)), bool(opts.get("can_daiminkan", false))]
	var scores: Array = [0.0, -1e18, -1e18]
	if engine.is_riichi[seat] or engine.melds[seat].size() >= 4:
		# 已报听/4 副露：硬档只看过（回放不评估已报听者的鸣牌；4 副露时 opts 本身也不会给碰杠）
		return {"scores": scores, "legal": legal}
	var mlist := ShanxiRules.meld_infos(engine.melds[seat])
	var ctx := _build_ctx(engine, seat, mlist)
	var hand_counts := ShanxiRules.counts34_from_ids(engine.hands[seat])
	var pre := _state_score(hand_counts, mlist, ctx)
	scores[0] = float(pre["score"])
	var t: int = int(engine.last_discard_tile_id) >> 2
	var kinds: Array[String] = []
	if bool(legal[1]):
		kinds.append("pon")
	if bool(legal[2]):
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
		nm.append({"kind": kind, "start": t, "from": seat})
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
		if kind == "pon":
			scores[1] = best_post + profit
		else:
			scores[2] = best_post + profit
	return {"scores": scores, "legal": legal}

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

static func _easy_normal_turn(engine: MatchEngine, p: int, level: String, prof = null) -> Dictionary:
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
			score -= risk * 260.0 * (0.75 + 0.5 * _profile_defense_bias(prof))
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

static func _build_ctx(engine: MatchEngine, p: int, melds: Array, prof = null, v3: bool = false) -> Dictionary:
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
	var def_scale := float(HARD_TUNE["defenseScale"])
	if _v3b_active and float(_v3b_cfg().get("defscale", 0.0)) > 0.0:
		def_scale = float(_v3b_cfg()["defscale"])
	var flush_add := 0.0
	if prof != null and typeof(prof) == TYPE_DICTIONARY and not (prof as Dictionary).is_empty():
		var db := clampf(float((prof as Dictionary).get("defense_bias", 0.5)), 0.0, 1.0)
		def_scale *= (0.75 + 0.5 * db)
		flush_add = (clampf(float((prof as Dictionary).get("flush_weight", 0.3)), 0.0, 1.0) - 0.30) * 8.0
	var opp_prob: Array[float] = [0.0, 0.0, 0.0, 0.0]
	var ctx := {
		"m": engine, "p": p, "rules": rules, "visible": visible, "melds": melds,
		"drawsLeft": draws_left, "myDraws": my_draws, "unseen": unseen,
		"pT": p_t, "pR": p_t * float(HARD_TUNE["pRonRatio"]), "ronMult": ron_mult,
		"oppTenpai": opp_tenpai, "defScale": def_scale, "flushAdd": flush_add, "prof": prof, "v3": v3,
	}
	if v3:
		# 读牌：学习模型（WaitInference，缺模型回退启发式）给出每个对手的听牌概率与 34 牌型待牌危险度
		var bcfg := _v3b_cfg() if _v3b_active else {}
		var infer_riichi_b := _v3b_active and float(bcfg.get("dang_all", 1)) > 0
		var dtbl := WaitInference.danger_table(engine, p, infer_riichi_b)
		var dtp: Array = dtbl.get("tenpai", [])
		for q in range(4):
			if q != p:
				opp_prob[q] = float(dtp[q]) if q < dtp.size() else _opp_tenpai_prob(engine, q)
		var sit := _score_situation(engine, p)
		if _v3b_active and float(bcfg.get("rankutil", 1)) > 0:
			# 顺位效用：领先更保守、落后更激进（斜率由 0.35 提到 0.45，按领先归一化 −1..1）
			sit["defMult"] = 1.0 + 0.45 * float(sit["leadNorm"])
		def_scale *= float(sit["defMult"])
		ctx["defScale"] = def_scale
		ctx["oppTenpaiProb"] = opp_prob
		ctx["waitDanger"] = dtbl.get("waits", [])
		ctx["dangerLearned"] = bool(dtbl.get("learned", false))
		ctx["sit"] = sit
		if _v3b_active:
			ctx["dangCoef"] = maxf(0.01, float(bcfg.get("coef", 3.0)))
			ctx["dangAll"] = infer_riichi_b
			ctx["v3bHaz"] = float(_v3b_tunes()["hazRonHus"])
	return ctx

## 读牌：估计对手 q 当前已听牌的软概率 0..1（v4：优先走 WaitInference 学习模型；缺模型回退启发式）
static func _opp_tenpai_prob(engine: MatchEngine, q: int) -> float:
	return WaitInference.tenpai_prob(engine, q)

## 陪玩/UI 提示 API：座位 seat 视角下对三家的待牌推断（下家/对家/上家），返回 [{seat,text,tenpai_prob,wait_types,...}]
static func opponent_read(engine: MatchEngine, seat: int) -> Array:
	var out: Array = []
	for oi in range(1, 4):
		out.append(WaitInference.analyze_seat(engine, (seat + oi) % 4, seat))
	return out

## 陪玩/UI 提示 API：三家读牌中文短句（下家/对家/上家）
static func hint_opponent_waits(engine: MatchEngine, seat: int) -> Array[String]:
	return WaitInference.hint_lines(engine, seat)

## 分数 / 顺位形势（单局 4p_single：起始各 10000，杠分与和牌分即时变动）
##   lead > 0 领先 → defMult > 1（更保守）；落后 → defMult < 1（更积极）
static func _score_situation(engine: MatchEngine, seat: int) -> Dictionary:
	var my_sc: int = int(engine.scores[seat]) if seat < engine.scores.size() else 10000
	var max_other := -1000000000
	var sum_other := 0.0
	for q in range(4):
		if q == seat:
			continue
		var v: int = int(engine.scores[q]) if q < engine.scores.size() else 10000
		if v > max_other:
			max_other = v
		sum_other += float(v)
	var lead: int = my_sc - max_other
	var lead_norm := clampf(float(lead) / 4000.0, -1.0, 1.0)
	return {
		"lead": lead,
		"leadNorm": lead_norm,
		"diffAvg": float(my_sc) - sum_other / 3.0,
		"defMult": 1.0 + 0.35 * lead_norm,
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
			var o_t := 0.0
			if bool(ctx.get("v3", false)):
				# v3 读牌：未报听对手按软听牌概率计入威胁（已报听 = 1.0）
				var opp_prob: Array = ctx.get("oppTenpaiProb", [])
				for q in range(4):
					if q != p and q < opp_prob.size():
						o_t += float(opp_prob[q])
			else:
				for q in range(4):
					if q != p and bool(ctx["oppTenpai"][q]):
						o_t += 1.0
			var defense_frac := 1.0 - 0.10 * o_t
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
		eq += float(fl - int(HARD_TUNE["flushMin"]) + 1) * (float(HARD_TUNE["flushBias"]) + float(ctx.get("flushAdd", 0.0)))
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
	var def_sc: float = float(ctx.get("defScale", HARD_TUNE["defenseScale"]))
	var v3_def: bool = bool(ctx.get("v3", false))
	var wd: Array = ctx.get("waitDanger", []) if v3_def else []
	var haz: float = float(HARD_TUNE["hazRonHus"])
	if ctx.has("v3bHaz") and float(ctx["v3bHaz"]) > 0.0:
		haz = float(ctx["v3bHaz"])
	var coef: float = WaitInference.danger_prob_coef()
	if ctx.has("dangCoef"):
		coef = float(ctx["dangCoef"])
	var danger_all: bool = bool(ctx.get("dangAll", false))
	var min_ron: int = int(rules.get("minRonPoint", 6))
	for q in range(4):
		if q == p:
			continue
		if danger_all and q < wd.size() and wd[q] != null:
			# v6 教师增强：所有对手（含已报听）统一走 DANG/读牌概率表
			if ShanxiRules.tile_point(t) >= min_ron:
				var arr: PackedFloat32Array = wd[q]
				if t >= 0 and t < arr.size():
					var dp := float(arr[t])
					if dp > 0.0:
						cost += dp * haz * mult * def_sc * coef
			continue
		if bool(ctx["oppTenpai"][q]):
			var hz := _hazard_vs_opp(engine, q, t, ctx)
			if hz > 0.0:
				cost += hz * haz * mult * def_sc
			continue
		# v4：未报听对手按学习/启发式待牌概率给软威胁（已报听仍走上面的精确危险度）
		if v3_def and q < wd.size() and wd[q] != null:
			if ShanxiRules.tile_point(t) >= min_ron:
				var arr2: PackedFloat32Array = wd[q]
				if t >= 0 and t < arr2.size():
					var dp2 := float(arr2[t])
					if dp2 > 0.0:
						cost += dp2 * haz * mult * def_sc * coef
	return cost

static func _hard_turn(engine: MatchEngine, p: int, prof = null) -> Dictionary:
	if engine.can_tsumo(p):
		return {"tsumo": true, "tileId": engine.drawn_tile_id, "declareTenpai": false, "ankan": -1, "kakan": -1}
	var acts := _acts_strings(engine, p)
	var mlist := ShanxiRules.meld_infos(engine.melds[p])
	var ctx := _build_ctx(engine, p, mlist, prof)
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
						risk += _hazard_vs_opp(engine, q, t, ctx) * float(HARD_TUNE["hazRonHus"]) * float(ctx.get("defScale", HARD_TUNE["defenseScale"]))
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
					risk2 += _hazard_vs_opp(engine, q, t2, ctx) * float(HARD_TUNE["hazRonHus"]) * mult * float(ctx.get("defScale", HARD_TUNE["defenseScale"]))
			var score2 := float(ev3["score"]) + profit2 - risk2
			if score2 > float(best["score"]):
				return {"tsumo": false, "tileId": -1, "declareTenpai": false, "ankan": -1, "kakan": mi, "cands": cands}
	return {"tsumo": false, "tileId": int(best["tileId"]), "declareTenpai": bool(best["declare"]), "ankan": -1, "kakan": -1, "cands": cands}

static func _hard_claim(engine: MatchEngine, p: int, opts: Dictionary, prof = null) -> Dictionary:
	if bool(opts.get("can_ron", false)):
		return {"type": "ron"}
	if engine.is_riichi[p]:
		return {"type": "skip"}
	if engine.melds[p].size() >= 4:
		return {"type": "skip"}
	# 与 hard_claim_scores 共用同一段评分计算，保证采样标签与硬档决策一致
	var r := hard_claim_scores(engine, p, opts)
	var scores: Array = (r["scores"] as Array).duplicate()
	var legal: Array = r["legal"]
	# 陪玩层：鸣牌倾向（默认 call_tendency=0.45 → bonus 恰为 0，不改变旧行为）
	var bonus := _profile_call_bonus(prof)
	if bonus != 0.0:
		if bool(legal[1]):
			scores[1] = float(scores[1]) + bonus
		if bool(legal[2]):
			scores[2] = float(scores[2]) + bonus
	var best_opt := "skip"
	var best_score: float = float(scores[0])
	if bool(legal[1]):
		var margin: float = float(HARD_TUNE["claimMargin"])
		if float(scores[1]) > best_score + margin:
			best_score = float(scores[1])
			best_opt = "pon"
	if bool(legal[2]):
		if float(scores[2]) > best_score:
			best_score = float(scores[2])
			best_opt = "daiminkan"
	return {"type": best_opt}

# ============================================================
# v3：读牌软威胁 / 真实「不报听」价值 / 顺位管理 / 陪玩层 / master 全动作仲裁闭环
#   · v3_self_action_scores：136 槽统一评分（discard / riichi / ankan / shouminkan）
#       - 报听分支：立即宣告的听牌收益 − 已报听口径防守（包胡 ×1）
#       - 不报听分支：_deferred_tenpai_equity（观望一巡，可摸切报听或切牌改听）− 未报听口径防守（包胡 ×3）
#       - 读牌：_opp_tenpai_prob 软听牌概率进入听牌收益威胁折损与观望存活率
#       - 顺位：_score_situation 领先更保守 / 落后更积极
#   · v3_claim_scores：鸣牌 3 槽（skip / pon / daiminkan）
#   · master：KDN3 在场时 硬档 v3 评分打底 + 网络全动作 argmax（采纳需在 NN_ADOPT_TOL 内）
#   · hard_v3：只走 v3 教师贪心（诊断/对照档）
#   · 陪玩层：角色 ai_profile（call_tendency / defense_bias / flush_weight / dama_bias /
#     riichi_aggression）+ 可选键 temperature / blunder_rate / blunder_temp / style；profile 为 null 或默认权重时行为不变
# ============================================================

## 陪玩层（profile）解析：null / 空字典 / 不含任何风格键 → null（不启用）
static func _active_profile(profile) -> Variant:
	if profile == null or typeof(profile) != TYPE_DICTIONARY:
		return null
	var pd: Dictionary = profile
	if pd.is_empty():
		return null
	for k in ["call_tendency", "defense_bias", "flush_weight", "dama_bias", "riichi_aggression", "temperature", "blunder_rate", "style"]:
		if pd.has(k):
			return pd
	return null

static func _profile_defense_bias(prof) -> float:
	if prof == null:
		return 0.5
	return clampf(float((prof as Dictionary).get("defense_bias", 0.5)), 0.0, 1.0)

static func _profile_call_bonus(prof) -> float:
	if prof == null:
		return 0.0
	var ct := clampf(float((prof as Dictionary).get("call_tendency", 0.45)), 0.0, 1.0)
	return (ct - 0.45) * 12.0

static func _same_wait_list(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i in range(a.size()):
		if int(a[i]) != int(b[i]):
			return false
	return true

## 真实「不报听」价值：保持当前听牌但不宣告，下一巡再在「摸切报听（原听口）」与「切牌改听更优听口」间择优。
## 返回下一巡期望收益；对手软听牌概率越高（观望期间被截胡风险）、剩余巡目越少越不利。
static func _deferred_tenpai_equity(counts13: Array, waits: Array, ctx: Dictionary) -> float:
	var rules: Dictionary = ctx["rules"]
	var visible: Array = ctx["visible"]
	var p: int = ctx["p"]
	var my_draws: float = float(ctx["myDraws"])
	var next_draws := maxf(0.0, my_draws - 1.0)
	if next_draws <= 0.0:
		return 0.0
	var scale := next_draws / maxf(1e-6, my_draws)
	var ctx2: Dictionary = ctx.duplicate()
	ctx2["pT"] = float(ctx["pT"]) * scale
	ctx2["pR"] = float(ctx["pR"]) * scale
	# 选项 A：下一巡摸切报听（保持原听口），少一巡
	var base_next := _tenpai_equity(counts13, waits, ctx2)
	var meld_count: int = (ctx["melds"] as Array).size()
	var allow_k: bool = bool(rules.get("allowKokushi", false))
	var sum_val := 0.0
	var sum_rem := 0.0
	for x in range(34):
		var rem: int = 4 - int(visible[x])
		if rem <= 0 or int(counts13[x]) >= 4:
			continue
		sum_rem += float(rem)
		var best_next := base_next
		var c14: Array[int] = []
		for i in range(34):
			c14.append(int(counts13[i]))
		c14[x] += 1
		for d in range(34):
			if d == x or c14[d] <= 0:
				continue
			c14[d] -= 1
			if ShanxiRules.shanten(c14, meld_count, allow_k) == 0:
				var w2 := ShanxiRules.tenpai_waits(c14, meld_count, rules)
				if not w2.is_empty() and not _same_wait_list(w2, waits) \
						and ShanxiRules.can_declare_tenpai(w2, rules) and _has_valid_wait(w2, ctx):
					var e2 := _tenpai_equity(c14, w2, ctx2)
					if e2 > best_next:
						best_next = e2
			c14[d] += 1
		sum_val += float(rem) * best_next
	if sum_rem <= 0.0:
		return 0.0
	# 读牌折损：对手越可能已听 / 即将报听，观望期间被截胡概率越高
	var threat := 0.0
	var opp_prob: Array = ctx.get("oppTenpaiProb", [])
	for q in range(4):
		if q != p and q < opp_prob.size():
			threat += float(opp_prob[q])
	var survive := clampf(1.0 - 0.10 * threat, 0.55, 1.0)
	return (sum_val / sum_rem) * survive

## v3 自回合 136 槽统一评分表（只读；槽位口径与 v2 完全一致）
## 与 v2 hard_self_action_scores 的差别：
##   · 可报听牌型的 discard:t 不再是 −1000 代理分，而是真实「不报听」观望价值（可高于报听分）
##   · 死听牌型 riichi 严格低于同牌不报听
##   · ctx 为 v3 口径（对手软听牌概率 + 顺位防守系数 + 陪玩层风格）
static func v3_self_action_scores(engine: MatchEngine, seat: int, prof = null) -> Array:
	var out: Array = []
	if engine.phase != MatchEngine.Phase.WAIT_SELF_ACTION or engine.turn_seat != seat:
		return out
	if engine.can_tsumo(seat):
		return out
	var acts := engine.get_self_actions(seat)
	var mlist := ShanxiRules.meld_infos(engine.melds[seat])
	var ctx := _build_ctx(engine, seat, mlist, prof, true)
	var rules: Dictionary = ctx["rules"]
	var hand_counts := ShanxiRules.counts34_from_ids(engine.hands[seat])
	var pl_tenpai: bool = engine.is_riichi[seat]

	var rep_id := {}
	var order: Array[int] = []
	for tid_v in engine.get_legal_discards(seat):
		var id := int(tid_v)
		var tt := id >> 2
		if not rep_id.has(tt):
			rep_id[tt] = id
			order.append(tt)
	var riichi_set := {}
	if not pl_tenpai:
		for tid_v in acts.get("riichi_discards", []):
			var rt := int(tid_v) >> 2
			if rep_id.has(rt):
				riichi_set[rt] = true

	for t in order:
		var c13: Array[int] = []
		for i in range(34):
			c13.append(int(hand_counts[i]))
		c13[t] -= 1
		var ev := _state_score(c13, mlist, ctx)
		if pl_tenpai:
			var sc_t := float(ev["score"]) - _defense_cost(t, ctx, true)
			out.append({"key": "discard:%d" % t, "action": "discard", "tile_type": t, "tile_id": int(rep_id[t]), "score": sc_t})
			continue
		if bool(ev["declare"]):
			# 报听：立即宣告（sh=0，ev.score == equity）
			var sc_r := float(ev["equity"]) - _defense_cost(t, ctx, true)
			# 不报听：保持听牌观望一巡（未报听放铳按包胡 ×3 计防守）
			var waits := ShanxiRules.tenpai_waits(c13, mlist.size(), rules)
			var defer_eq := _deferred_tenpai_equity(c13, waits, ctx)
			var sc_d := defer_eq - _defense_cost(t, ctx, false)
			out.append({"key": "riichi:%d" % t, "action": "riichi", "tile_type": t, "tile_id": int(rep_id[t]), "score": sc_r})
			out.append({"key": "discard:%d" % t, "action": "discard", "tile_type": t, "tile_id": int(rep_id[t]), "score": sc_d})
		elif riichi_set.has(t):
			# 死听（听口全过水 / 已无剩余）：报听无收益且锁死摸切 → 严格劣于不报听
			var raw_d := float(ev["score"]) - _defense_cost(t, ctx, false)
			out.append({"key": "riichi:%d" % t, "action": "riichi", "tile_type": t, "tile_id": int(rep_id[t]), "score": raw_d - 1.0})
			out.append({"key": "discard:%d" % t, "action": "discard", "tile_type": t, "tile_id": int(rep_id[t]), "score": raw_d})
		else:
			var sc_d2 := float(ev["score"]) - _defense_cost(t, ctx, false)
			out.append({"key": "discard:%d" % t, "action": "discard", "tile_type": t, "tile_id": int(rep_id[t]), "score": sc_d2})

	# 暗杠
	for tv in acts.get("ankan_types", []):
		var t_a := int(tv)
		var c10: Array[int] = []
		for i in range(34):
			c10.append(int(hand_counts[i]))
		c10[t_a] -= 4
		var nm: Array = mlist.duplicate(true)
		nm.append({"kind": "ankan", "start": t_a, "from": seat})
		var ev2 := _state_score(c10, nm, ctx)
		var sc_a := float(ev2["score"]) + float(ShanxiRules.tile_point(t_a) * 2 * 3) + float(HARD_TUNE["rinshanUpside"])
		var rep_a := -1
		for h_tid in engine.hands[seat]:
			if (int(h_tid) >> 2) == t_a:
				rep_a = int(h_tid)
				break
		out.append({"key": "ankan:%d" % t_a, "action": "ankan", "tile_type": t_a, "tile_id": rep_a, "score": sc_a})

	# 加杠
	var def_sc: float = float(ctx.get("defScale", HARD_TUNE["defenseScale"]))
	for tid_v in acts.get("shouminkan_tiles", []):
		var kid := int(tid_v)
		var t_k := kid >> 2
		var c13b: Array[int] = []
		for i in range(34):
			c13b.append(int(hand_counts[i]))
		c13b[t_k] -= 1
		var ev3 := _state_score(c13b, mlist, ctx)
		var profit2 := float(ShanxiRules.tile_point(t_k) * 3) + float(HARD_TUNE["rinshanUpside"])
		var risk2 := 0.0
		if ShanxiRules.tile_point(t_k) >= int(rules.get("minChankanPoint", 6)):
			var mult: float = 1.0 if pl_tenpai else (3.0 if bool(rules.get("baoPai", true)) else 1.0)
			for q in range(4):
				if q == seat or not bool(ctx["oppTenpai"][q]):
					continue
				risk2 += _hazard_vs_opp(engine, q, t_k, ctx) * float(HARD_TUNE["hazRonHus"]) * mult * def_sc
		var sc_k := float(ev3["score"]) + profit2 - risk2
		out.append({"key": "shouminkan:%d" % t_k, "action": "shouminkan", "tile_type": t_k, "tile_id": kid, "score": sc_k})
	return out

## v3 鸣牌评分（skip / pon / daiminkan），与 hard_claim_scores 同结构，但用 v3 ctx（读牌 + 顺位 + 陪玩层）
static func v3_claim_scores(engine: MatchEngine, seat: int, opts: Dictionary, prof = null) -> Dictionary:
	var legal: Array = [true, bool(opts.get("can_pon", false)), bool(opts.get("can_daiminkan", false))]
	var scores: Array = [0.0, -1e18, -1e18]
	if engine.is_riichi[seat] or engine.melds[seat].size() >= 4:
		return {"scores": scores, "legal": legal}
	var mlist := ShanxiRules.meld_infos(engine.melds[seat])
	var ctx := _build_ctx(engine, seat, mlist, prof, true)
	var hand_counts := ShanxiRules.counts34_from_ids(engine.hands[seat])
	var pre := _state_score(hand_counts, mlist, ctx)
	scores[0] = float(pre["score"])
	var t: int = int(engine.last_discard_tile_id) >> 2
	var kinds: Array[String] = []
	if bool(legal[1]):
		kinds.append("pon")
	if bool(legal[2]):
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
		nm.append({"kind": kind, "start": t, "from": seat})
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
		if kind == "pon":
			scores[1] = best_post + profit
		else:
			scores[2] = best_post + profit
	# 陪玩层：鸣牌倾向（call_tendency 默认 0.45 → bonus 恰为 0）
	var bonus := _profile_call_bonus(prof)
	if bonus != 0.0:
		if bool(legal[1]):
			scores[1] = float(scores[1]) + bonus
		if bool(legal[2]):
			scores[2] = float(scores[2]) + bonus
	return {"scores": scores, "legal": legal}

static func _slot_to_public(slot: Dictionary, engine: MatchEngine = null, seat: int = -1) -> Dictionary:
	if slot.is_empty():
		return {"action": "skip"}
	var a := str(slot.get("action", "discard"))
	var t := int(slot.get("tile_type", -1))
	if a == "tsumo":
		return {"action": "tsumo"}
	if a == "ankan":
		return {"action": "ankan", "tile_type": t}
	if a == "shouminkan":
		return {"action": "shouminkan", "tile_id": int(slot.get("tile_id", -1))}
	if a == "shouminkan_kakan":
		var tid := -1
		if engine != null and seat >= 0:
			tid = engine.kakan_tile_id(seat, int(slot.get("kakan", -1)))
		return {"action": "shouminkan", "tile_id": tid}
	if a == "riichi":
		return {"action": "discard", "tile_id": int(slot.get("tile_id", -1)), "riichi": true}
	return {"action": "discard", "tile_id": int(slot.get("tile_id", -1)), "riichi": false}

static func _slot_argmax(slots: Array) -> Dictionary:
	if slots.is_empty():
		return {}
	var best: Dictionary = slots[0]
	for e in slots:
		if float(e["score"]) > float(best["score"]):
			best = e
	return best

## hard_v3 档自回合：v3 教师 argmax（含真实不报听选择）
static func _v3_greedy_slot(engine: MatchEngine, seat: int, prof) -> Dictionary:
	if engine.can_tsumo(seat):
		return {"action": "tsumo"}
	var slots := v3_self_action_scores(engine, seat, prof)
	if slots.is_empty():
		return _slot_from_turn(_hard_turn(engine, seat, prof))
	return _slot_argmax(slots)

static func _slot_from_turn(d: Dictionary) -> Dictionary:
	if bool(d.get("tsumo", false)):
		return {"action": "tsumo"}
	if int(d.get("ankan", -1)) >= 0:
		return {"action": "ankan", "tile_type": int(d["ankan"])}
	if int(d.get("kakan", -1)) >= 0:
		return {"action": "shouminkan_kakan", "kakan": int(d["kakan"])}
	return {"action": "riichi" if bool(d.get("declareTenpai", false)) else "discard", "tile_id": int(d.get("tileId", -1)), "tile_type": int(d.get("tileId", -1)) >> 2}

## master 档（KDN3）：v3 教师评分打底 + 网络 136 槽全动作 argmax；网络首选需在 NN_ADOPT_TOL 内才采纳
static func _master_turn_slot(engine: MatchEngine, seat: int, prof, alt: bool = false) -> Dictionary:
	if engine.can_tsumo(seat):
		return {"action": "tsumo"}
	var slots := v3_self_action_scores(engine, seat, prof)
	if slots.is_empty():
		return _slot_from_turn(_hard_turn(engine, seat, prof))
	var by_slot := {}
	var mask := PackedByteArray()
	mask.resize(SELF_SLOT_COUNT)
	mask.fill(0)
	var best_slot := -1
	var best_sc := -INF
	for e in slots:
		var idx := self_slot_index(str(e["action"]), int(e["tile_type"]))
		if idx < 0:
			continue
		by_slot[idx] = e
		mask[idx] = 1
		var sc := float(e["score"])
		if sc > best_sc:
			best_sc = sc
			best_slot = idx
	if best_slot < 0:
		return _slot_from_turn(_hard_turn(engine, seat, prof))
	var pick := best_slot
	var feats := NnFeatures.encode_v3(engine, seat)
	var logits := NnAiKoudian.predict_logits_alt(feats, mask) if alt else NnAiKoudian.predict_logits(feats, mask)
	if logits.size() == SELF_SLOT_COUNT:
		# ② 不报听校准：训练脚本在留出集上扫出的报听组 logit 偏置（写入 KDN3 头保留字段；规则/旧文件为 0）
		var dama_bias := NnAiKoudian.alt_dama_logit_bias() if alt else NnAiKoudian.dama_logit_bias()
		var cands: Array = []
		for k in range(SELF_SLOT_COUNT):
			if int(mask[k]) <= 0:
				continue
			var lg := float(logits[k])
			if k >= SLOT_RIICHI_BASE and k < SLOT_ANKAN_BASE:
				lg += dama_bias
			cands.append([lg, k])
		cands.sort_custom(func(a, b): return float(a[0]) > float(b[0]))
		if not cands.is_empty():
			var p2k := _p2a_topk() if _p2a_active else (_q_topk() if _q_active else (_search_topk() if _search_active else 1))
			if p2k > 1:
				# P2a/P2b/P5 候选池：NN top-K（间隔 P2A_MARGIN 内、规则容差内）
				var top_lg := float(cands[0][0])
				var pool: Array = []
				for c in cands:
					if pool.size() >= p2k:
						break
					if float(c[0]) < top_lg - P2A_MARGIN:
						break
					var kk := int(c[1])
					if by_slot.has(kk) and best_sc - float((by_slot[kk] as Dictionary)["score"]) <= NN_ADOPT_TOL:
						pool.append(c)
				if not pool.is_empty():
					var q_adv := NnQRes.advantage(feats) if (_q_active and pool.size() > 1) else PackedFloat32Array()
					if q_adv.size() == SELF_SLOT_COUNT:
						# P5-B：动作级优势头重排（logit + ETA * A(s,slot)）
						var eta := _q_eta()
						var bq := int(pool[0][1])
						var bvq := -INF
						for cq in pool:
							var kq := int(cq[1])
							var scq := float(cq[0]) + eta * float(q_adv[kq])
							if scq > bvq:
								bvq = scq
								bq = kq
						pick = bq
					elif _search_active and pool.size() > 1:
						# P2b：逐个候选快照前瞻 → 价值头效用 + BETA * logit 差，取最大
						var beta := _search_beta()
						search_calls += 1
						var bp := int(pool[0][1])
						var bv := -INF
						for c2 in pool:
							var kk2 := int(c2[1])
							search_candidates += 1
							var v := _lookahead_value(engine, seat, by_slot[kk2])
							if is_nan(v):
								continue
							var combo := v + beta * (float(c2[0]) - top_lg)
							if combo > bv:
								bv = combo
								bp = kk2
						pick = bp
					else:
						# P2a：按 v3 教师评分重排取最高
						var bp2 := int(pool[0][1])
						var bs := -INF
						for c3 in pool:
							var kk3 := int(c3[1])
							var sc2 := float((by_slot[kk3] as Dictionary)["score"])
							if sc2 > bs:
								bs = sc2
								bp2 = kk3
						pick = bp2
			else:
				var nn_slot := int(cands[0][1])
				if by_slot.has(nn_slot) and best_sc - float((by_slot[nn_slot] as Dictionary)["score"]) <= NN_ADOPT_TOL:
					pick = nn_slot
	# 陪玩层：dama_bias / riichi_aggression（在 v3 槽位上按风格比较报听 vs 不报听分支）
	if prof != null:
		pick = _profile_slot_pick(slots, by_slot, pick, prof)
	return by_slot[pick]

static func _v3_greedy_claim(engine: MatchEngine, seat: int, opts: Dictionary, prof) -> Dictionary:
	if bool(opts.get("can_ron", false)):
		return {"type": "ron"}
	if engine.is_riichi[seat] or engine.melds[seat].size() >= 4:
		return {"type": "skip"}
	var r := v3_claim_scores(engine, seat, opts, prof)
	var scores: Array = r["scores"]
	var legal: Array = r["legal"]
	var pick := 0
	var best_sc := float(scores[0])
	if bool(legal[1]) and float(scores[1]) > best_sc:
		best_sc = float(scores[1])
		pick = 1
	if bool(legal[2]) and float(scores[2]) > best_sc:
		best_sc = float(scores[2])
		pick = 2
	if prof != null:
		var sp := _profile_sample_claim(scores, legal, pick, prof)
		if sp >= 0:
			pick = sp
	return {"type": ["skip", "pon", "daiminkan"][pick]}

## master 档鸣牌（KDN3）：v3 鸣牌评分打底 + 鸣牌 head（3 槽）仲裁，采纳需在 NN_ADOPT_TOL 内
static func _master_claim_v3(engine: MatchEngine, seat: int, opts: Dictionary, prof, alt: bool = false) -> Dictionary:
	if bool(opts.get("can_ron", false)):
		return {"type": "ron"}
	if engine.is_riichi[seat] or engine.melds[seat].size() >= 4:
		return {"type": "skip"}
	var r := v3_claim_scores(engine, seat, opts, prof)
	var scores: Array = r["scores"]
	var legal: Array = r["legal"]
	var pick := 0
	var best_sc := float(scores[0])
	if bool(legal[1]) and float(scores[1]) > best_sc:
		best_sc = float(scores[1])
		pick = 1
	if bool(legal[2]) and float(scores[2]) > best_sc:
		best_sc = float(scores[2])
		pick = 2
	var mask := PackedByteArray()
	mask.resize(CLAIM_SLOT_COUNT)
	mask[0] = 1
	mask[1] = 1 if bool(legal[1]) else 0
	mask[2] = 1 if bool(legal[2]) else 0
	var cfeats := NnFeatures.encode_claim_v3(engine, seat)
	var logits := NnAiKoudian.predict_claim_logits_alt(cfeats, mask) if alt else NnAiKoudian.predict_claim_logits(cfeats, mask)
	if logits.size() == CLAIM_SLOT_COUNT:
		var cc: Array = []
		for k in range(CLAIM_SLOT_COUNT):
			if int(mask[k]) > 0:
				cc.append([float(logits[k]), k])
		cc.sort_custom(func(a, b): return float(a[0]) > float(b[0]))
		if not cc.is_empty():
			var p2kc := _p2a_topk()
			var np := -1
			if p2kc > 1:
				var top_c := float(cc[0][0])
				var poolc: Array = []
				for c in cc:
					if poolc.size() >= p2kc or float(c[0]) < top_c - P2A_MARGIN:
						break
					var kc := int(c[1])
					if bool(legal[kc]) and best_sc - float(scores[kc]) <= NN_ADOPT_TOL:
						poolc.append(kc)
				if not poolc.is_empty():
					np = int(poolc[0])
					var bs2 := -INF
					for kc in poolc:
						if float(scores[kc]) > bs2:
							bs2 = float(scores[kc])
							np = int(kc)
			else:
				np = int(cc[0][1])
			if np >= 0 and best_sc - float(scores[np]) <= NN_ADOPT_TOL:
				pick = np
	if prof != null:
		var sp := _profile_sample_claim(scores, legal, pick, prof)
		if sp >= 0:
			pick = sp
	return {"type": ["skip", "pon", "daiminkan"][pick]}

## 陪玩层：dama_bias / riichi_aggression。仅当角色权重偏离默认（0.20 / 0.60）时在 v3 槽位上重选报听 vs 不报听
static func _profile_slot_pick(slots: Array, by_slot: Dictionary, pick: int, prof) -> int:
	var pd: Dictionary = prof
	var dama := clampf(float(pd.get("dama_bias", 0.20)), 0.0, 1.0)
	var aggr := clampf(float(pd.get("riichi_aggression", 0.60)), 0.0, 1.0)
	if absf(dama - 0.20) < 1e-6 and absf(aggr - 0.60) < 1e-6:
		return pick
	if not by_slot.has(pick):
		return pick
	var cur: Dictionary = by_slot[pick]
	if str(cur["action"]) != "riichi":
		return pick
	var t := int(cur["tile_type"])
	var disc_slot := -1
	for e in slots:
		if str(e["action"]) == "discard" and int(e["tile_type"]) == t:
			disc_slot = self_slot_index("discard", t)
			break
	if disc_slot < 0 or not by_slot.has(disc_slot):
		return pick
	var sc_r := float(cur["score"])
	var sc_d := float((by_slot[disc_slot] as Dictionary)["score"])
	if sc_d + 4.0 * dama > sc_r + 4.0 * (aggr - 0.60):
		return disc_slot
	return pick

## 陪玩层：仅针对硬档 _hard_turn 的返回字典做 dama_bias / riichi_aggression 调整
static func _profile_turn_adjust(engine: MatchEngine, seat: int, d: Dictionary, prof) -> Dictionary:
	var pd: Dictionary = prof
	var dama := clampf(float(pd.get("dama_bias", 0.20)), 0.0, 1.0)
	var aggr := clampf(float(pd.get("riichi_aggression", 0.60)), 0.0, 1.0)
	if absf(dama - 0.20) < 1e-6 and absf(aggr - 0.60) < 1e-6:
		return d
	if bool(d.get("tsumo", false)) or int(d.get("ankan", -1)) >= 0 or int(d.get("kakan", -1)) >= 0:
		return d
	if not bool(d.get("declareTenpai", false)):
		return d
	var slots := v3_self_action_scores(engine, seat, prof)
	if slots.is_empty():
		return d
	var tid := int(d.get("tileId", -1))
	var t := tid >> 2
	var sc_r := -INF
	var sc_d := -INF
	var disc_slot: Dictionary = {}
	for e in slots:
		if int(e["tile_type"]) != t:
			continue
		if str(e["action"]) == "riichi":
			sc_r = float(e["score"])
		elif str(e["action"]) == "discard":
			sc_d = float(e["score"])
			disc_slot = e
	if sc_r == -INF or sc_d == -INF:
		return d
	if sc_d + 4.0 * dama > sc_r + 4.0 * (aggr - 0.60):
		return {"tsumo": false, "tileId": int(disc_slot["tile_id"]), "declareTenpai": false, "ankan": -1, "kakan": -1}
	return d

static func _weighted_pick(weights: Array) -> int:
	var tot := 0.0
	for w in weights:
		tot += float(w)
	if tot <= 0.0:
		return 0
	var r := randf() * tot
	var acc := 0.0
	for i in range(weights.size()):
		acc += float(weights[i])
		if r <= acc:
			return i
	return weights.size() - 1

static func _turn_from_cand(c: Dictionary) -> Dictionary:
	return {"tsumo": false, "tileId": int(c["tileId"]), "declareTenpai": bool(c.get("declare", false)), "ankan": -1, "kakan": -1}

## 陪玩层：温度采样 / 拟人失误（profile 可选键 temperature / blunder_rate / blunder_temp；缺省 0 = 不启用）
static func _profile_sample_turn(engine: MatchEngine, seat: int, d: Dictionary, prof) -> Dictionary:
	var pd: Dictionary = prof
	var temp := maxf(0.0, float(pd.get("temperature", 0.0)))
	var blunder := clampf(float(pd.get("blunder_rate", 0.0)), 0.0, 1.0)
	if temp <= 0.0 and blunder <= 0.0:
		return d
	if bool(d.get("tsumo", false)) or int(d.get("ankan", -1)) >= 0 or int(d.get("kakan", -1)) >= 0:
		return d
	var cands: Array = d.get("cands", [])
	if cands.size() < 2:
		return d
	var best_sc := float(cands[0]["score"])
	if blunder > 0.0 and randf() < blunder:
		# 拟人失误：在最优之外、且评分差不离谱（≥ −60 分）的候选里按 softmax(Δ/温度) 抽一个
		var bt := maxf(1.0, float(pd.get("blunder_temp", 12.0)))
		var ws: Array = []
		var idxs: Array = []
		for i in range(1, cands.size()):
			var dsc := float(cands[i]["score"]) - best_sc
			if dsc >= -60.0:
				ws.append(exp(dsc / bt))
				idxs.append(i)
		if not idxs.is_empty():
			return _turn_from_cand(cands[int(idxs[_weighted_pick(ws)])])
		return d
	if temp > 0.0:
		var ts := maxf(0.05, temp * 4.0)
		var ws2: Array = []
		for c in cands:
			ws2.append(exp((float(c["score"]) - best_sc) / ts))
		return _turn_from_cand(cands[_weighted_pick(ws2)])
	return d

## 陪玩层：鸣牌温度采样 / 拟人失误；返回 -1 表示不改
static func _profile_sample_claim(scores: Array, legal: Array, best_pick: int, prof) -> int:
	var pd: Dictionary = prof
	var temp := maxf(0.0, float(pd.get("temperature", 0.0)))
	var blunder := clampf(float(pd.get("blunder_rate", 0.0)), 0.0, 1.0)
	if temp <= 0.0 and blunder <= 0.0:
		return -1
	var lgl: Array = []
	for k in range(3):
		if bool(legal[k]) and is_finite(float(scores[k])):
			lgl.append(k)
	if lgl.size() < 2:
		return -1
	var best_sc := -INF
	for k in lgl:
		if float(scores[k]) > best_sc:
			best_sc = float(scores[k])
	if blunder > 0.0 and randf() < blunder:
		var bt := maxf(1.0, float(pd.get("blunder_temp", 12.0)))
		var ws: Array = []
		var ks: Array = []
		for k in lgl:
			if k == best_pick:
				continue
			var dsc := float(scores[k]) - best_sc
			if dsc >= -80.0:
				ws.append(exp(dsc / bt))
				ks.append(k)
		if not ks.is_empty():
			return int(ks[_weighted_pick(ws)])
		return -1
	if temp > 0.0:
		var ts := maxf(0.05, temp * 4.0)
		var ws2: Array = []
		for k in lgl:
			ws2.append(exp((float(scores[k]) - best_sc) / ts))
		return int(lgl[_weighted_pick(ws2)])
	return -1

# ============================================================
# 旧版兼容桩（供未使用的 nn_ai_*.gd 静态解析）
# ============================================================

static func _choose_self_action_hard(engine: MatchEngine, seat: int, _acts = null, _profile = null) -> Dictionary:
	return choose_self_action(engine, seat, "hard", null)

static func _choose_claim_action_hard(engine: MatchEngine, seat: int, _opts = null, _profile = null) -> Dictionary:
	return choose_claim_action(engine, seat, "hard", null)

static func _score_placement_context(engine, seat) -> Dictionary:
	# 供旧 NN（nn_ai_4p / nn_ai_3p）与陪玩提示读取的顺位形势（v3/v4 自身用 _score_situation）
	if engine == null:
		return {"protect_lead": false, "lead": 0, "leadNorm": 0.0, "diffAvg": 0.0, "defMult": 1.0, "rank": 1}
	var sit: Dictionary = _score_situation(engine, int(seat))
	var my_sc: int = int(engine.scores[seat]) if seat < engine.scores.size() else 10000
	var rank := 1
	for q in range(engine.scores.size()):
		if q != int(seat) and int(engine.scores[q]) > my_sc:
			rank += 1
	sit["protect_lead"] = bool(int(sit["lead"]) > 0)
	sit["rank"] = rank
	return sit

static func _build_defense_context(engine, seat) -> Dictionary:
	# 旧 NN 防守上下文桩：任一对手已报听（或学习模型听牌概率 ≥ 0.5）即视为有威胁
	if engine == null:
		return {"any_threat": false, "threatSeats": [], "tenpaiProb": []}
	var probs: Array = [0.0, 0.0, 0.0, 0.0]
	var threat: Array = []
	for q in range(4):
		if q == int(seat):
			continue
		var p: float = 1.0 if bool(engine.is_riichi[q]) else WaitInference.tenpai_prob(engine, q)
		probs[q] = p
		if p >= 0.5:
			threat.append(q)
	return {"any_threat": not threat.is_empty(), "threatSeats": threat, "tenpaiProb": probs}