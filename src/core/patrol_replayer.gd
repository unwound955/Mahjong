class_name PatrolReplayer
extends RefCounted
## 单局 JSONL 牌谱重放验证器。
## 用法：var res := PatrolReplayer.replay(record_dict)；res.ok 为 true 表示
## 同一 seed + 事件动作序列在同一规则引擎版本下可完整复现结果。

static func tile_type_from_str(s: String) -> int:
	if s == "":
		return -1
	var suit := s.substr(s.length() - 1, 1)
	var num := int(s.substr(0, s.length() - 1))
	if suit == "m":
		return num - 1 if num >= 1 and num <= 9 else -1
	if suit == "p":
		return 9 + num - 1 if num >= 1 and num <= 9 else -1
	if suit == "s":
		return 18 + num - 1 if num >= 1 and num <= 9 else -1
	if suit == "z":
		return 27 + num - 1 if num >= 1 and num <= 7 else -1
	return -1

static func _find_tile_for_discard(m: MatchEngine, seat: int, tile_type: int, tsumogiri: bool) -> int:
	if tsumogiri and m.drawn_tile_id >= 0 and (m.drawn_tile_id >> 2) == tile_type:
		return m.drawn_tile_id
	for tid in m.hands[seat]:
		var t: int = int(tid) >> 2
		if t != tile_type:
			continue
		if not tsumogiri and m.drawn_tile_id >= 0 and int(tid) == m.drawn_tile_id:
			continue
		return int(tid)
	# 兜底：手牌中同牌型任意一张
	for tid in m.hands[seat]:
		if (int(tid) >> 2) == tile_type:
			return int(tid)
	return -1

static func _fail(msg: String, idx: int, ev: Dictionary, m: MatchEngine) -> Dictionary:
	return {"ok": false, "error": "event[%d] %s: %s" % [idx, str(ev.get("t", "?")), msg], "engine": m}

## 牌谱只记录实际执行的鸣牌/胡结果，不记录被更高优先级压掉的落败宣言。
## 在复现 pon / minkan / ron 时，若引擎仍在等其它座位的表态，用跳过补齐未记录的表态以完成结算；
## 最终赢家仍由引擎按胡>杠>碰与逆时针最近优先裁决。
static func _submit_claim_and_flush(m: MatchEngine, seat: int, claim: Dictionary) -> bool:
	if m.phase != MatchEngine.Phase.WAIT_CLAIMS:
		return false
	if not m.submit_claim(seat, claim):
		return false
	var guard := 0
	while m.phase == MatchEngine.Phase.WAIT_CLAIMS and guard < 4:
		guard += 1
		var progressed := false
		for q in m.pending_claim_seats.duplicate():
			if m.phase != MatchEngine.Phase.WAIT_CLAIMS:
				break
			if not m.submitted_claims.has(int(q)):
				progressed = m.submit_claim(int(q), {"type": "skip"}) or progressed
		if not progressed:
			break
	return true

static func replay(record: Dictionary) -> Dictionary:
	var events: Array = record.get("events", [])
	if events.is_empty():
		return {"ok": false, "error": "empty events"}
	var cfg := RulesConfig.from_mode(str(record.get("match_mode", "4p_single")))
	var seed_val := int(record.get("seed", 0))
	if seed_val == 0:
		return {"ok": false, "error": "missing seed"}
	var m := MatchEngine.new()
	var start_scores: Array = []
	if record.has("start_scores"):
		for v in record["start_scores"]:
			start_scores.append(int(v))
	if start_scores.is_empty():
		# 兼容没有 start_scores 的旧牌谱：用终局分数减本局 deltas 倒推
		var deltas_pre: Array = record.get("result", {}).get("deltas", [])
		var end_scores: Array = record.get("result", {}).get("scores", [])
		for i in range(end_scores.size()):
			var d: int = int(deltas_pre[i]) if i < deltas_pre.size() else 0
			start_scores.append(int(end_scores[i]) - d)
	m.start_replay_round(cfg, seed_val, int(record.get("dealer", 0)), start_scores)

	for i in range(events.size()):
		var ev: Dictionary = events[i]
		var t := str(ev.get("t", ""))
		match t:
			"deal":
				var seat := int(ev.get("seat", -1))
				var exp_hand: Array = ev.get("hand", [])
				if seat < 0 or seat >= m.player_count:
					return _fail("bad seat", i, ev, m)
				var ids: Array = []
				for tid in m.hands[seat]:
					ids.append(int(tid))
				# 引擎 start_replay_round 已完成庄家首摸；deal 事件记录的是摸前 13 张
				if ids.size() == exp_hand.size() + 1 and m.drawn_tile_id >= 0 and seat == m.turn_seat:
					ids.erase(int(m.drawn_tile_id))
				var got: Array = []
				for tid in ids:
					got.append(PatrolRecorder.tile_str(int(tid)))
				if got != exp_hand:
					return _fail("deal hand mismatch seat=%d got=%d exp=%d" % [seat, got.size(), exp_hand.size()], i, ev, m)
			"draw":
				var seat := int(ev.get("seat", -1))
				var tt := tile_type_from_str(str(ev.get("tile", "")))
				if m.turn_seat != seat or m.drawn_tile_id < 0 or (m.drawn_tile_id >> 2) != tt:
					return _fail("draw mismatch state seat=%d drawn=%d phase=%d" % [m.turn_seat, m.drawn_tile_id, m.phase], i, ev, m)
			"discard":
				var seat := int(ev.get("seat", -1))
				var tt := tile_type_from_str(str(ev.get("tile", "")))
				var declare := false
				if i + 1 < events.size():
					var nx: Dictionary = events[i + 1]
					if str(nx.get("t", "")) == "riichi" and int(nx.get("seat", -1)) == seat and str(nx.get("tile", "")) == str(ev.get("tile", "")):
						declare = true
				if m.phase != MatchEngine.Phase.WAIT_SELF_ACTION or m.turn_seat != seat:
					return _fail("discard wrong phase/turn phase=%d turn=%d" % [m.phase, m.turn_seat], i, ev, m)
				var tid := _find_tile_for_discard(m, seat, tt, bool(ev.get("tsumogiri", false)))
				if tid < 0 or not m.do_discard(seat, tid, declare):
					return _fail("discard rejected tile=%s" % str(ev.get("tile", "")), i, ev, m)
			"riichi":
				var seat := int(ev.get("seat", -1))
				if not m.is_riichi[seat]:
					return _fail("riichi expected", i, ev, m)
			"skip":
				var seat := int(ev.get("seat", -1))
				if m.phase != MatchEngine.Phase.WAIT_CLAIMS or not m.submit_claim(seat, {"type": "skip"}):
					return _fail("skip rejected phase=%d" % m.phase, i, ev, m)
			"pon":
				var seat := int(ev.get("seat", -1))
				if not _submit_claim_and_flush(m, seat, {"type": "pon"}):
					return _fail("pon rejected phase=%d" % m.phase, i, ev, m)
			"kan":
				var seat := int(ev.get("seat", -1))
				var tt := tile_type_from_str(str(ev.get("tile", "")))
				var kind := str(ev.get("kind", ""))
				if kind == "ankan":
					if not m.do_ankan(seat, tt):
						return _fail("ankan rejected", i, ev, m)
				elif kind == "kakan":
					var tid := -1
					for h_tid in m.hands[seat]:
						if (int(h_tid) >> 2) == tt:
							tid = int(h_tid)
							break
					if tid < 0 or not m.do_shouminkan(seat, tid):
						return _fail("kakan rejected", i, ev, m)
				elif kind == "minkan":
					if not _submit_claim_and_flush(m, seat, {"type": "daiminkan"}):
						return _fail("minkan rejected", i, ev, m)
				else:
					return _fail("unknown kan kind %s" % kind, i, ev, m)
			"hora":
				var seat := int(ev.get("seat", -1))
				if bool(ev.get("chankan", false)):
					var kan_seat := int(ev.get("from", -1))
					var tt := tile_type_from_str(str(ev.get("tile", "")))
					var tid := -1
					for h_tid in m.hands[kan_seat]:
						if (int(h_tid) >> 2) == tt:
							tid = int(h_tid)
							break
					if tid < 0 or not m.do_shouminkan(kan_seat, tid):
						return _fail("chankan replay rejected", i, ev, m)
				elif bool(ev.get("tsumo", false)):
					if not m.do_tsumo(seat):
						return _fail("tsumo rejected", i, ev, m)
				else:
					if not _submit_claim_and_flush(m, seat, {"type": "ron"}):
						return _fail("ron rejected phase=%d" % m.phase, i, ev, m)
				if int(m.last_round_result.get("winner", -1)) != seat and m.phase == MatchEngine.Phase.ROUND_OVER:
					return _fail("winner mismatch expected seat=%d got=%s" % [seat, str(m.last_round_result.get("winner", -1))], i, ev, m)
			"ryuukyoku":
				if str(m.last_round_result.get("type", "")) != "draw":
					return _fail("ryuukyoku expected", i, ev, m)
			_:
				return _fail("unknown event type", i, ev, m)

		if m.phase == MatchEngine.Phase.ROUND_OVER and i < events.size() - 1 and str(events[i + 1].get("t", "")) != "ryuukyoku":
			# 结算后不应还有动作事件（防守性检查）
			if str(events[i + 1].get("t", "")) in ["draw", "discard", "pon", "kan", "riichi", "skip"]:
				return _fail("events after round over", i, ev, m)

	var exp_deltas: Array = record.get("result", {}).get("deltas", [])
	var got_deltas: Array = m.last_round_result.get("deltas", [])
	if exp_deltas.size() != got_deltas.size():
		return {"ok": false, "error": "deltas size mismatch phase=%d pending=%s submitted=%s res=%s" % [m.phase, str(m.pending_claim_seats), str(m.submitted_claims.keys()), str(m.last_round_result.get("type", ""))], "engine": m}
	for i in range(exp_deltas.size()):
		if int(exp_deltas[i]) != int(got_deltas[i]):
			return {"ok": false, "error": "deltas mismatch expected=%s got=%s" % [str(exp_deltas), str(got_deltas)], "engine": m}
	return {"ok": true, "error": "", "engine": m, "events": events.size()}