class_name WaitInference
extends RefCounted
## v4 读牌：对手听牌概率 + 待牌（危险张）概率表。
##   · 有学习模型（res://assets/ai/mahjong_tenpai.bin，TENP 格式）时走小 MLP 前向：
##       TENP + 4×u32(in_dim=46, h=64, out=35, 0) + f16 W1[h][in], b1[h], W2[out][h], b2[out]
##       输出 35 个 logits：0..33 = 该对手「以该牌型荣和」的概率（含未听牌时为 0，无条件是 0），
##                         34   = 该对手当前已听牌的概率。
##   · 模型缺失时退回 v3 的启发式（已报听 = 1.0；未报听按牌河/副露/中张手切估计），保持旧行为。
## 特征只读公开信息（牌河 / 副露 / 报听 / 巡目 / 牌墙），可从回放重建。

const MODEL_PATH := "res://assets/ai/mahjong_tenpai.bin"
const FEAT_DIM := 46
const OUT_DIM := 35
const WAIT_DIM := 34
const TENPAI_IDX := 34
## 学习待牌概率在 v3 防守成本里的系数（与 _hazard_vs_opp 的口径对齐）
const DANGER_DEF_COEF := 1.0
## 启发式「已报听」危险度的基准系数（与旧 _hazard_vs_opp 一致）
const HEUR_HAZARD_COEF := 0.11
## v5 放铳危险模型 DANG：输入 = 46 维对手特征 + 18 维 (对手q, 候选牌t) 特征 = 64 维，输出 1 个放铳概率 logit
##   文件格式：DANG + 4×u32(in_dim=64, h, out_dim=1, 0) + f16 W1[h][64], b1[h], W2[1][h], b2[1]
const DANGER_PATH := "res://assets/ai/mahjong_danger.bin"
const DANGER_IN_DIM := 64
const DANGER_EXTRA := 18
## DANG 输出是真实概率量级（远小于 TENP 的 sigmoid 待牌概率），防守成本乘该增益对齐旧口径量级
## （系数扫描：8.0 时均值为旧 TENP 软威胁的 2.4 倍，master 对 hard_v3 掉到 2.505:2.495；3.0 时均值约 0.9 倍）
const DANG_PROB_COEF := 3.0
## v6：DANG 接入防守成本软威胁项（danger_table 走 DANG 分支），教师评分与线上 master 同口径。
## v5 时默认 false 的原因：开启后教师评分未含 DANG 而 master 已含 → 蒸馏失配；v6 改为教师也用 DANG 重新采样/训练。
const DANG_IN_DEFENSE := true

static var _d_attempted: bool = false
static var _d_loaded: bool = false
static var _d_in_dim: int = 0
static var _d_h: int = 0
static var _d_w1: PackedFloat32Array = PackedFloat32Array()
static var _d_b1: PackedFloat32Array = PackedFloat32Array()
static var _d_w2: PackedFloat32Array = PackedFloat32Array()
static var _d_b2: PackedFloat32Array = PackedFloat32Array()

static var _attempted: bool = false
static var _loaded: bool = false
static var _in_dim: int = 0
static var _h: int = 0
static var _out_dim: int = 0
static var _w1: PackedFloat32Array = PackedFloat32Array()
static var _b1: PackedFloat32Array = PackedFloat32Array()
static var _w2: PackedFloat32Array = PackedFloat32Array()
static var _b2: PackedFloat32Array = PackedFloat32Array()

static func reset_cache() -> void:
	_attempted = false
	_loaded = false
	_in_dim = 0
	_h = 0
	_out_dim = 0
	_w1 = PackedFloat32Array()
	_b1 = PackedFloat32Array()
	_w2 = PackedFloat32Array()
	_b2 = PackedFloat32Array()
	_d_attempted = false
	_d_loaded = false
	_d_in_dim = 0
	_d_h = 0
	_d_w1 = PackedFloat32Array()
	_d_b1 = PackedFloat32Array()
	_d_w2 = PackedFloat32Array()
	_d_b2 = PackedFloat32Array()

static func is_danger_loaded() -> bool:
	if not _d_attempted:
		_load_danger()
	return _d_loaded

static func danger_model_path() -> String:
	return DANGER_PATH

static func _load_danger() -> void:
	_d_attempted = true
	_d_loaded = false
	if not FileAccess.file_exists(DANGER_PATH):
		return
	var f := FileAccess.open(DANGER_PATH, FileAccess.READ)
	if f == null:
		return
	var bytes := f.get_buffer(f.get_length())
	f.close()
	if bytes.size() < 20 or bytes.slice(0, 4).get_string_from_ascii() != "DANG":
		return
	var in_dim := int(bytes.decode_u32(4))
	var h := int(bytes.decode_u32(8))
	var out_dim := int(bytes.decode_u32(12))
	if in_dim != DANGER_IN_DIM or out_dim != 1 or h <= 0 or h > 512:
		return
	var expect := 20 + 2 * (h * in_dim + h + out_dim * h + out_dim)
	if bytes.size() != expect:
		push_warning("WaitInference: DANG 权重大小不匹配 %d != %d" % [bytes.size(), expect])
		return
	var off := [20]
	_d_in_dim = in_dim
	_d_h = h
	_d_w1 = _read_f16(bytes, off, _d_h * _d_in_dim)
	_d_b1 = _read_f16(bytes, off, _d_h)
	_d_w2 = _read_f16(bytes, off, _d_h)
	_d_b2 = _read_f16(bytes, off, 1)
	_d_loaded = true

## 指定 DANG 模型路径（自检/测试用）；返回是否加载成功
static func load_danger_from(path: String) -> bool:
	_d_attempted = true
	_d_loaded = false
	if not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var bytes := f.get_buffer(f.get_length())
	f.close()
	if bytes.size() < 20 or bytes.slice(0, 4).get_string_from_ascii() != "DANG":
		return false
	var in_dim := int(bytes.decode_u32(4))
	var h := int(bytes.decode_u32(8))
	var out_dim := int(bytes.decode_u32(12))
	if in_dim != DANGER_IN_DIM or out_dim != 1 or h <= 0 or h > 512:
		return false
	if bytes.size() != 20 + 2 * (h * in_dim + h + out_dim * h + out_dim):
		return false
	var off := [20]
	_d_in_dim = in_dim
	_d_h = h
	_d_w1 = _read_f16(bytes, off, _d_h * _d_in_dim)
	_d_b1 = _read_f16(bytes, off, _d_h)
	_d_w2 = _read_f16(bytes, off, _d_h)
	_d_b2 = _read_f16(bytes, off, 1)
	_d_loaded = true
	return true

## 防守成本里软威胁项的系数：DANG 接入且在场时用增益把真实概率对齐旧口径量级，否则沿用 1.0（旧 TENP 口径）
static func danger_prob_coef() -> float:
	return DANG_PROB_COEF if (is_danger_loaded() and DANG_IN_DEFENSE) else DANGER_DEF_COEF

static func danger_forward(feats: PackedFloat32Array) -> float:
	if not is_danger_loaded() or feats.size() != _d_in_dim:
		return 0.0
	var a1 := PackedFloat32Array()
	a1.resize(_d_h)
	for i in range(_d_h):
		var s: float = _d_b1[i]
		var base: int = i * _d_in_dim
		for j in range(_d_in_dim):
			s += _d_w1[base + j] * feats[j]
		a1[i] = s if s > 0.0 else 0.0
	var out: float = _d_b2[0]
	for j in range(_d_h):
		out += _d_w2[j] * a1[j]
	return out

## 性能优化：对固定对手 q 的 46 维 base 预先累加隐藏层前 46 维的加权和（含 b1），
## 之后每张候选牌只需补后 18 维，避免每个候选都做完整 64×64 前向（数值与 danger_forward 等价，仅浮点累加顺序略异）
static func _danger_partial(base: PackedFloat32Array) -> PackedFloat32Array:
	var h := _d_h
	var out := PackedFloat32Array()
	out.resize(h)
	for i in range(h):
		var s: float = _d_b1[i]
		var row: int = i * DANGER_IN_DIM
		for j in range(FEAT_DIM):
			s += _d_w1[row + j] * base[j]
		out[i] = s
	return out

## 配合 _danger_partial：只累加 46..63 维并过 ReLU / 输出层
static func _danger_forward_partial(feats: PackedFloat32Array, partial: PackedFloat32Array) -> float:
	var h := _d_h
	if feats.size() != _d_in_dim or partial.size() != h:
		return 0.0
	var acc: float = _d_b2[0]
	for i in range(h):
		var s: float = partial[i]
		var row: int = i * DANGER_IN_DIM
		for j in range(FEAT_DIM, DANGER_IN_DIM):
			s += _d_w1[row + j] * feats[j]
		if s > 0.0:
			acc += _d_w2[i] * s
	return acc

## (对手 q, 候选牌 t) 的 64 维公开特征：前 46 维 = features_for(q)，后 18 维：
##   46 t/34；47 万；48 筒；49 索；50 字牌；51 rank/8；52 幺九或字牌；53 我手该牌张数/4；
##   54 可见张数/4；55 剩余张数/4；56 对手牌河有 t（现物）；57 对手牌河 t 张数/4；
##   58 对手牌河同花色张数/14；59 筋（与对手牌河差 3 同花色）；60 对手已过水 t；61 我牌河有 t；
##   62 对手副露花色含 t 花色；63 对手报听后牌河里出现过 t
static func danger_features_for(engine: MatchEngine, q: int, t: int, perspective: int = -1, base: PackedFloat32Array = PackedFloat32Array()) -> PackedFloat32Array:
	var b := base
	if b.size() != FEAT_DIM:
		b = features_for(engine, q)
	var out := PackedFloat32Array()
	out.resize(DANGER_IN_DIM)
	out.fill(0.0)
	for i in range(FEAT_DIM):
		out[i] = b[i]
	out[46] = float(t) / 34.0
	if t < 9:
		out[47] = 1.0
	elif t < 18:
		out[48] = 1.0
	elif t < 27:
		out[49] = 1.0
	else:
		out[50] = 1.0
	var rank := t % 9
	out[51] = (float(rank) / 8.0) if t < 27 else 0.0
	out[52] = 1.0 if (t >= 27 or rank == 0 or rank == 8) else 0.0
	var my_cnt := 0
	if perspective >= 0 and perspective != q:
		var myh: Array = engine.hands[perspective]
		for tid_v in myh:
			if (int(tid_v) >> 2) == t:
				my_cnt += 1
	out[53] = clampf(float(my_cnt) / 4.0, 0.0, 1.0)
	var visible: Array = engine.get_visible_counts34(q)
	var vis_t: int = int(visible[t]) if t < visible.size() else 0
	var rem: int = maxi(0, 4 - vis_t)
	out[54] = clampf(float(vis_t) / 4.0, 0.0, 1.0)
	out[55] = clampf(float(rem) / 4.0, 0.0, 1.0)
	var river: Array = engine.discards[q]
	var qcnt := 0
	var suit_cnt := 0
	var suji := false
	var after_riichi := false
	var suit := (t / 9) if t < 27 else -1
	var decl_idx := -1
	if bool(engine.is_riichi[q]):
		for i in range(river.size()):
			if bool((river[i] as Dictionary).get("is_riichi_tile", false)):
				decl_idx = i
				break
	for i in range(river.size()):
		var rt: int = int((river[i] as Dictionary)["tile_id"]) >> 2
		if rt == t:
			qcnt += 1
			if decl_idx >= 0 and i > decl_idx:
				after_riichi = true
		if suit >= 0 and rt >= suit * 9 and rt < suit * 9 + 9:
			suit_cnt += 1
			var rr := rt - suit * 9
			if t < 27 and (rr == rank - 3 or rr == rank + 3):
				suji = true
	out[56] = 1.0 if qcnt > 0 else 0.0
	out[57] = clampf(float(qcnt) / 4.0, 0.0, 1.0)
	out[58] = clampf(float(suit_cnt) / 14.0, 0.0, 1.0)
	out[59] = 1.0 if suji else 0.0
	out[60] = 1.0 if bool(engine.passed[q][t]) else 0.0
	if perspective >= 0 and perspective != q:
		for e in engine.discards[perspective]:
			if (int((e as Dictionary)["tile_id"]) >> 2) == t:
				out[61] = 1.0
				break
	if suit >= 0:
		for mm in engine.melds[q]:
			var tiles: Array = (mm as Dictionary).get("tiles", [])
			if not tiles.is_empty() and (int(tiles[0]) >> 2) < 27 and ((int(tiles[0]) >> 2) / 9) == suit:
				out[62] = 1.0
				break
	out[63] = 1.0 if after_riichi else 0.0
	return out

## 放铳概率（真实概率量级，0..1）：此刻若 perspective 打出 t，会被对手 q 荣和的概率
static func danger_prob(engine: MatchEngine, q: int, t: int, perspective: int = -1, base: PackedFloat32Array = PackedFloat32Array()) -> float:
	if not is_danger_loaded():
		return 0.0
	var feats := danger_features_for(engine, q, t, perspective, base)
	return clampf(_sigmoid(danger_forward(feats)), 0.0, 1.0)

static func is_loaded() -> bool:
	if not _attempted:
		_load()
	return _loaded

static func model_path() -> String:
	return MODEL_PATH

static func _load() -> void:
	_attempted = true
	_loaded = false
	if not FileAccess.file_exists(MODEL_PATH):
		return
	var f := FileAccess.open(MODEL_PATH, FileAccess.READ)
	if f == null:
		return
	var bytes := f.get_buffer(f.get_length())
	f.close()
	if bytes.size() < 20:
		return
	if bytes.slice(0, 4).get_string_from_ascii() != "TENP":
		return
	var in_dim := int(bytes.decode_u32(4))
	var h := int(bytes.decode_u32(8))
	var out_dim := int(bytes.decode_u32(12))
	if in_dim != FEAT_DIM or out_dim != OUT_DIM or h <= 0 or h > 512:
		return
	var expect := 20 + 2 * (h * in_dim + h + out_dim * h + out_dim)
	if bytes.size() != expect:
		push_warning("WaitInference: 权重大小不匹配 %d != %d" % [bytes.size(), expect])
		return
	var off := [20]
	_in_dim = in_dim
	_h = h
	_out_dim = out_dim
	_w1 = _read_f16(bytes, off, _h * _in_dim)
	_b1 = _read_f16(bytes, off, _h)
	_w2 = _read_f16(bytes, off, _out_dim * _h)
	_b2 = _read_f16(bytes, off, _out_dim)
	_loaded = true

## 指定模型路径（自检/测试用）；返回是否加载成功
static func load_from(path: String) -> bool:
	_attempted = true
	_loaded = false
	if not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var bytes := f.get_buffer(f.get_length())
	f.close()
	if bytes.size() < 20 or bytes.slice(0, 4).get_string_from_ascii() != "TENP":
		return false
	var in_dim := int(bytes.decode_u32(4))
	var h := int(bytes.decode_u32(8))
	var out_dim := int(bytes.decode_u32(12))
	if in_dim != FEAT_DIM or out_dim != OUT_DIM or h <= 0 or h > 512:
		return false
	if bytes.size() != 20 + 2 * (h * in_dim + h + out_dim * h + out_dim):
		return false
	var off := [20]
	_in_dim = in_dim
	_h = h
	_out_dim = out_dim
	_w1 = _read_f16(bytes, off, _h * _in_dim)
	_b1 = _read_f16(bytes, off, _h)
	_w2 = _read_f16(bytes, off, _out_dim * _h)
	_b2 = _read_f16(bytes, off, _out_dim)
	_loaded = true
	return true

static func _read_f16(buf: PackedByteArray, off: Array, count: int) -> PackedFloat32Array:
	var arr := PackedFloat32Array()
	arr.resize(count)
	var pos: int = int(off[0])
	for i in range(count):
		arr[i] = buf.decode_half(pos)
		pos += 2
	off[0] = pos
	return arr

static func _sigmoid(x: float) -> float:
	if x >= 0.0:
		return 1.0 / (1.0 + exp(-x))
	var e := exp(x)
	return e / (1.0 + e)

## 对手 q 的公开特征（46 维）：
##   0 已报听；1 牌河张数/30；2 摸切张数/30；3 副露组数/4；4 明副露（非暗杠）组数/4；
##   5 turns_taken[q]/30；6 牌墙剩余/136；7 最近 4 张里手切中张（3..7 数牌）数/4；
##   8 报听宣言牌在牌河中的位置+1 /30；9..42 牌河 34 牌型计数/4；43..45 副露花色占比（万/筒/索各 /4）
static func features_for(engine: MatchEngine, q: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(FEAT_DIM)
	out.fill(0.0)
	out[0] = 1.0 if bool(engine.is_riichi[q]) else 0.0
	var river: Array = engine.discards[q]
	var n: int = river.size()
	out[1] = clampf(float(n) / 30.0, 0.0, 1.0)
	var tsumo := 0
	var decl_idx := -1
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
			tsumo += 1
	out[2] = clampf(float(tsumo) / 30.0, 0.0, 1.0)
	var qm: Array = engine.melds[q]
	out[3] = clampf(float(qm.size()) / 4.0, 0.0, 1.0)
	var open_m := 0
	var suit_m: Array[int] = [0, 0, 0]
	for mm in qm:
		var typ := str((mm as Dictionary).get("type", ""))
		if typ != "ankan":
			open_m += 1
		var tiles: Array = (mm as Dictionary).get("tiles", [])
		if not tiles.is_empty():
			var st: int = int(tiles[0]) >> 2
			if st >= 0 and st < 27:
				suit_m[int(st / 9)] += 1
	out[4] = clampf(float(open_m) / 4.0, 0.0, 1.0)
	var turns: int = int(engine.turns_taken[q]) if q < engine.turns_taken.size() else 0
	out[5] = clampf(float(turns) / 30.0, 0.0, 1.0)
	out[6] = clampf(float(engine.wall.size()) / 136.0, 0.0, 1.0)
	var mid_recent := 0
	var recent := 0
	for i in range(maxi(0, n - 4), n):
		recent += 1
		var e2: Dictionary = river[i]
		if bool(e2.get("is_tsumogiri", false)):
			continue
		var t2: int = int(e2["tile_id"]) >> 2
		if t2 < 27 and (t2 % 9) >= 2 and (t2 % 9) <= 6:
			mid_recent += 1
	out[7] = clampf(float(mid_recent) / 4.0, 0.0, 1.0)
	out[8] = (float(decl_idx + 1) / 30.0) if decl_idx >= 0 else 0.0
	for t in range(34):
		out[9 + t] = clampf(float(rh[t]) / 4.0, 0.0, 1.0)
	for s in range(3):
		out[43 + s] = clampf(float(suit_m[s]) / 4.0, 0.0, 1.0)
	return out

## 模型前向：46 → h(ReLU) → 35 logits；未加载返回空数组
static func raw_outputs(feats: PackedFloat32Array) -> PackedFloat32Array:
	if not is_loaded() or feats.size() != _in_dim:
		return PackedFloat32Array()
	var a1 := PackedFloat32Array()
	a1.resize(_h)
	for i in range(_h):
		var s: float = _b1[i]
		var base: int = i * _in_dim
		for j in range(_in_dim):
			s += _w1[base + j] * feats[j]
		a1[i] = s if s > 0.0 else 0.0
	var out := PackedFloat32Array()
	out.resize(_out_dim)
	for k in range(_out_dim):
		var s2: float = _b2[k]
		var base2: int = k * _h
		for j in range(_h):
			s2 += _w2[base2 + j] * a1[j]
		out[k] = s2
	return out

## 启发式听牌概率（= v3 旧公式，模型缺失时回退）
static func heuristic_tenpai_prob(engine: MatchEngine, q: int) -> float:
	if bool(engine.is_riichi[q]):
		return 1.0
	var meld_n: int = engine.melds[q].size()
	if meld_n >= 4:
		return 0.85
	var river: Array = engine.discards[q]
	var n: int = river.size()
	var p := clampf((float(n) - 5.0) / 16.0, 0.0, 0.60) + 0.11 * float(meld_n)
	var from_i: int = maxi(0, n - 4)
	var mid_cuts := 0
	var recent := 0
	for i in range(from_i, n):
		recent += 1
		var e: Dictionary = river[i]
		var t: int = int(e["tile_id"]) >> 2
		if bool(e.get("is_tsumogiri", false)):
			continue
		if t < 27 and (t % 9) >= 2 and (t % 9) <= 6:
			mid_cuts += 1
	if recent >= 2 and mid_cuts >= 2:
		p += 0.10
	return clampf(p, 0.0, 0.85)

## 启发式待牌概率（只对已报听对手有效；未报听返回全 0）
static func heuristic_wait_probs(engine: MatchEngine, q: int, perspective: int = -1) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(WAIT_DIM)
	out.fill(0.0)
	if not bool(engine.is_riichi[q]):
		return out
	var rules: Dictionary = engine.get_shansi()
	var min_ron: int = int(rules.get("minRonPoint", 6))
	var vis_seat: int = perspective if perspective >= 0 else q
	var visible: Array = engine.get_visible_counts34(vis_seat)
	var river: Array = engine.discards[q]
	var tp: int = int(engine.tenpai_turn[q])
	for t in range(34):
		if ShanxiRules.tile_point(t) < min_ron:
			continue
		if bool(engine.passed[q][t]):
			continue
		if _has_after(river, t, tp):
			continue
		var rem := maxi(0, 4 - int(visible[t]))
		if rem <= 0:
			continue
		var h := 0.0
		if t >= 27:
			if rem >= 3:
				h = 0.052
			elif rem == 2:
				h = 0.004
			else:
				continue
			if _has_before(river, t, mini(tp + 1, river.size())):
				h *= 0.5
			out[t] = h
			continue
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
		h = HEUR_HAZARD_COEF * rank_base * rem_f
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
		if _has_before(river, t, mini(tp + 1, river.size())):
			h *= 0.8
		out[t] = h
	return out

static func _has_after(river: Array, t: int, from_idx: int) -> bool:
	for i in range(from_idx + 1, river.size()):
		if (int(river[i]["tile_id"]) >> 2) == t:
			return true
	return false

static func _has_before(river: Array, t: int, end_excl: int) -> bool:
	for i in range(0, mini(end_excl, river.size())):
		if (int(river[i]["tile_id"]) >> 2) == t:
			return true
	return false

## 对手 q 当前已听牌概率（模型优先，缺模型回退启发式）
static func tenpai_prob(engine: MatchEngine, q: int) -> float:
	if bool(engine.is_riichi[q]):
		return 1.0
	if is_loaded():
		var raw := raw_outputs(features_for(engine, q))
		if raw.size() == OUT_DIM:
			return clampf(_sigmoid(raw[TENPAI_IDX]), 0.0, 0.99)
	return heuristic_tenpai_prob(engine, q)

## 对手 q 的待牌概率表（34 维，t 的概率 = 该对手正听 t 并会荣和）
static func wait_probs(engine: MatchEngine, q: int, perspective: int = -1) -> PackedFloat32Array:
	if is_loaded():
		var raw := raw_outputs(features_for(engine, q))
		if raw.size() == OUT_DIM:
			var out := PackedFloat32Array()
			out.resize(WAIT_DIM)
			for t in range(WAIT_DIM):
				out[t] = clampf(_sigmoid(raw[t]), 0.0, 1.0)
			return out
	return heuristic_wait_probs(engine, q, perspective)

## 一次算出所有竞品对手：{"tenpai": Array[4] float, "waits": Array[4] (PackedFloat32Array 或 null), "learned": bool, "danger_model": bool}
##   · waits[q] 在 DANG 在场时 = 对手 q 对每张牌的「真实放铳概率」× 增益前的原始概率（只填 perspective 手牌里的牌型，其余为 0）
##     infer_riichi=true（v6 教师增强）：已报听对手同样填 DANG 概率（不再置 0），由调用方统一用 DANG 接管；
##     缺省 false = v4/v5 行为（已报听对手走精确手写危险度表）
##   · DANG 不在场时 = TENP 的 sigmoid 待牌概率（v4 行为）
static func danger_table(engine: MatchEngine, perspective: int, infer_riichi: bool = false) -> Dictionary:
	var tp: Array = [0.0, 0.0, 0.0, 0.0]
	var wp: Array = [null, null, null, null]
	var use_dang := is_danger_loaded() and DANG_IN_DEFENSE
	var hand_tiles: Array[int] = []
	if use_dang and perspective >= 0 and perspective < 4:
		var seen: Array[bool] = []
		seen.resize(34)
		seen.fill(false)
		for tid_v in engine.hands[perspective]:
			var t: int = int(tid_v) >> 2
			if t >= 0 and t < 34 and not seen[t]:
				seen[t] = true
				hand_tiles.append(t)
	for q in range(4):
		if q == perspective:
			continue
		var base := PackedFloat32Array()
		if is_loaded() or use_dang:
			base = features_for(engine, q)
		var have_tp := false
		if is_loaded() and base.size() == FEAT_DIM:
			var raw := raw_outputs(base)
			if raw.size() == OUT_DIM:
				tp[q] = 1.0 if bool(engine.is_riichi[q]) else clampf(_sigmoid(raw[TENPAI_IDX]), 0.0, 0.99)
				have_tp = true
				if not use_dang:
					var arr := PackedFloat32Array()
					arr.resize(WAIT_DIM)
					for t in range(WAIT_DIM):
						arr[t] = clampf(_sigmoid(raw[t]), 0.0, 1.0)
					wp[q] = arr
		if not have_tp:
			tp[q] = 1.0 if bool(engine.is_riichi[q]) else heuristic_tenpai_prob(engine, q)
		if use_dang:
			var arr2 := PackedFloat32Array()
			arr2.resize(WAIT_DIM)
			arr2.fill(0.0)
			if not bool(engine.is_riichi[q]) or infer_riichi:
				var partial := _danger_partial(base) if base.size() == FEAT_DIM else PackedFloat32Array()
				for t2 in hand_tiles:
					if partial.size() == _d_h:
						var f2 := danger_features_for(engine, q, t2, perspective, base)
						arr2[t2] = clampf(_sigmoid(_danger_forward_partial(f2, partial)), 0.0, 1.0)
					else:
						arr2[t2] = danger_prob(engine, q, t2, perspective, base)
			wp[q] = arr2
		elif not is_loaded():
			wp[q] = heuristic_wait_probs(engine, q, perspective)
	return {"tenpai": tp, "waits": wp, "learned": is_loaded() or use_dang, "danger_model": use_dang}

static func _rel_name(q: int, perspective: int) -> String:
	if perspective < 0 or q == perspective:
		return "座位%d" % q
	match (q - perspective + 4) % 4:
		1:
			return "下家"
		2:
			return "对家"
		3:
			return "上家"
	return "座位%d" % q

static func _suit_of(t: int) -> int:
	if t < 9:
		return 0
	if t < 18:
		return 1
	if t < 27:
		return 2
	return -1

## 单个对手的显式推断结果：
##   {"seat", "riichi", "tenpai_prob", "wait_probs", "wait_types": [按概率降序的牌型],
##    "suit_hint": -1/0/1/2 (主要警戒花色), "text": 中文描述}
static func analyze_seat(engine: MatchEngine, q: int, perspective: int = -1) -> Dictionary:
	var arr := wait_probs(engine, q, perspective)
	var tp := tenpai_prob(engine, q)
	return _pack_analysis(engine, q, perspective, tp, arr)

static func _pack_analysis(engine: MatchEngine, q: int, perspective: int, tp: float, arr: PackedFloat32Array) -> Dictionary:
	var best_p := 0.0
	for t in range(WAIT_DIM):
		if arr[t] > best_p:
			best_p = float(arr[t])
	var thr := maxf(0.12, best_p * 0.5)
	var idxs: Array[int] = []
	for t in range(WAIT_DIM):
		if float(arr[t]) >= thr:
			idxs.append(t)
	idxs.sort_custom(func(a: int, b: int) -> bool:
		if arr[a] != arr[b]:
			return arr[a] > arr[b]
		return a < b
	)
	if idxs.size() > 6:
		idxs.resize(6)
	var suit_hint := -1
	if not idxs.is_empty():
		var sc: Array[int] = [0, 0, 0]
		var tot := 0
		for t in idxs:
			var s := _suit_of(t)
			if s >= 0:
				sc[s] += 1
				tot += 1
		if tot >= 2:
			for s2 in range(3):
				if sc[s2] * 10 >= tot * 7:
					suit_hint = s2
	var names: Array[String] = []
	for t2 in idxs.slice(0, 4):
		names.append(ShanxiRules.tile_name(int(t2)))
	var st := ""
	if bool(engine.is_riichi[q]):
		st = "已报听"
	elif tp >= 0.5:
		st = "接近听牌(%.0f%%)" % [tp * 100.0]
	else:
		st = "未听迹象(%.0f%%)" % [tp * 100.0]
	var text := "%s %s" % [_rel_name(q, perspective), st]
	if not names.is_empty():
		text += "，警戒 " + "/".join(names)
	if suit_hint >= 0:
		text += "（偏%s色）" % [["万", "筒", "索"][suit_hint]]
	return {"seat": q, "riichi": bool(engine.is_riichi[q]), "tenpai_prob": tp, "wait_probs": arr,
		"wait_types": idxs, "suit_hint": suit_hint, "names": names, "text": text}

static func describe_seat(engine: MatchEngine, q: int, perspective: int = -1) -> String:
	return str(analyze_seat(engine, q, perspective).get("text", ""))

## 给座位 seat 的全部对手读牌提示（中文短句数组，按 下家/对家/上家 顺序）
static func hint_lines(engine: MatchEngine, seat: int) -> Array[String]:
	var out: Array[String] = []
	for oi in range(1, 4):
		var q: int = (seat + oi) % 4
		out.append(describe_seat(engine, q, seat))
	return out

## 采样用：此刻若 seat 打出牌型 t，会不会直接放铳（有对手已听 t 且可荣和/未过水）
static func is_dealin_tile(engine: MatchEngine, seat: int, t: int, opp_waits: Array = []) -> bool:
	if t < 0 or t >= 34:
		return false
	var rules: Dictionary = engine.get_shansi()
	if ShanxiRules.tile_point(t) < int(rules.get("minRonPoint", 6)):
		return false
	for q in range(4):
		if q == seat:
			continue
		if bool(engine.passed[q][t]):
			continue
		var waits: Array = opp_waits[q] if q < opp_waits.size() else []
		if waits.has(t):
			return true
	return false

## 计算某座位全部对手当前的听牌与待牌集合（采样标注用，读真实手牌，仅离线使用）：
## 返回 Array[4]：每项 Array[int] 待牌牌型（未听牌为空）
static func true_opp_waits(engine: MatchEngine, seat: int) -> Array:
	var rules: Dictionary = engine.get_shansi()
	var out: Array = [[], [], [], []]
	for q in range(4):
		if q == seat:
			continue
		var counts: Array[int] = ShanxiRules.counts34_from_ids(engine.hands[q])
		var mc: int = engine.melds[q].size()
		var sh := ShanxiRules.shanten(counts, mc, bool(rules.get("allowKokushi", false)))
		if sh != 0:
			continue
		out[q] = ShanxiRules.tenpai_waits(counts, mc, rules)
	return out