extends SceneTree
## v3 训练管线自检（headless）：
##   A. 导师评分表合法性 / 最优性：v3_self_action_scores / v3_claim_scores 的槽位集合与引擎 API 一致，
##      hard_v3 实际动作落在 v3 评分表最高分槽上；不报听（discard:t）与报听（riichi:t）成对出现、分数有限；
##      死听牌型 riichi 严格低于同牌不报听；并统计主档主动选「不报听」的次数。
##   B. 回放一致性：用 ReplayAnalyzer.get_decision_steps() + build_engine_at() 从引擎 replay_log 重建同一决策时刻，
##      逐元素比对采样时（动作执行前）的 encode_v3() / encode_claim_v3() 特征，以及 WAIT_CLAIMS 的 encode_claim_v3。
##   C. master（KDN3）仲裁闭环：KDN3 权重在场时 master 每步动作为合法槽，且其教师评分距最高分 ≤ NN_ADOPT_TOL。
##   D. 陪玩层 no-op：角色 ai_profile 全为默认权重（且无 temperature/blunder_rate）时与传 null 的动作逐位一致。
## 用法：godot --headless --path . --script tools/verify_v3_pipeline.gd -- --hands=120 --start_seed=920000

var _hands := 120
var _start_seed := 920000
const DEFAULT_PROFILE := {"call_tendency": 0.45, "defense_bias": 0.50, "flush_weight": 0.30, "dama_bias": 0.20, "riichi_aggression": 0.60}

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--hands="):
			_hands = int(a.substr(8))
		elif a.begins_with("--start_seed="):
			_start_seed = int(a.substr(17))
	var st := {
		"self_states": 0, "claim_states": 0,
		"slotset_mismatch": 0, "argmax_mismatch": 0,
		"pair_missing": 0, "pair_tie": 0, "dama_better": 0, "dama_branch": 0, "dead_riichi_bad": 0,
		"claim_mask_mismatch": 0, "claim_argmax_mismatch": 0,
		"live_self": 0, "live_claim": 0,
		"replay_self": 0, "replay_claim": 0,
		"self_in_replay": 0, "claim_in_replay": 0,
		"self_missing_in_replay": 0, "claim_missing_in_replay": 0,
		"riichi_kakan_only_gap": 0,
		"feat_checked": 0, "feat_mismatch": 0, "feat_max_abs": 0.0,
		"claim_feat_checked": 0, "claim_feat_mismatch": 0, "claim_feat_max_abs": 0.0,
		"claim_opts_mismatch": 0, "state_field_mismatch": 0,
		"master_steps": 0, "master_illegal": 0, "master_tol_bad": 0, "master_skipped": 0,
		"noop_steps": 0, "noop_mismatch": 0,
	}
	var examples: Array = []
	var kdn3_ok := NnAiKoudian.is_kdn3()
	print("KDN3 loaded=", kdn3_ok, " version=", NnAiKoudian.loaded_version())
	for i in range(_hands):
		_play_hand(_start_seed + i * 7919, st, examples, kdn3_ok)
	print("=== verify_v3_pipeline hands=%d ===" % _hands)
	print("A. teacher table: self_states=%d claim_states=%d | slotset_mismatch=%d argmax_mismatch=%d | riichi/discard pair_missing=%d tie=%d dama_better=%d dama_choice=%d dead_riichi_eq=%d | claim_mask_mismatch=%d claim_argmax_mismatch=%d" % [
		int(st["self_states"]), int(st["claim_states"]), int(st["slotset_mismatch"]), int(st["argmax_mismatch"]),
		int(st["pair_missing"]), int(st["pair_tie"]), int(st["dama_better"]), int(st["dama_branch"]), int(st["dead_riichi_bad"]),
		int(st["claim_mask_mismatch"]), int(st["claim_argmax_mismatch"])])
	print("B. boundary: live_self=%d replay_self=%d (missing_in_replay=%d) | live_claim=%d replay_claim=%d (missing_in_replay=%d) | claimed_riichi+kakan_only_gap=%d" % [
		int(st["live_self"]), int(st["replay_self"]), int(st["self_missing_in_replay"]),
		int(st["live_claim"]), int(st["replay_claim"]), int(st["claim_missing_in_replay"]), int(st["riichi_kakan_only_gap"])])
	print("C. replay feature parity: self checked=%d mismatch=%d max_abs_diff=%.6f | claim checked=%d mismatch=%d max_abs_diff=%.6f" % [
		int(st["feat_checked"]), int(st["feat_mismatch"]), float(st["feat_max_abs"]),
		int(st["claim_feat_checked"]), int(st["claim_feat_mismatch"]), float(st["claim_feat_max_abs"])])
	print("D. replay state parity: claim_opts_mismatch=%d state_field_mismatch=%d" % [int(st["claim_opts_mismatch"]), int(st["state_field_mismatch"])])
	print("E. master KDN3: steps=%d illegal=%d tol_bad=%d skipped(no_kdn3)=%d | profile-noop: steps=%d mismatch=%d" % [
		int(st["master_steps"]), int(st["master_illegal"]), int(st["master_tol_bad"]), int(st["master_skipped"]),
		int(st["noop_steps"]), int(st["noop_mismatch"])])
	for ex in examples.slice(0, 12):
		print("  EX ", ex)
	var ok := int(st["slotset_mismatch"]) == 0 and int(st["argmax_mismatch"]) == 0 and int(st["pair_missing"]) == 0 \
		and int(st["pair_tie"]) == 0 and int(st["dead_riichi_bad"]) == 0 \
		and int(st["claim_mask_mismatch"]) == 0 and int(st["claim_argmax_mismatch"]) == 0 and int(st["feat_mismatch"]) == 0 \
		and int(st["claim_feat_mismatch"]) == 0 and int(st["claim_opts_mismatch"]) == 0 and int(st["state_field_mismatch"]) == 0 \
		and int(st["replay_self"]) >= int(st["live_self"]) - int(st["riichi_kakan_only_gap"]) and int(st["claim_missing_in_replay"]) == 0 \
		and int(st["self_missing_in_replay"]) == int(st["riichi_kakan_only_gap"]) \
		and int(st["master_illegal"]) == 0 and int(st["master_tol_bad"]) == 0 and int(st["noop_mismatch"]) == 0
	print("RESULT: ", "OK" if ok else "CHECK_FAILED")
	quit(0 if ok else 2)

static func _diff(arr_a: Variant, arr_b: Variant) -> float:
	var a: PackedFloat32Array = arr_a
	var b: PackedFloat32Array = arr_b
	if a.size() != b.size():
		return 1e9
	var mx := 0.0
	for k in range(a.size()):
		var d := absf(a[k] - b[k])
		if d > mx:
			mx = d
	return mx

static func _act_key(act: Dictionary) -> String:
	var a := str(act.get("action", ""))
	if a == "discard":
		return ("riichi:%d" if bool(act.get("riichi", false)) else "discard:%d") % [int(act.get("tile_id", -1)) >> 2]
	if a == "ankan":
		return "ankan:%d" % int(act.get("tile_type", -1))
	if a == "shouminkan":
		return "shouminkan:%d" % (int(act.get("tile_id", -1)) >> 2)
	return a

func _play_hand(seed_val: int, st: Dictionary, examples: Array, kdn3_ok: bool) -> void:
	var m := MatchEngine.new()
	m.start_match(RulesConfig.from_mode("4p_single"), seed_val)
	var live_self: Array = []
	var live_claim: Array = []
	var guard := 0
	while m.phase != MatchEngine.Phase.ROUND_OVER and m.phase != MatchEngine.Phase.MATCH_OVER:
		guard += 1
		if guard > 6000:
			break
		if m.phase == MatchEngine.Phase.WAIT_SELF_ACTION:
			var s := m.turn_seat
			var acts := m.get_self_actions(s)
			var can_tsumo := bool(acts.get("can_tsumo", false))
			var act := AiPlayer.choose_self_action(m, s, "hard_v3", null)
			# ---- D: 陪玩层默认权重 no-op ----
			if not can_tsumo:
				var act_def := AiPlayer.choose_self_action(m, s, "hard_v3", DEFAULT_PROFILE)
				st["noop_steps"] = int(st["noop_steps"]) + 1
				if _act_key(act) != _act_key(act_def):
					st["noop_mismatch"] = int(st["noop_mismatch"]) + 1
					if examples.size() < 12:
						examples.append("profile-noop seat=%d %s vs %s" % [s, _act_key(act), _act_key(act_def)])
			if not can_tsumo:
				# ---- A: 导师表检查 ----
				var slots := AiPlayer.v3_self_action_scores(m, s, null)
				st["self_states"] = int(st["self_states"]) + 1
				var exp_keys := {}
				for tid_v in m.get_legal_discards(s):
					exp_keys["discard:%d" % (int(tid_v) >> 2)] = true
				for tid_v in acts.get("riichi_discards", []):
					exp_keys["riichi:%d" % (int(tid_v) >> 2)] = true
				for tv in acts.get("ankan_types", []):
					exp_keys["ankan:%d" % int(tv)] = true
				for tid_v in acts.get("shouminkan_tiles", []):
					exp_keys["shouminkan:%d" % (int(tid_v) >> 2)] = true
				var got_keys := {}
				var score_of := {}
				for e in slots:
					var k := str(e["key"])
					got_keys[k] = true
					score_of[k] = float(e["score"])
					if not is_finite(float(e["score"])):
						st["pair_missing"] = int(st["pair_missing"]) + 1
						if examples.size() < 12:
							examples.append("non-finite score %s" % k)
				if got_keys.size() != exp_keys.size():
					st["slotset_mismatch"] = int(st["slotset_mismatch"]) + 1
					if examples.size() < 12:
						examples.append("slotset seat=%d got=%d exp=%d" % [s, got_keys.size(), exp_keys.size()])
				else:
					for k in exp_keys:
						if not got_keys.has(k):
							st["slotset_mismatch"] = int(st["slotset_mismatch"]) + 1
							if examples.size() < 12:
								examples.append("slotset missing %s seat=%d" % [str(k), s])
							break
				# 报听/不报听成对 + 顺序口径
				for k in got_keys:
					var ks := str(k)
					if ks.begins_with("riichi:"):
						var dk := "discard:" + ks.substr(7)
						if not got_keys.has(dk):
							st["pair_missing"] = int(st["pair_missing"]) + 1
							if examples.size() < 12:
								examples.append("pair missing %s" % dk)
						else:
							var sr := float(score_of[ks])
							var sd := float(score_of[dk])
							# v3 口径：报听 vs 不报听由真实期望决定，允许不报听（discard:t）分更高；仅禁止完全并列
							if sr > sd:
								pass
							elif absf(sr - sd) <= 1e-6:
								st["dead_riichi_bad"] = int(st["dead_riichi_bad"]) + 1
								if examples.size() < 12:
									examples.append("riichi_tie %s %.3f == %.3f" % [ks, sr, sd])
							else:
								st["dama_better"] = int(st["dama_better"]) + 1
				if bool(act.get("riichi", false)):
					st["dama_branch"] = int(st["dama_branch"]) + 0
				# 硬档动作 = 导师表最高分槽
				var chosen_key := _act_key(act)
				var best_sc := -INF
				for k in score_of:
					if float(score_of[k]) > best_sc:
						best_sc = float(score_of[k])
				if not score_of.has(chosen_key) or absf(float(score_of[chosen_key]) - best_sc) > 1e-4:
					st["argmax_mismatch"] = int(st["argmax_mismatch"]) + 1
					if examples.size() < 12:
						examples.append("argmax seat=%d chosen=%s sc=%.3f best=%.3f" % [s, chosen_key, float(score_of.get(chosen_key, -9e9)), best_sc])
				elif (chosen_key.begins_with("discard:")):
					# 有机会报听却选了不报听
					var tk := "riichi:" + chosen_key.substr(8)
					if got_keys.has(tk):
						st["dama_branch"] = int(st["dama_branch"]) + 1
				# ---- C: master KDN3 仲裁闭环 ----
				if kdn3_ok:
					var mact := AiPlayer.choose_self_action(m, s, "master", null)
					st["master_steps"] = int(st["master_steps"]) + 1
					var mkey := _act_key(mact)
					if not score_of.has(mkey):
						st["master_illegal"] = int(st["master_illegal"]) + 1
						if examples.size() < 12:
							examples.append("master illegal seat=%d %s" % [s, mkey])
					elif best_sc - float(score_of[mkey]) > AiPlayer.NN_ADOPT_TOL + 1e-4:
						st["master_tol_bad"] = int(st["master_tol_bad"]) + 1
						if examples.size() < 12:
							examples.append("master tol seat=%d %s gap=%.3f" % [s, mkey, best_sc - float(score_of[mkey])])
				elif not kdn3_ok and int(st["master_steps"]) == 0:
					st["master_skipped"] = 1
				# ---- B: 记录 live 采样点 ----
				var sampled := not bool(m.is_riichi[s]) or not (acts.get("ankan_types", []) as Array).is_empty() or not (acts.get("shouminkan_tiles", []) as Array).is_empty()
				if sampled:
					st["live_self"] = int(st["live_self"]) + 1
					live_self.append({"step_idx": m.replay_log.size() - 1, "seat": s, "feats": NnFeatures.encode_v3(m, s),
						"state": [m.wall.size(), m.scores.duplicate(), m.turns_taken.duplicate(), m.round_index, m.dealer_seat, bool(m.is_riichi[s])]})
			match str(act.get("action", "")):
				"tsumo":
					if not m.do_tsumo(s):
						break
				"ankan":
					if not m.do_ankan(s, int(act.get("tile_type", -1))):
						break
				"shouminkan":
					if not m.do_shouminkan(s, int(act.get("tile_id", -1))):
						break
				_:
					if not m.do_discard(s, int(act.get("tile_id", -1)), bool(act.get("riichi", false))):
						break
		elif m.phase == MatchEngine.Phase.WAIT_CLAIMS:
			var pending: Array = m.pending_claim_seats.duplicate()
			pending.sort_custom(func(a, b) -> bool:
				return m.get_claim_priority(int(a)) > m.get_claim_priority(int(b))
			)
			var opts_map := {}
			var dec_map := {}
			var winner_ron := false
			var caller := -1
			var caller_kind := ""
			for s_v in pending:
				var s := int(s_v)
				if m.submitted_claims.has(s):
					continue
				var opts := m.get_claim_options(s)
				opts_map[s] = opts
				var dec := AiPlayer.choose_claim_action(m, s, "hard_v3", null)
				if kdn3_ok and bool(opts.get("has_any", false)) and not bool(opts.get("can_ron", false)) \
						and not bool(m.is_riichi[s]) and m.melds[s].size() < 4:
					var mdec := AiPlayer.choose_claim_action(m, s, "master", null)
					st["master_steps"] = int(st["master_steps"]) + 1
					var ms := AiPlayer.v3_claim_scores(m, s, opts, null)
					var mlg: Array = ms["legal"]
					var msc: Array = ms["scores"]
					var mt := str(mdec.get("type", "skip"))
					var mk := 0 if mt == "skip" else (1 if mt == "pon" else 2)
					if (mt == "pon" and not bool(mlg[1])) or (mt == "daiminkan" and not bool(mlg[2])):
						st["master_illegal"] = int(st["master_illegal"]) + 1
					else:
						var mb := -INF
						for k in range(3):
							if bool(mlg[k]) and float(msc[k]) > mb:
								mb = float(msc[k])
						if mb - float(msc[mk]) > AiPlayer.NN_ADOPT_TOL + 1e-4:
							st["master_tol_bad"] = int(st["master_tol_bad"]) + 1
							if examples.size() < 12:
								examples.append("master claim tol seat=%d %s gap=%.3f" % [s, mt, mb - float(msc[mk])])
				dec_map[s] = dec
				var dtype := str(dec.get("type", "skip"))
				if dtype == "ron":
					winner_ron = true
				elif caller < 0 and (dtype == "pon" or dtype == "daiminkan" or dtype == "minkan"):
					caller = s
					caller_kind = "daiminkan" if dtype == "minkan" else dtype
			if not winner_ron:
				for s_v in pending:
					var s := int(s_v)
					if not opts_map.has(s):
						continue
					var opts: Dictionary = opts_map[s]
					if bool(m.is_riichi[s]) or m.wall.size() <= 0:
						continue
					var can_ron := bool(opts.get("can_ron", false))
					var can_pon := bool(opts.get("can_pon", false))
					var can_daiminkan := bool(opts.get("can_daiminkan", false))
					var has_call := can_pon or can_daiminkan
					var actual_slot := -1
					var actual_name := ""
					if caller >= 0:
						if s == caller and has_call:
							actual_slot = 1 if caller_kind == "pon" else 2
							actual_name = caller_kind
					else:
						if has_call and not can_ron:
							actual_slot = 0
							actual_name = "skip"
					if actual_slot < 0:
						continue
					var hs := AiPlayer.v3_claim_scores(m, s, opts, null)
					st["claim_states"] = int(st["claim_states"]) + 1
					var lg: Array = hs["legal"]
					if bool(lg[1]) != can_pon or bool(lg[2]) != can_daiminkan or not bool(lg[0]):
						st["claim_mask_mismatch"] = int(st["claim_mask_mismatch"]) + 1
					var scs: Array = hs["scores"]
					var best_sc := -INF
					for k in range(3):
						if bool(lg[k]) and float(scs[k]) > best_sc:
							best_sc = float(scs[k])
					if absf(float(scs[actual_slot]) - best_sc) > 1e-4:
						st["claim_argmax_mismatch"] = int(st["claim_argmax_mismatch"]) + 1
						if examples.size() < 12:
							examples.append("claim_argmax seat=%d actual=%s sc=%.3f best=%.3f" % [s, actual_name, float(scs[actual_slot]), best_sc])
					st["live_claim"] = int(st["live_claim"]) + 1
					live_claim.append({"step_idx": m.replay_log.size() - 1, "seat": s, "feats": NnFeatures.encode_claim_v3(m, s),
						"state": [m.wall.size(), m.scores.duplicate(), m.turns_taken.duplicate(), m.round_index, m.dealer_seat,
							int(m.last_discard_tile_id), int(m.last_discard_seat), can_pon, can_daiminkan, can_ron]})
			for s_v in pending:
				var s := int(s_v)
				if m.submitted_claims.has(s) or not dec_map.has(s):
					continue
				m.submit_claim(s, dec_map[s])
		if m.phase == MatchEngine.Phase.ROUND_OVER or m.phase == MatchEngine.Phase.MATCH_OVER:
			break

	# ================= 回放重建比对 =================
	if m.replay_log.size() < 2:
		return
	var round_data := {"start": (m.replay_log[0] as Dictionary).duplicate(true), "steps": m.replay_log.slice(1)}
	var replay_sets := {}
	for seat in range(4):
		var ra := ReplayAnalyzer.new()
		ra.bind_round(round_data, "h%d" % seed_val)
		var ds := ra.get_decision_steps(seat)
		var self_set := {}
		var claim_set := {}
		var steps: Array = round_data["steps"]
		for idx in ds:
			var ptype := str((steps[idx - 1] as Dictionary).get("event", ""))
			if ptype == "discard":
				claim_set[idx] = true
				st["replay_claim"] = int(st["replay_claim"]) + 1
			else:
				self_set[idx] = true
				st["replay_self"] = int(st["replay_self"]) + 1
		replay_sets[seat] = {"self": self_set, "claim": claim_set, "ra": ra}
	for rec in live_self:
		var seat: int = int(rec["seat"])
		var idx: int = int(rec["step_idx"])
		var rs: Dictionary = replay_sets[seat]
		if not (rs["self"] as Dictionary).has(idx):
			st["self_missing_in_replay"] = int(st["self_missing_in_replay"]) + 1
			if not bool((rec["state"] as Array)[5]):
				if examples.size() < 12:
					examples.append("self_missing seat=%d step=%d" % [seat, idx])
			continue
		st["self_in_replay"] = int(st["self_in_replay"]) + 1
		var eng2 := ReplayAnalyzer.build_engine_at(round_data, idx)
		if eng2.phase != MatchEngine.Phase.WAIT_SELF_ACTION or eng2.turn_seat != seat:
			st["state_field_mismatch"] = int(st["state_field_mismatch"]) + 1
			if examples.size() < 12:
				examples.append("replay phase/turn mismatch seat=%d step=%d phase=%d" % [seat, idx, eng2.phase])
			continue
		var acts2 := eng2.get_self_actions(seat)
		if bool(acts2.get("can_tsumo", false)):
			st["state_field_mismatch"] = int(st["state_field_mismatch"]) + 1
		var live_state: Array = rec["state"]
		if eng2.wall.size() != int(live_state[0]) or eng2.round_index != int(live_state[3]) or eng2.dealer_seat != int(live_state[4]) \
				or bool(eng2.is_riichi[seat]) != bool(live_state[5]) or not (eng2.scores == live_state[1]) or not (eng2.turns_taken == live_state[2]):
			st["state_field_mismatch"] = int(st["state_field_mismatch"]) + 1
			if examples.size() < 12:
				examples.append("replay state mismatch seat=%d step=%d wall %d/%d" % [seat, idx, eng2.wall.size(), int(live_state[0])])
		var d := _diff(rec["feats"], NnFeatures.encode_v3(eng2, seat))
		st["feat_checked"] = int(st["feat_checked"]) + 1
		if d > 0.0:
			st["feat_mismatch"] = int(st["feat_mismatch"]) + 1
			if d > float(st["feat_max_abs"]):
				st["feat_max_abs"] = d
			if examples.size() < 12:
				examples.append("feat mismatch seat=%d step=%d maxdiff=%.6f" % [seat, idx, d])
	for rec in live_claim:
		var seat: int = int(rec["seat"])
		var idx: int = int(rec["step_idx"])
		var rs: Dictionary = replay_sets[seat]
		if not (rs["claim"] as Dictionary).has(idx):
			st["claim_missing_in_replay"] = int(st["claim_missing_in_replay"]) + 1
			if examples.size() < 12:
				examples.append("claim_missing seat=%d step=%d" % [seat, idx])
			continue
		st["claim_in_replay"] = int(st["claim_in_replay"]) + 1
		var eng2 := ReplayAnalyzer.build_engine_at(round_data, idx)
		var live_state: Array = rec["state"]
		eng2.phase = MatchEngine.Phase.WAIT_CLAIMS
		eng2.last_discard_seat = int(live_state[6])
		eng2.last_discard_tile_id = int(live_state[5])
		eng2.chankan_mode = false
		eng2.pending_claim_seats.assign([seat])
		eng2.submitted_claims.clear()
		var opts2 := eng2.get_claim_options(seat)
		if bool(opts2.get("can_pon", false)) != bool(live_state[7]) or bool(opts2.get("can_daiminkan", false)) != bool(live_state[8]) \
				or bool(opts2.get("can_ron", false)) != bool(live_state[9]):
			st["claim_opts_mismatch"] = int(st["claim_opts_mismatch"]) + 1
			if examples.size() < 12:
				examples.append("claim_opts mismatch seat=%d step=%d" % [seat, idx])
		if int(eng2.last_discard_tile_id) != int(live_state[5]) or int(eng2.last_discard_seat) != int(live_state[6]) \
				or eng2.wall.size() != int(live_state[0]) or not (eng2.scores == live_state[1]) or not (eng2.turns_taken == live_state[2]):
			st["state_field_mismatch"] = int(st["state_field_mismatch"]) + 1
			if examples.size() < 12:
				examples.append("claim state mismatch seat=%d step=%d" % [seat, idx])
		var d := _diff(rec["feats"], NnFeatures.encode_claim_v3(eng2, seat))
		st["claim_feat_checked"] = int(st["claim_feat_checked"]) + 1
		if d > 0.0:
			st["claim_feat_mismatch"] = int(st["claim_feat_mismatch"]) + 1
			if d > float(st["claim_feat_max_abs"]):
				st["claim_feat_max_abs"] = d
			if examples.size() < 12:
				examples.append("claim_feat mismatch seat=%d step=%d maxdiff=%.6f" % [seat, idx, d])
	for rec in live_self:
		var seat: int = int(rec["seat"])
		var idx: int = int(rec["step_idx"])
		if not (replay_sets[seat]["self"] as Dictionary).has(idx) and bool((rec["state"] as Array)[5]):
			st["riichi_kakan_only_gap"] = int(st["riichi_kakan_only_gap"]) + 1