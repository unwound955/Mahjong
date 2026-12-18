extends SceneTree
## 构造真实局面，导出上游 _extract_v2_features 的 tf/gf 作为对拍基准。
## 不驱动对局循环，直接装配引擎字段，覆盖：开局/中盘/对手立直/自己副露/染手/鸣牌模式。

const OUT := "res://dev_tools/nn_feat.json"

var e: MatchEngine


func _mk_engine() -> MatchEngine:
	var eng := MatchEngine.new()
	eng.player_count = 4
	eng.rules.aka_dora_enabled = true
	eng.rules.kuitan_allowed = true
	eng.round_wind = 0
	eng.round_index = 1
	eng.dealer_seat = 1
	eng.honba = 2
	eng.riichi_sticks = 1
	eng.dora_count = 1
	eng.scores = [31200, 22800, 29900, 16100]
	eng.dead_wall = []
	for i in range(14):
		eng.dead_wall.append(-1)
	eng.dead_wall[4] = 36      # 4万 作为宝牌指示牌 -> 宝牌 5万
	eng.wall = []
	for i in range(42):
		eng.wall.append(i)
	eng.hands = [[], [], [], []]
	eng.melds = [[], [], [], []]
	eng.discards = [[], [], [], []]
	eng.kitas = [[], [], [], []]
	eng.is_riichi = [false, false, false, false]
	eng.riichi_discard_index = [-1, -1, -1, -1]
	eng.drawn_tile_id = -1
	eng.last_discard_tile_id = -1
	eng.last_discard_seat = -1
	return eng


func _hand_from(spec: Array) -> Array:
	## spec: [[type, count], ...] -> 牌 id 列表（赤 5 用 copy 0）
	var out: Array[int] = []
	for pair in spec:
		var t: int = int(pair[0])
		var n: int = int(pair[1])
		for i in range(n):
			out.append(t * 4 + i)
	return out


func _discard(tile_id: int, tsumogiri: bool, riichi_tile: bool = false, called: bool = false) -> Dictionary:
	return {"tile_id": tile_id, "is_tsumogiri": tsumogiri, "is_riichi_tile": riichi_tile, "called": called}


func _meld(kind: String, tiles: Array, from_seat: int) -> Dictionary:
	return {"type": kind, "tiles": tiles, "from_seat": from_seat}


## 复刻 _score_self_candidates 里的预计算
func _self_arrays(eng: MatchEngine, seat: int) -> Dictionary:
	var hand: Array[int] = eng.hands[seat]
	var h_cnt := MahjongTile.counts34_from_ids(hand)
	var meld_cnt: int = (eng.melds[seat] as Array).size()
	var vis := eng.get_visible_counts34(seat)
	var own_rset := {}
	for d in eng.discards[seat]:
		own_rset[int(d["tile_id"]) >> 2] = true
	var dora_mult: Array[int] = []; dora_mult.resize(34); dora_mult.fill(0)
	for di in eng.get_dora_indicators():
		dora_mult[MahjongTile.next_dora_type(int(di) >> 2, false)] += 1

	var sh_arr: Array[int] = []; sh_arr.resize(34); sh_arr.fill(99)
	var uk_arr: Array[int] = []; uk_arr.resize(34); uk_arr.fill(0)
	var furi_arr: Array[int] = []; furi_arr.resize(34); furi_arr.fill(0)
	var dw_arr: Array[int] = []; dw_arr.resize(34); dw_arr.fill(0)
	var can_r_arr: Array[int] = []; can_r_arr.resize(34); can_r_arr.fill(0)

	var min_sh := 99
	for t in range(34):
		if h_cnt[t] <= 0: continue
		h_cnt[t] -= 1
		sh_arr[t] = ShantenCalc.calc_shanten(h_cnt, meld_cnt)
		h_cnt[t] += 1
		if sh_arr[t] < min_sh: min_sh = sh_arr[t]

	var best_uk := 0
	for t in range(34):
		if h_cnt[t] <= 0 or sh_arr[t] > min_sh + 1: continue
		h_cnt[t] -= 1
		var uk := ShantenCalc.calc_ukeire(h_cnt, meld_cnt, vis)
		h_cnt[t] += 1
		uk_arr[t] = int(uk["count"])
		if sh_arr[t] == min_sh and uk_arr[t] > best_uk: best_uk = uk_arr[t]
		if sh_arr[t] == 0:
			for wt in uk["tiles"]:
				var wti := int(wt)
				if own_rset.has(wti): furi_arr[t] = 1
				if dora_mult[wti] > 0 or wti == 4 or wti == 13 or wti == 22: dw_arr[t] = 1

	var ch_sh := ShantenCalc.calc_chiitoi_shanten(h_cnt) if meld_cnt == 0 else 6
	return {"sh": sh_arr, "uk": uk_arr, "furi": furi_arr, "dw": dw_arr, "min": min_sh,
		"best": best_uk, "ch": ch_sh, "can_r": can_r_arr}


func _claim_arrays(eng: MatchEngine, seat: int) -> Dictionary:
	var hand: Array[int] = eng.hands[seat]
	var h_cnt := MahjongTile.counts34_from_ids(hand)
	var meld_cnt: int = (eng.melds[seat] as Array).size()
	var vis := eng.get_visible_counts34(seat)
	var sh_before := ShantenCalc.calc_shanten(h_cnt, meld_cnt)
	var uk := ShantenCalc.calc_ukeire(h_cnt, meld_cnt, vis)
	var waits: Array[int] = []; waits.resize(34); waits.fill(0)
	if sh_before == 0:
		for wt in uk["tiles"]: waits[int(wt)] = 1
	var ch_sh := ShantenCalc.calc_chiitoi_shanten(h_cnt) if meld_cnt == 0 else 6
	return {"sh": sh_before, "uk": int(uk["count"]), "waits": waits, "ch": ch_sh}


func _dump(tag: String, eng: MatchEngine, seat: int, is_claim: bool, claim_t: int) -> Dictionary:
	var a := _claim_arrays(eng, seat) if is_claim else _self_arrays(eng, seat)
	var zeros: Array[int] = []; zeros.resize(34); zeros.fill(0)
	var tf: PackedFloat32Array
	var gf: PackedFloat32Array
	if is_claim:
		var f := NnAi4P._extract_v2_features(eng, seat, true, claim_t, a["waits"], zeros, zeros, zeros, zeros, zeros,
			int(a["sh"]), 0, int(a["ch"]))
		tf = f[0]; gf = f[1]
	else:
		var f2 := NnAi4P._extract_v2_features(eng, seat, false, -1, zeros, a["can_r"], a["sh"], a["uk"],
			a["furi"], a["dw"], int(a["min"]), int(a["best"]), int(a["ch"]))
		tf = f2[0]; gf = f2[1]
	return {
		"tag": tag, "seat": seat, "is_claim": is_claim,
		"state": _state_json(eng, seat),
		"pre": a,
		"tf": _flat(tf), "gf": _flat(gf),
	}


func _flat(a: PackedFloat32Array) -> Array:
	var out: Array = []
	for i in range(a.size()): out.append(float(a[i]))
	return out


func _state_json(eng: MatchEngine, seat: int) -> Dictionary:
	var hand: Array = []
	for t in eng.hands[seat]: hand.append(int(t))
	var melds: Array = []
	for s in range(4):
		var per: Array = []
		for m in eng.melds[s]:
			var tiles: Array = []
			for t in m["tiles"]: tiles.append(int(t))
			per.append({"type": m["type"], "tiles": tiles, "from_seat": int(m.get("from_seat", -1))})
		melds.append(per)
	var discards: Array = []
	for s in range(4):
		var per: Array = []
		for d in eng.discards[s]:
			per.append({"tile_id": int(d["tile_id"]), "is_tsumogiri": bool(d.get("is_tsumogiri", false)),
				"is_riichi_tile": bool(d.get("is_riichi_tile", false)), "called": bool(d.get("called", false))})
		discards.append(per)
	return {
		"hand": hand, "melds": melds, "discards": discards,
		"is_riichi": eng.is_riichi, "riichi_discard_index": eng.riichi_discard_index,
		"scores": eng.scores, "dealer_seat": eng.dealer_seat,
		"round_wind": eng.round_wind, "round_index": eng.round_index,
		"honba": eng.honba, "riichi_sticks": eng.riichi_sticks,
		"wall_remaining": eng.get_wall_remaining(),
		"dora_indicators": eng.get_dora_indicators(),
		"drawn_tile_id": eng.drawn_tile_id,
		"last_discard_tile_id": eng.last_discard_tile_id,
		"last_discard_seat": eng.last_discard_seat,
		"discard_log": eng.replay_log,
		"aka": eng.rules.aka_dora_enabled,
		"max_round_wind": eng.rules.max_round_wind(),
		"max_round_index": eng.rules.max_rounds_in_wind() - 1,
	}


func _init() -> void:
	NnAi4P.load_weights(NnAi4P.TIER_WEIGHTS_PATHS["hard"], "hard", true)
	var cases: Array = []

	# A. 开局（无人立直、无弃牌）
	var e1 := _mk_engine()
	e1.hands[0] = _hand_from([[0,1],[1,1],[2,1],[4,2],[9,1],[10,1],[11,1],[18,1],[19,1],[20,1],[27,1],[31,1],[33,1],[4,1]])
	e1.drawn_tile_id = 16
	e1.turn_seat = 0
	cases.append(_dump("A_开局", e1, 0, false, -1))

	# B. 中盘：四家弃牌、自己一向听、有食断无
	var e2 := _mk_engine()
	e2.hands[0] = _hand_from([[1,1],[2,1],[3,1],[10,1],[11,1],[12,1],[19,2],[20,1],[21,1],[27,1],[27,1],[31,1],[33,1]])
	e2.drawn_tile_id = 19 * 4 + 1
	e2.discards[0] = [_discard(8 * 4, true), _discard(13 * 4, false), _discard(31 * 4, true)]
	e2.discards[1] = [_discard(0 * 4, true), _discard(33 * 4, false), _discard(27 * 4, true), _discard(9 * 4, true)]
	e2.discards[2] = [_discard(17 * 4, true), _discard(4 * 4, false)]
	e2.discards[3] = [_discard(26 * 4, true), _discard(25 * 4, true), _discard(33 * 4, false), _discard(22 * 4, true)]
	e2.last_discard_tile_id = 22 * 4
	e2.last_discard_seat = 3
	cases.append(_dump("B_中盘", e2, 0, false, -1))

	# C. 下家立直 + 其立直宣言牌 + 立直后舍牌
	var e3 := _mk_engine()
	e3.hands[0] = _hand_from([[3,1],[4,1],[5,1],[12,1],[13,2],[14,1],[22,1],[23,1],[24,1],[28,1],[30,2],[32,1],[33,1]])
	e3.drawn_tile_id = 33 * 4
	e3.is_riichi = [false, true, false, false]
	e3.riichi_discard_index = [-1, 3, -1, -1]
	e3.discards[1] = [_discard(8 * 4, true), _discard(16 * 4, true), _discard(24 * 4, true),
		_discard(6 * 4, false, true), _discard(7 * 4, true), _discard(30 * 4, true)]
	e3.discards[0] = [_discard(31 * 4, true), _discard(9 * 4, false), _discard(32 * 4, true), _discard(19 * 4, false)]
	e3.discards[2] = [_discard(1 * 4, true), _discard(11 * 4, true), _discard(20 * 4, false), _discard(17 * 4, true)]
	e3.discards[3] = [_discard(2 * 4, true), _discard(15 * 4, true), _discard(33 * 4, true), _discard(18 * 4, false)]
	e3.replay_log = [
		{"event": "discard", "seat": 1, "tile": 8 * 4, "riichi": false},
		{"event": "discard", "seat": 2, "tile": 1 * 4, "riichi": false},
		{"event": "discard", "seat": 3, "tile": 2 * 4, "riichi": false},
		{"event": "discard", "seat": 0, "tile": 31 * 4, "riichi": false},
		{"event": "discard", "seat": 1, "tile": 16 * 4, "riichi": false},
		{"event": "discard", "seat": 2, "tile": 11 * 4, "riichi": false},
		{"event": "discard", "seat": 3, "tile": 15 * 4, "riichi": false},
		{"event": "discard", "seat": 0, "tile": 9 * 4, "riichi": false},
		{"event": "discard", "seat": 1, "tile": 24 * 4, "riichi": false},
		{"event": "discard", "seat": 2, "tile": 20 * 4, "riichi": false},
		{"event": "discard", "seat": 1, "tile": 6 * 4, "riichi": true},
		{"event": "discard", "seat": 3, "tile": 33 * 4, "riichi": false},
		{"event": "discard", "seat": 0, "tile": 32 * 4, "riichi": false},
		{"event": "discard", "seat": 1, "tile": 7 * 4, "riichi": false},
		{"event": "discard", "seat": 2, "tile": 17 * 4, "riichi": false},
		{"event": "discard", "seat": 3, "tile": 18 * 4, "riichi": false},
		{"event": "discard", "seat": 0, "tile": 19 * 4, "riichi": false},
		{"event": "discard", "seat": 1, "tile": 30 * 4, "riichi": false},
	]
	e3.last_discard_tile_id = 30 * 4
	e3.last_discard_seat = 1
	cases.append(_dump("C_对手立直", e3, 0, false, -1))

	# D. 自己有碰 + 明杠
	var e4 := _mk_engine()
	e4.hands[0] = _hand_from([[5,1],[6,1],[7,1],[14,1],[15,1],[17,1],[25,1],[26,1],[27,1],[29,1]])
	e4.drawn_tile_id = 29 * 4
	e4.melds[0] = [_meld("pon", [18 * 4, 18 * 4 + 1, 18 * 4 + 2], 2),
		_meld("minkan", [32 * 4, 32 * 4 + 1, 32 * 4 + 2, 32 * 4 + 3], 1)]
	e4.discards[0] = [_discard(0 * 4, true), _discard(23 * 4, false)]
	e4.discards[2] = [_discard(18 * 4 + 2, false, false, true)]
	e4.discards[1] = [_discard(32 * 4 + 2, true, false, true), _discard(3 * 4, true)]
	e4.discards[3] = [_discard(10 * 4, true), _discard(28 * 4, true)]
	cases.append(_dump("D_副露", e4, 0, false, -1))

	# E. 对家染手（万子副露多）+ 自己清一色苗头
	var e5 := _mk_engine()
	e5.hands[0] = _hand_from([[0,2],[1,1],[2,1],[3,1],[4,2],[5,1],[6,1],[7,1],[8,2]])
	e5.drawn_tile_id = 0 * 4 + 1
	e5.melds[2] = [_meld("chi", [0 * 4, 1 * 4, 2 * 4], 1),
		_meld("pon", [5 * 4, 5 * 4 + 1, 5 * 4 + 2], 3)]
	e5.discards[2] = [_discard(7 * 4, true), _discard(10 * 4, false, false, true),
		_discard(13 * 4, true), _discard(26 * 4, true)]
	e5.discards[1] = [_discard(0 * 4, true, false, true), _discard(1 * 4, true, false, true)]
	e5.discards[3] = [_discard(5 * 4 + 2, true, false, true)]
	e5.discards[0] = [_discard(33 * 4, true)]
	cases.append(_dump("E_染手", e5, 0, false, -1))

	# F. 鸣牌模式：上家打出 3万，手上有 23 万与 24 万两种吃
	var e6 := _mk_engine()
	e6.hands[0] = _hand_from([[1,1],[2,1],[3,1],[4,1],[10,1],[11,1],[12,1],[19,1],[20,1],[25,1],[26,1],[31,1],[32,1]])
	e6.discards[3] = [_discard(2 * 4, false)]
	e6.last_discard_tile_id = 2 * 4
	e6.last_discard_seat = 3
	cases.append(_dump("F_鸣牌", e6, 0, true, 2))

	var f := FileAccess.open(OUT, FileAccess.WRITE)
	f.store_string(JSON.stringify(cases))
	f.close()
	print("FEAT_DONE %d cases" % cases.size())
	quit(0)
