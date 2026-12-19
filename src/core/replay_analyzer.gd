class_name ReplayAnalyzer
extends RefCounted
## Reconstructs exact MatchEngine snapshots from saved replay JSON rounds and runs
## Master-tier neural AI analysis (NnAi4P / NnAi3P Policy Logits + Softmax) with caching.

var _round_data: Dictionary = {}
var _round_key: String = ""
var _cache: Dictionary = {} # "seat:step_idx" -> analysis Dictionary
var _decision_steps: Dictionary = {} # seat -> Array[int]
var _scan_cursor: Dictionary = {} # seat -> next index in _decision_steps[seat] to analyze
var _step_furiten_state: Dictionary = {} # "seat:step_idx" -> [temp_furiten, riichi_furiten]

func bind_round(round_data: Dictionary, round_key: String) -> void:
	if _round_key == round_key and not _round_data.is_empty():
		return
	_round_data = round_data
	_round_key = round_key
	_cache.clear()
	_decision_steps.clear()
	_scan_cursor.clear()
	_step_furiten_state.clear()

static func _init_engine_from_start(rs: Dictionary, step_seed: int) -> Dictionary:
	var pcount: int = int(rs.get("player_count", 4))
	var mode_str: String = str(rs.get("match_mode", "3p_east" if pcount == 3 else "4p_east"))

	var eng := MatchEngine.new()
	eng.rules = RulesConfig.from_mode(mode_str)
	eng.shansi = eng.rules.shansi_rules
	eng.passed = eng._make_passed()
	eng.wait_types = [[], [], [], []]
	eng.rules.aka_dora_enabled = bool(rs.get("aka_dora_enabled", true))
	eng.rules.kuitan_allowed = bool(rs.get("kuitan_allowed", true))
	eng.player_count = pcount
	eng.rng.seed = 20260001 + int(rs.get("round_wind", 0)) * 100 + int(rs.get("round_index", 0)) * 10 + step_seed

	eng.round_wind = int(rs.get("round_wind", 0))
	eng.round_index = int(rs.get("round_index", 0))
	eng.dealer_seat = int(rs.get("dealer", 0))
	eng.honba = int(rs.get("honba", 0))
	eng.riichi_sticks = int(rs.get("riichi_sticks", 0))

	eng.scores = []
	var raw_scores: Array = rs.get("scores", [])
	for s in range(pcount):
		eng.scores.append(int(raw_scores[s]) if s < raw_scores.size() else eng.rules.starting_points)

	eng.hands = []
	eng.melds = []
	eng.discards = []
	eng.kitas = []
	eng.is_riichi = []
	eng.is_double_riichi = []
	eng.ippatsu_active = []
	eng.temp_furiten = []
	eng.riichi_furiten = []
	eng.riichi_discard_index = []
	eng.turns_taken = []
	var raw_hands: Array = rs.get("hands", [])
	for s in range(pcount):
		var sh: Array[int] = []
		if s < raw_hands.size():
			for tid in raw_hands[s]:
				sh.append(int(tid))
		eng.hands.append(sh)
		eng.melds.append([])
		eng.discards.append([])
		eng.kitas.append([])
		eng.is_riichi.append(false)
		eng.is_double_riichi.append(false)
		eng.ippatsu_active.append(false)
		eng.temp_furiten.append(false)
		eng.riichi_furiten.append(false)
		eng.riichi_discard_index.append(-1)
		eng.turns_taken.append(0)

	# Populate dead_wall slots 4..8 with active Dora indicators so engine.get_dora_indicators() matches
	eng.dead_wall = []
	eng.dead_wall.resize(14)
	eng.dead_wall.fill(0)
	var init_dora: Array = rs.get("dora_indicators", [])
	eng.dora_count = maxi(1, mini(init_dora.size(), 5))
	for i in range(mini(init_dora.size(), 5)):
		eng.dead_wall[4 + i] = int(init_dora[i])

	var wall_rem: int = int(rs.get("wall_remaining", 55 if pcount == 3 else 70))
	eng.total_kans = 0
	eng.first_turn_intact = true
	eng.rinshan_pending = false
	eng.drawn_tile_id = -1
	eng.turn_seat = eng.dealer_seat
	eng.last_discard_tile_id = -1
	eng.last_discard_seat = -1
	eng.forbidden_discard_types = []
	eng.phase = MatchEngine.Phase.WAIT_SELF_ACTION
	eng.replay_log = [rs]
	eng.wall = []
	eng.wall.resize(maxi(0, wall_rem))
	eng.wall.fill(0)
	return {"eng": eng, "wall_rem": wall_rem}

static func _apply_replay_event(eng: MatchEngine, ev: Dictionary, wall_rem: int) -> int:
	var pcount: int = eng.player_count
	eng.replay_log.append(ev)
	var etype := str(ev.get("event", ""))
	if etype == "draw" and ev.has("tenpai"):
		etype = "round_draw"
	match etype:
		"draw":
			var s := int(ev.get("seat", 0))
			var tid := int(ev.get("tile", -1))
			if tid >= 0:
				(eng.hands[s] as Array).append(tid)
			eng.turn_seat = s
			eng.drawn_tile_id = tid
			eng.rinshan_pending = bool(ev.get("rinshan", false))
			eng.forbidden_discard_types.clear()
			eng.temp_furiten[s] = false
			eng.phase = MatchEngine.Phase.WAIT_SELF_ACTION
			if ev.has("wall_remaining"):
				wall_rem = int(ev["wall_remaining"])
			else:
				wall_rem = maxi(0, wall_rem - 1)
		"discard":
			var s := int(ev.get("seat", 0))
			var tid := int(ev.get("tile", -1))
			var h: Array = eng.hands[s]
			var pos := h.find(tid)
			if pos != -1:
				h.remove_at(pos)
			var sorted_h: Array[int] = []
			for htid in h:
				sorted_h.append(int(htid))
			MahjongTile.sort_ids(sorted_h)
			eng.hands[s] = sorted_h
			var ri := bool(ev.get("riichi", false))
			var tsumo_giri := bool(ev.get("tsumogiri", tid == eng.drawn_tile_id))
			if ri:
				eng.is_riichi[s] = true
				eng.riichi_discard_index[s] = (eng.discards[s] as Array).size()
				# 恢复报听听口（报听后的暗杠/加杠需要校验听口不变）
				var cw := ShanxiRules.counts34_from_ids(h)
				eng.wait_types[s] = ShanxiRules.tenpai_waits(cw, (eng.melds[s] as Array).size(), eng.shansi)
				eng.is_double_riichi[s] = eng.first_turn_intact and eng.turns_taken[s] == 0
				eng.ippatsu_active[s] = true
			else:
				eng.ippatsu_active[s] = false
			(eng.discards[s] as Array).append({
				"tile_id": tid,
				"is_riichi_tile": ri,
				"is_tsumogiri": tsumo_giri,
				"called": false,
			})
			eng.turns_taken[s] += 1
			eng.drawn_tile_id = -1
			eng.rinshan_pending = false
			eng.forbidden_discard_types.clear()
			eng.temp_furiten[s] = false
			eng.last_discard_tile_id = tid
			eng.last_discard_seat = s
			eng.phase = MatchEngine.Phase.WAIT_CLAIMS
			if ev.has("scores"):
				var sc_arr: Array = ev["scores"]
				for si in range(mini(sc_arr.size(), pcount)):
					eng.scores[si] = int(sc_arr[si])
			if ev.has("riichi_sticks"):
				eng.riichi_sticks = int(ev["riichi_sticks"])
			if ev.has("passed"):
				# 山西扣点：过水不胡锁定按牌记录，事件若带 passed 快照则恢复（特征 117..150 依赖它）
				var ps: Array = ev["passed"]
				for si in range(mini(ps.size(), eng.passed.size())):
					var row: Array = ps[si]
					while (eng.passed[si] as Array).size() < 34:
						(eng.passed[si] as Array).append(false)
					for ti in range(mini(row.size(), 34)):
						eng.passed[si][ti] = bool(row[ti])
			var all_took := true
			for si in range(pcount):
				if eng.turns_taken[si] == 0:
					all_took = false
					break
			if all_took:
				eng.first_turn_intact = false
		"chi", "pon", "daiminkan":
			var s := int(ev.get("seat", 0))
			var fs := int(ev.get("from", 0))
			var ctid := int(ev.get("called_tile", -1))
			var mtiles: Array[int] = []
			for t in ev.get("tiles", []):
				var ti := int(t)
				mtiles.append(ti)
				if ti != ctid:
					(eng.hands[s] as Array).erase(ti)
			var f_disc: Array = eng.discards[fs]
			if not f_disc.is_empty():
				f_disc[-1]["called"] = true
			(eng.melds[s] as Array).append({"type": etype, "tiles": mtiles, "from": fs, "called_tile": ctid})
			eng.first_turn_intact = false
			for si in range(pcount):
				eng.ippatsu_active[si] = false
			eng.turn_seat = s
			eng.drawn_tile_id = -1
			eng.forbidden_discard_types.clear()
			if etype == "pon":
				eng.forbidden_discard_types.append(ctid >> 2)
			elif etype == "chi":
				var ct := ctid >> 2
				eng.forbidden_discard_types.append(ct)
				var other_t: Array[int] = []
				for ti in mtiles:
					if ti != ctid:
						other_t.append(ti >> 2)
				if other_t.size() == 2:
					other_t.sort()
					var suit_c := ct / 9
					if other_t[0] == ct + 1 and other_t[1] == ct + 2 and (ct % 9) <= 5 and (ct + 3) / 9 == suit_c:
						eng.forbidden_discard_types.append(ct + 3)
					elif other_t[0] == ct - 2 and other_t[1] == ct - 1 and (ct % 9) >= 3 and (ct - 3) / 9 == suit_c:
						eng.forbidden_discard_types.append(ct - 3)
			elif etype == "daiminkan":
				eng.total_kans += 1
			eng.phase = MatchEngine.Phase.WAIT_SELF_ACTION
		"kan":
			var s := int(ev.get("seat", 0))
			var kkind := str(ev.get("kan_kind", ""))
			var ktiles: Array[int] = []
			for t in ev.get("tiles", []):
				ktiles.append(int(t))
			if ev.has("dora_indicators"):
				var d_inds: Array = ev["dora_indicators"]
				eng.dora_count = maxi(1, mini(d_inds.size(), 5))
				for i in range(mini(d_inds.size(), 5)):
					eng.dead_wall[4 + i] = int(d_inds[i])
			if kkind == "ankan":
				for t in ktiles:
					(eng.hands[s] as Array).erase(t)
				(eng.melds[s] as Array).append({"type": "ankan", "tiles": ktiles})
			elif (kkind == "shouminkan" or kkind == "kakan") and not ktiles.is_empty():
				var kt := ktiles[-1]
				(eng.hands[s] as Array).erase(kt)
				for m in eng.melds[s]:
					if m["type"] == "pon" and MahjongTile.type_of(int(m["tiles"][0])) == (kt >> 2):
						m["type"] = "shouminkan"
						(m["tiles"] as Array).append(kt)
						break
			eng.total_kans = int(ev.get("total_kans", eng.total_kans + (0 if kkind == "daiminkan" else 1)))
			eng.first_turn_intact = false
			for si in range(pcount):
				eng.ippatsu_active[si] = false
			eng.drawn_tile_id = -1
		"kita":
			var s := int(ev.get("seat", 0))
			var tid := int(ev.get("tile", -1))
			(eng.hands[s] as Array).erase(tid)
			(eng.kitas[s] as Array).append(tid)
			eng.first_turn_intact = false
			for si in range(pcount):
				eng.ippatsu_active[si] = false
			eng.drawn_tile_id = -1
		"tsumo", "ron", "round_draw", "abort":
			eng.phase = MatchEngine.Phase.ROUND_OVER
			if ev.has("scores"):
				var sc_arr: Array = ev["scores"]
				for si in range(mini(sc_arr.size(), pcount)):
					eng.scores[si] = int(sc_arr[si])
	# 山西扣点：杠分（暗杠/加杠/明杠）即时结算，事件里带的 scores 快照需要恢复，否则分数特征与采样时刻不一致
	if ev.has("scores") and not (etype in ["discard", "tsumo", "ron", "round_draw", "abort"]):
		var sc_any: Array = ev["scores"]
		for si in range(mini(sc_any.size(), pcount)):
			eng.scores[si] = int(sc_any[si])
	return wall_rem

static func build_engine_at(round_data: Dictionary, step_idx: int) -> MatchEngine:
	var rs: Dictionary = round_data.get("start", {})
	var steps: Array = round_data.get("steps", [])
	var init := _init_engine_from_start(rs, step_idx)
	var eng: MatchEngine = init["eng"]
	var wall_rem: int = int(init["wall_rem"])
	var n := mini(step_idx, steps.size())
	for idx in range(n):
		wall_rem = _apply_replay_event(eng, steps[idx], wall_rem)
	eng.wall.resize(maxi(0, wall_rem))
	return eng

static func _extract_actual_self_action(ev: Dictionary) -> Dictionary:
	var etype := str(ev.get("event", ""))
	if etype == "discard":
		var tid := int(ev.get("tile", -1))
		var t := tid >> 2
		var ri := bool(ev.get("riichi", false))
		return {
			"key": ("riichi:%d" % t) if ri else ("discard:%d" % t),
			"action": "riichi" if ri else "discard",
			"tile_type": t,
			"tile_id": tid,
		}
	elif etype == "kita":
		var tid := int(ev.get("tile", -1))
		return {
			"key": "kita:30",
			"action": "kita",
			"tile_type": 30,
			"tile_id": tid,
		}
	elif etype == "kan":
		var kkind := str(ev.get("kan_kind", "ankan"))
		var ktiles: Array = ev.get("tiles", [])
		var tid := int(ktiles[-1]) if not ktiles.is_empty() else -1
		var t := (tid >> 2) if tid >= 0 else -1
		return {
			"key": "%s:%d" % [kkind, t],
			"action": kkind,
			"tile_type": t,
			"tile_id": tid,
		}
	return {}

static func _extract_actual_claim_action(ev: Dictionary, seat: int, claim_tile_id: int) -> Dictionary:
	var etype := str(ev.get("event", ""))
	var ev_seat := int(ev.get("seat", -1))
	if ev_seat == seat:
		if etype == "pon":
			return {"key": "pon", "action": "pon", "tile_type": claim_tile_id >> 2, "tile_id": claim_tile_id}
		if etype == "daiminkan":
			return {"key": "daiminkan", "action": "daiminkan", "tile_type": claim_tile_id >> 2, "tile_id": claim_tile_id}
		if etype == "chi":
			var ct := claim_tile_id >> 2
			var ctid := int(ev.get("called_tile", claim_tile_id))
			var others: Array[int] = []
			for t in ev.get("tiles", []):
				if int(t) != ctid:
					others.append(int(t) >> 2)
			others.sort()
			var ckey := "chi_low"
			if others.size() == 2:
				if others[0] == ct + 1 and others[1] == ct + 2:
					ckey = "chi_low"
				elif others[0] == ct - 1 and others[1] == ct + 1:
					ckey = "chi_mid"
				elif others[0] == ct - 2 and others[1] == ct - 1:
					ckey = "chi_high"
			return {"key": ckey, "action": "chi", "tile_type": ct, "tile_id": claim_tile_id}
	# If another player won a higher-priority call on the same discard, skip grading
	if etype in ["ron", "pon", "daiminkan"] and ev_seat != seat:
		return {"overridden": true}
	return {"key": "skip", "action": "skip", "tile_type": -1, "tile_id": claim_tile_id}

static func _array_has_int(arr: Array, target: int) -> bool:
	for v in arr:
		if int(v) == target:
			return true
	return false

static func _classify_grade(is_best: bool, prob: float, delta: float) -> String:
	if is_best or delta <= 0.15:
		return "optimal"
	if prob >= 0.18 or delta <= 1.20:
		return "good"
	if prob >= 0.05 or delta <= 2.60:
		return "inaccuracy"
	return "mistake"

func get_decision_steps(seat: int) -> Array[int]:
	if _decision_steps.has(seat):
		return _decision_steps[seat]
	var out: Array[int] = []
	var steps: Array = _round_data.get("steps", [])
	if steps.size() < 2:
		_decision_steps[seat] = out
		_scan_cursor[seat] = 0
		return out

	var rs: Dictionary = _round_data.get("start", {})
	var init := _init_engine_from_start(rs, 0)
	var eng: MatchEngine = init["eng"]
	var wall_rem: int = int(init["wall_rem"])

	for idx in range(1, steps.size()):
		var prev_ev: Dictionary = steps[idx - 1]
		var next_ev: Dictionary = steps[idx]
		wall_rem = _apply_replay_event(eng, prev_ev, wall_rem)
		eng.wall.resize(maxi(0, wall_rem))

		var ptype := str(prev_ev.get("event", ""))
		var pseat := int(prev_ev.get("seat", -1))
		var ntype := str(next_ev.get("event", ""))
		var nseat := int(next_ev.get("seat", -1))
		if ptype == "draw" and prev_ev.has("tenpai"):
			continue
		if seat < 0 or seat >= eng.player_count:
			continue

		# Self decision: seat just drew or called chi/pon and chooses discard/riichi/kita/ankan/shouminkan
		if (ptype == "draw" or ptype == "chi" or ptype == "pon") and pseat == seat:
			if nseat == seat and (ntype == "discard" or ntype == "kita" or ntype == "kan"):
				var acts := eng.get_self_actions(seat)
				if not bool(acts.get("can_tsumo", false)):
					if not eng.is_riichi[seat]:
						out.append(idx)
					elif not (acts.get("ankan_types", []) as Array).is_empty() or not (acts.get("kita_tiles", []) as Array).is_empty() or not (acts.get("shouminkan_tiles", []) as Array).is_empty():
						out.append(idx)
		# Genuine claim decision: another seat discarded and `seat` had a legal chi/pon/daiminkan option
		elif ptype == "discard" and pseat != seat:
			var fk := "%d:%d" % [seat, idx]
			_step_furiten_state[fk] = [eng.temp_furiten[seat], eng.riichi_furiten[seat]]
			eng.phase = MatchEngine.Phase.WAIT_CLAIMS
			eng.last_discard_seat = pseat
			eng.last_discard_tile_id = int(prev_ev.get("tile", -1))
			eng.chankan_mode = false
			eng.pending_claim_seats.assign([seat])
			eng.submitted_claims.clear()
			var opts := eng.get_claim_options(seat)

			var won_ron := false
			if ntype == "ron":
				var winners: Array = next_ev.get("winners", [])
				won_ron = _array_has_int(winners, seat) or (nseat == seat)
			if bool(opts.get("can_ron", false)) and not won_ron:
				eng.temp_furiten[seat] = true
				if eng.is_riichi[seat]:
					eng.riichi_furiten[seat] = true

			if eng.is_riichi[seat] or wall_rem <= 0:
				continue
			if ntype == "ron":
				continue
			var did_call := (nseat == seat) and (ntype in ["chi", "pon", "daiminkan"])
			if ntype in ["pon", "daiminkan"] and nseat != seat:
				continue
			var has_call := bool(opts.get("can_pon", false)) or bool(opts.get("can_daiminkan", false)) or not (opts.get("chi_combos", []) as Array).is_empty()
			if has_call and ((not bool(opts.get("can_ron", false))) or did_call):
				out.append(idx)

	_decision_steps[seat] = out
	_scan_cursor[seat] = 0
	return out

func analyze_step(step_idx: int, seat: int, allow_prev_fallback: bool = true) -> Dictionary:
	if _round_data.is_empty():
		return {"valid": false}
	var res := _analyze_exact_step(step_idx, seat)
	if bool(res.get("valid", false)):
		return res
	# If the user stepped directly onto their own discard/kita/claim event, show the just-made decision
	if allow_prev_fallback and step_idx > 1:
		var steps: Array = _round_data.get("steps", [])
		if step_idx - 1 < steps.size():
			var just_ev: Dictionary = steps[step_idx - 1]
			var jtype := str(just_ev.get("event", ""))
			var jseat := int(just_ev.get("seat", -1))
			if jseat == seat and jtype in ["discard", "kita", "chi", "pon", "daiminkan", "kan"]:
				var prev_res := _analyze_exact_step(step_idx - 1, seat)
				if bool(prev_res.get("valid", false)):
					var copy := prev_res.duplicate()
					copy["is_review_prev"] = true
					return copy
	return {"valid": false}

func _analyze_exact_step(step_idx: int, seat: int) -> Dictionary:
	var cache_key := "%d:%d" % [seat, step_idx]
	if _cache.has(cache_key):
		return _cache[cache_key]

	var steps: Array = _round_data.get("steps", [])
	if step_idx < 1 or step_idx >= steps.size():
		var inv := {"valid": false}
		_cache[cache_key] = inv
		return inv

	var prev_ev: Dictionary = steps[step_idx - 1]
	var next_ev: Dictionary = steps[step_idx]
	var ptype := str(prev_ev.get("event", ""))
	if ptype == "draw" and prev_ev.has("tenpai"):
		var inv := {"valid": false}
		_cache[cache_key] = inv
		return inv
	var pseat := int(prev_ev.get("seat", -1))
	var nseat := int(next_ev.get("seat", -1))

	var result: Dictionary = {"valid": false}

	# Case 1: Self discard / riichi / kita / ankan / shouminkan decision by `seat`
	if (ptype == "draw" or ptype == "chi" or ptype == "pon") and pseat == seat and nseat == seat:
		var actual := _extract_actual_self_action(next_ev)
		if not actual.is_empty():
			var eng := build_engine_at(_round_data, step_idx)
			var acts := eng.get_self_actions(seat)
			var allow_riichi_choice := (not (acts.get("ankan_types", []) as Array).is_empty()) or (not (acts.get("kita_tiles", []) as Array).is_empty()) or (not (acts.get("shouminkan_tiles", []) as Array).is_empty())
			if (not eng.is_riichi[seat] or allow_riichi_choice) and not bool(acts.get("can_tsumo", false)):
				var raw := Kdn3Analyzer.analyze_self_action(eng, seat)
				if not bool(raw.get("valid", false)):
					raw = NnAi3P.analyze_self_action(eng, seat, acts, "master") if eng.rules.is_sanma() else NnAi4P.analyze_self_action(eng, seat, acts, "master")
				if bool(raw.get("valid", false)):
					result = _finalize_analysis(raw, actual, step_idx, eng.rules.aka_dora_enabled)

	# Case 2: Claim decision (chi / pon / daiminkan / skip) by `seat` on another seat's discard
	elif ptype == "discard" and pseat != seat:
		var claim_tid := int(prev_ev.get("tile", -1))
		var actual := _extract_actual_claim_action(next_ev, seat, claim_tid)
		if not actual.is_empty() and not bool(actual.get("overridden", false)):
			var eng := build_engine_at(_round_data, step_idx)
			var fk := "%d:%d" % [seat, step_idx]
			if _step_furiten_state.has(fk):
				var fpair: Array = _step_furiten_state[fk]
				eng.temp_furiten[seat] = bool(fpair[0])
				eng.riichi_furiten[seat] = bool(fpair[1])
			if not eng.is_riichi[seat] and eng.get_wall_remaining() > 0:
				eng.phase = MatchEngine.Phase.WAIT_CLAIMS
				eng.last_discard_seat = pseat
				eng.last_discard_tile_id = claim_tid
				eng.chankan_mode = false
				eng.pending_claim_seats.assign([seat])
				eng.submitted_claims.clear()
				var opts := eng.get_claim_options(seat)
				var has_call := bool(opts.get("can_pon", false)) or bool(opts.get("can_daiminkan", false)) or not (opts.get("chi_combos", []) as Array).is_empty()
				var did_call := str(actual.get("action", "")) in ["chi", "pon", "daiminkan"]
				if has_call and ((not bool(opts.get("can_ron", false))) or did_call):
					var raw := Kdn3Analyzer.analyze_claim_action(eng, seat, opts)
					if not bool(raw.get("valid", false)):
						raw = NnAi3P.analyze_claim_action(eng, seat, opts, "master") if eng.rules.is_sanma() else NnAi4P.analyze_claim_action(eng, seat, opts, "master")
					if bool(raw.get("valid", false)):
						result = _finalize_analysis(raw, actual, step_idx, eng.rules.aka_dora_enabled)

	_cache[cache_key] = result
	return result

static func _finalize_analysis(raw: Dictionary, actual: Dictionary, decision_step: int, aka: bool) -> Dictionary:
	var cands: Array = raw["candidates"]
	var best: Dictionary = raw["best"]
	var akey := str(actual["key"])
	var actual_cand: Dictionary = {}
	for c in cands:
		if str(c["key"]) == akey:
			actual_cand = c
			break

	var is_best := (akey == str(best["key"]))
	var actual_prob := float(actual_cand.get("prob", 0.0))
	var actual_delta := float(actual_cand.get("delta", 6.0))
	var actual_rank := int(actual_cand.get("rank_idx", cands.size()))
	var grade := _classify_grade(is_best, actual_prob, actual_delta)

	return {
		"valid": true,
		"kind": raw["kind"],
		"seat": int(raw["seat"]),
		"decision_step": decision_step,
		"is_review_prev": false,
		"aka": aka,
		"best": best,
		"candidates": cands,
		"actual": actual,
		"actual_prob": actual_prob,
		"actual_delta": actual_delta,
		"actual_rank": actual_rank,
		"is_best": is_best,
		"grade": grade,
		"called_tile_id": int(raw.get("called_tile_id", -1)),
	}

func step_background_scan(seat: int, budget: int = 1) -> bool:
	## Runs up to `budget` uncached decision steps for `seat`. Returns true when round scan completes.
	if _round_data.is_empty():
		return true
	var dsteps := get_decision_steps(seat)
	var cur := int(_scan_cursor.get(seat, 0))
	var ran := 0
	while cur < dsteps.size() and ran < budget:
		var sidx: int = dsteps[cur]
		var ck := "%d:%d" % [seat, sidx]
		cur += 1
		if not _cache.has(ck):
			_analyze_exact_step(sidx, seat)
			ran += 1
	_scan_cursor[seat] = cur
	return cur >= dsteps.size()

func is_seat_prepared(seat: int) -> bool:
	return _decision_steps.has(seat)

func get_round_summary(seat: int) -> Dictionary:
	var dsteps := get_decision_steps(seat)
	var cur := int(_scan_cursor.get(seat, 0))
	var total_valid := 0
	var optimal_cnt := 0
	var good_cnt := 0
	var inacc_cnt := 0
	var blunder_cnt := 0
	var mistake_steps: Array[int] = []
	for sidx in dsteps:
		var ck := "%d:%d" % [seat, sidx]
		if not _cache.has(ck):
			continue
		var res: Dictionary = _cache[ck]
		if not bool(res.get("valid", false)):
			continue
		total_valid += 1
		var g := str(res.get("grade", ""))
		if g == "optimal":
			optimal_cnt += 1
		elif g == "good":
			good_cnt += 1
		elif g == "inaccuracy":
			inacc_cnt += 1
			mistake_steps.append(sidx)
		elif g == "mistake":
			blunder_cnt += 1
			mistake_steps.append(sidx)
	return {
		"done": cur >= dsteps.size(),
		"scanned": cur,
		"total_candidates": dsteps.size(),
		"decisions": total_valid,
		"optimal": optimal_cnt,
		"good": good_cnt,
		"inaccuracies": inacc_cnt,
		"blunders": blunder_cnt,
		"match_rate": (float(optimal_cnt) / float(total_valid)) if total_valid > 0 else 0.0,
		"blunder_rate": (float(blunder_cnt) / float(total_valid)) if total_valid > 0 else 0.0,
		"mistake_steps": mistake_steps,
	}

static func aggregate_summaries(analyzers: Array, seat: int) -> Dictionary:
	var all_prepared := not analyzers.is_empty()
	var all_done := not analyzers.is_empty()
	var rounds_done := 0
	var scanned := 0
	var total_candidates := 0
	var decisions := 0
	var optimal := 0
	var good := 0
	var inaccuracies := 0
	var blunders := 0
	for item in analyzers:
		var an := item as ReplayAnalyzer
		if an == null:
			continue
		if not an.is_seat_prepared(seat):
			all_prepared = false
			all_done = false
			continue
		var s := an.get_round_summary(seat)
		var r_done := bool(s["done"])
		if r_done:
			rounds_done += 1
		else:
			all_done = false
		scanned += int(s["scanned"])
		total_candidates += int(s["total_candidates"])
		decisions += int(s["decisions"])
		optimal += int(s["optimal"])
		good += int(s["good"])
		inaccuracies += int(s["inaccuracies"])
		blunders += int(s["blunders"])
	return {
		"done": all_done and all_prepared,
		"prepared": all_prepared,
		"rounds_done": rounds_done,
		"rounds_total": analyzers.size(),
		"scanned": scanned,
		"total_candidates": total_candidates,
		"decisions": decisions,
		"optimal": optimal,
		"good": good,
		"inaccuracies": inaccuracies,
		"blunders": blunders,
		"match_rate": (float(optimal) / float(decisions)) if decisions > 0 else 0.0,
		"blunder_rate": (float(blunders) / float(decisions)) if decisions > 0 else 0.0,
	}

func find_next_mistake(seat: int, cur_step: int, direction: int = 1) -> int:
	## Ensures full round is scanned for `seat`, then returns the next/prev inaccuracy/mistake step (or -1).
	var dsteps := get_decision_steps(seat)
	while int(_scan_cursor.get(seat, 0)) < dsteps.size():
		step_background_scan(seat, 16)
	var summary := get_round_summary(seat)
	var mistakes: Array = summary["mistake_steps"]
	if mistakes.is_empty():
		return -1
	if direction >= 0:
		for ms in mistakes:
			if int(ms) > cur_step:
				return int(ms)
		return int(mistakes[0])
	else:
		for i in range(mistakes.size() - 1, -1, -1):
			if int(mistakes[i]) < cur_step:
				return int(mistakes[i])
		return int(mistakes[mistakes.size() - 1])
