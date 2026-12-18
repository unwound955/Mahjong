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