class_name NnFeatures
extends RefCounted
## 山西扣点神经网络输入特征编码（训练与推理共用同一份逻辑）。
## 维度：153
##  0..33   手牌 34 张归一化 (/4)
## 34..67  可见牌（含自己手牌，来自 engine.get_visible_counts34(seat)）(/4)
## 68..101 自己副露牌计数 (/4)
## 102     副露组数 (/4)
## 103..106 座位 one-hot
## 107..110 庄家 one-hot
## 111     剩余牌墙归一化
## 112..115 分数相对 10000 的偏移 (/10000)
## 116     自己是否已报听
## 117..150 自己过胡锁定牌型 mask
## 151     当前局序号归一化 (/8)
## 152     自己出牌次数归一化 (/30)

const FEATURE_DIM: int = 153
## 鸣牌决策特征：191 = 153 维基础特征 + 被鸣牌牌型 one-hot(34) + 打牌者座位 one-hot(4)
const CLAIM_FEATURE_DIM: int = 191

## ===== v3 态势感知特征（在 153 维基础块之后追加，前 153 维与 v2 完全一致）=====
## 维度：325
##  153..195 对手1（下家）  196..238 对手2（对家）  239..281 对手3（上家）
##    每对手 stride 43：+0 已报听；+1 牌河张数/30；+2 报听宣言牌在牌河中的位置(+1)/30；
##    +3 摸切张数/30；+4..+37 牌河 34 牌型计数/4；+38 副露组数/4；
##    +39 碰组数/4；+40 明杠组数/4；+41 暗杠组数/4；+42 加杠组数/4
##  282..315 自己「切该牌后引擎允许报听」mask（34 维；仅未报听且手牌 3n+2 时计算）
##  316      自己当前向听数 /8（clamp 0..8）
##  317..320 当前顺位 one-hot（1..4；同分并列按「比我高的人数」算）
##  321      与最高对手分差 clamp(/4000, -2, 2)
##  322      与对手均分差 clamp(/4000, -2, 2)
##  323      已报听对手数 /3
##  324      累计杠数 /4
const V3_FEATURE_DIM: int = 325
## 鸣牌 v3 特征：363 = 325 + 被鸣牌牌型 one-hot(34) + 打牌者座位 one-hot(4)
const V3_CLAIM_FEATURE_DIM: int = 363
const V3_OPP_BASE: int = 153
const V3_OPP_STRIDE: int = 43
const V3_RIICHI_POSSIBLE_BASE: int = 282
const V3_SHANTEN_IDX: int = 316
const V3_RANK_BASE: int = 317
const V3_LEAD_IDX: int = 321
const V3_DIFF_AVG_IDX: int = 322
const V3_DECL_OPP_IDX: int = 323
const V3_KANS_IDX: int = 324

## v3 态势感知特征编码：只读取回放可重建的持久字段（hands / discards / melds / is_riichi / passed /
## scores / wall / turns_taken / total_kans / round_index / dealer_seat），不读 tenpai_turn / turn_seat /
## drawn_tile_id 以外的暂态（drawn_tile_id 仅通过 base encode 的 visible 等间接使用）。
static func encode_v3(engine: MatchEngine, seat: int) -> PackedFloat32Array:
	var base := encode(engine, seat)
	var out := PackedFloat32Array()
	out.resize(V3_FEATURE_DIM)
	out.fill(0.0)
	for i in range(FEATURE_DIM):
		out[i] = base[i]
	# ---- 对手态势（按相对座次：下家 / 对家 / 上家）----
	for oi in range(3):
		var q: int = (seat + 1 + oi) % 4
		var b: int = V3_OPP_BASE + oi * V3_OPP_STRIDE
		out[b] = 1.0 if bool(engine.is_riichi[q]) else 0.0
		var river: Array = engine.discards[q]
		var n: int = river.size()
		out[b + 1] = clampf(float(n) / 30.0, 0.0, 1.0)
		var decl_idx := -1
		var tsumo_cnt := 0
		var rh: Array[int] = []
		rh.resize(34)
		rh.fill(0)
		for i in range(n):
			var e: Dictionary = river[i]
			var t: int = int(e["tile_id"]) >> 2
			if t >= 0 and t < 34:
				rh[t] += 1
			if decl_idx < 0 and bool(e.get("is_riichi_tile", false)):
				decl_idx = i
			if bool(e.get("is_tsumogiri", false)):
				tsumo_cnt += 1
		out[b + 2] = (float(decl_idx + 1) / 30.0) if decl_idx >= 0 else 0.0
		out[b + 3] = clampf(float(tsumo_cnt) / 30.0, 0.0, 1.0)
		for t in range(34):
			out[b + 4 + t] = clampf(float(rh[t]) / 4.0, 0.0, 1.0)
		var qm: Array = engine.melds[q]
		out[b + 38] = clampf(float(qm.size()) / 4.0, 0.0, 1.0)
		var k_pon := 0
		var k_min := 0
		var k_an := 0
		var k_ka := 0
		for mm in qm:
			match str(mm.get("type", "")):
				"pon":
					k_pon += 1
				"daiminkan", "minkan":
					k_min += 1
				"ankan":
					k_an += 1
				"shouminkan", "kakan":
					k_ka += 1
		out[b + 39] = clampf(float(k_pon) / 4.0, 0.0, 1.0)
		out[b + 40] = clampf(float(k_min) / 4.0, 0.0, 1.0)
		out[b + 41] = clampf(float(k_an) / 4.0, 0.0, 1.0)
		out[b + 42] = clampf(float(k_ka) / 4.0, 0.0, 1.0)
	# ---- 自己：可报听 mask / 向听数 ----
	var hand: Array = engine.hands[seat]
	var melds: Array = engine.melds[seat]
	var mcnt: int = melds.size()
	var counts: Array[int] = ShanxiRules.counts34_from_ids(hand)
	var shansi: Dictionary = engine.get_shansi()
	if not bool(engine.is_riichi[seat]) and hand.size() % 3 == 2:
		for t in range(34):
			if int(counts[t]) <= 0:
				continue
			counts[t] -= 1
			var w := ShanxiRules.tenpai_waits(counts, mcnt, shansi)
			counts[t] += 1
			if not w.is_empty() and ShanxiRules.can_declare_tenpai(w, shansi):
				out[V3_RIICHI_POSSIBLE_BASE + t] = 1.0
	var allow_k: bool = bool(shansi.get("allowKokushi", false))
	var sh := ShanxiRules.shanten(counts, mcnt, allow_k)
	out[V3_SHANTEN_IDX] = clampf(float(sh) / 8.0, 0.0, 1.0)
	# ---- 分数 / 顺位 ----
	var my_sc: int = int(engine.scores[seat]) if seat < engine.scores.size() else 10000
	var rank := 1
	var max_other := -1000000000
	var sum_other := 0.0
	var decl_opp := 0
	for q in range(4):
		if q == seat:
			continue
		var v: int = int(engine.scores[q]) if q < engine.scores.size() else 10000
		if v > my_sc:
			rank += 1
		if v > max_other:
			max_other = v
		sum_other += float(v)
		if bool(engine.is_riichi[q]):
			decl_opp += 1
	out[V3_RANK_BASE + clampi(rank - 1, 0, 3)] = 1.0
	out[V3_LEAD_IDX] = clampf(float(my_sc - max_other) / 4000.0, -2.0, 2.0)
	out[V3_DIFF_AVG_IDX] = clampf((float(my_sc) - sum_other / 3.0) / 4000.0, -2.0, 2.0)
	out[V3_DECL_OPP_IDX] = clampf(float(decl_opp) / 3.0, 0.0, 1.0)
	out[V3_KANS_IDX] = clampf(float(engine.total_kans) / 4.0, 0.0, 1.0)
	return out

## 鸣牌 v3 特征：encode_v3(325) + 被鸣牌牌型 one-hot(34) + 打牌者座位 one-hot(4) = 363
static func encode_claim_v3(engine: MatchEngine, seat: int) -> PackedFloat32Array:
	var base := encode_v3(engine, seat)
	var out := PackedFloat32Array()
	out.resize(V3_CLAIM_FEATURE_DIM)
	out.fill(0.0)
	for i in range(V3_FEATURE_DIM):
		out[i] = base[i]
	var tid: int = int(engine.last_discard_tile_id)
	if tid >= 0:
		var t: int = tid >> 2
		if t >= 0 and t < 34:
			out[V3_FEATURE_DIM + t] = 1.0
	var ds: int = int(engine.last_discard_seat)
	if ds >= 0 and ds < 4:
		out[V3_FEATURE_DIM + 34 + ds] = 1.0
	return out

## 鸣牌决策特征（v2 回放分析用）。只读取引擎持久字段（last_discard_tile_id / last_discard_seat 与 encode 用到的字段），
## 不读 pending_claim_seats / turn_seat / rng 这类回放重建不一致的暂态，保证与 ReplayAnalyzer.build_engine_at() 逐元素一致。
static func encode_claim(engine: MatchEngine, seat: int) -> PackedFloat32Array:
	var base := encode(engine, seat)
	var out := PackedFloat32Array()
	out.resize(CLAIM_FEATURE_DIM)
	out.fill(0.0)
	for i in range(FEATURE_DIM):
		out[i] = base[i]
	var tid: int = int(engine.last_discard_tile_id)
	if tid >= 0:
		var t: int = tid >> 2
		if t >= 0 and t < 34:
			out[FEATURE_DIM + t] = 1.0
	var ds: int = int(engine.last_discard_seat)
	if ds >= 0 and ds < 4:
		out[FEATURE_DIM + 34 + ds] = 1.0
	return out

static func encode(engine: MatchEngine, seat: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(FEATURE_DIM)
	out.fill(0.0)
	var idx := 0
	# 手牌
	var hc: Array[int] = []
	hc.resize(34)
	hc.fill(0)
	var hand: Array = engine.hands[seat]
	for tid in hand:
		var t: int = int(tid) >> 2
		if t >= 0 and t < 34:
			hc[t] += 1
	for t in range(34):
		out[idx] = float(hc[t]) / 4.0
		idx += 1
	# 可见牌
	var vis: Array[int] = engine.get_visible_counts34(seat)
	for t in range(34):
		out[idx] = float(vis[t]) / 4.0
		idx += 1
	# 自己副露
	var mc: Array[int] = []
	mc.resize(34)
	mc.fill(0)
	var melds: Array = engine.melds[seat]
	for m in melds:
		for tid in m.get("tiles", []):
			var mt: int = int(tid) >> 2
			if mt >= 0 and mt < 34:
				mc[mt] += 1
	for t in range(34):
		out[idx] = float(mc[t]) / 4.0
		idx += 1
	out[idx] = float(melds.size()) / 4.0
	idx += 1
	# 座位 / 庄家
	for s in range(4):
		out[idx] = 1.0 if s == seat else 0.0
		idx += 1
	for s in range(4):
		out[idx] = 1.0 if s == engine.dealer_seat else 0.0
		idx += 1
	# 牌墙
	out[idx] = float(engine.wall.size()) / 136.0
	idx += 1
	# 分数
	for s in range(4):
		var sc: int = int(engine.scores[s]) if s < engine.scores.size() else 10000
		out[idx] = clampf(float(sc - 10000) / 10000.0, -3.0, 3.0)
		idx += 1
	# 报听
	out[idx] = 1.0 if bool(engine.is_riichi[seat]) else 0.0
	idx += 1
	# 过水不胡锁定：按牌分别标记（只锁放过的同一张牌；摸牌后清空）
	for t in range(34):
		var is_furi: bool = seat < engine.passed.size() and t < engine.passed[seat].size() and bool(engine.passed[seat][t])
		out[idx] = 1.0 if is_furi else 0.0
		idx += 1
	# 局序号 / 出牌次数
	out[idx] = clampf(float(engine.round_index) / 8.0, 0.0, 1.0)
	idx += 1
	var turns: int = int(engine.turns_taken[seat]) if seat < engine.turns_taken.size() else 0
	out[idx] = clampf(float(turns) / 30.0, 0.0, 1.0)
	return out

static func discard_mask(engine: MatchEngine, seat: int) -> PackedByteArray:
	var mask := PackedByteArray()
	mask.resize(34)
	mask.fill(0)
	if bool(engine.is_riichi[seat]) and int(engine.drawn_tile_id) >= 0:
		var dt: int = int(engine.drawn_tile_id) >> 2
		if dt >= 0 and dt < 34:
			mask[dt] = 1
		return mask
	for tid in engine.hands[seat]:
		var t: int = int(tid) >> 2
		if t >= 0 and t < 34:
			mask[t] = 1
	return mask