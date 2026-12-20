extends SceneTree
## 档位配对基准（headless）：同一批牌局里让两档 AI 各坐两个座位，轮换座位抵消座次偏差
## 用法：
##   godot --headless --path . --script tools/bench_ai.gd -- --hands=200 --a=master --b=hard --mode=4p_single
## 输出：
##   双方的平均顺位、和了率、放铳率、流局率、平均点差（原有格式保留）
##   v4 新增：报听率/鸣牌率（每座位每局次数）、bootstrap 95% 置信区间（按局重采样，2000 次，--boot 可调）
##   —— 200 局下顺位差通常在噪声区间内，请以置信区间是否跨 0 判断差异是否可信。

func _initialize() -> void:
	call_deferred("_run")

func _parse_args() -> Dictionary:
	var out := {"hands": 200, "a": "master", "b": "hard", "mode": "4p_single", "seed": 90000, "boot": 2000, "a_path": "", "b_path": "", "paired": "0", "dump": ""}
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--"):
			var kv := a.substr(2).split("=", true, 1)
			if kv.size() == 2:
				out[kv[0]] = kv[1]
	return out

func _run() -> void:
	var args := _parse_args()
	var hands := int(args["hands"])
	var diff_a := str(args["a"])
	var diff_b := str(args["b"])
	var mode := str(args["mode"])
	var seed0 := int(args["seed"])
	var boot := int(args["boot"])
	var a_path := str(args.get("a_path", ""))
	var b_path := str(args.get("b_path", ""))
	# 备用权重槽：给 a 或 b 的 master 档位换一份 KDN3 权重做对照（不改部署文件）
	var eff_a := diff_a
	var eff_b := diff_b
	if a_path != "" and b_path != "":
		printerr("--a_path 与 --b_path 不能同时指定（备用权重槽只有 1 个）")
		quit(1)
		return
	if a_path != "" or b_path != "":
		var ap := a_path if a_path != "" else b_path
		var ok_alt := NnAiKoudian.preload_alt(ap)
		print("alt_nn_loaded=%s is_alt_kdn3=%s path=%s" % [str(ok_alt), str(NnAiKoudian.is_alt_kdn3()), ap])
		if not NnAiKoudian.is_alt_kdn3():
			printerr("备用权重加载失败（需要 KDN3 文件）: ", ap)
			quit(1)
			return
		if a_path != "" and eff_a == "master":
			eff_a = "master_alt"
		if b_path != "" and eff_b == "master":
			eff_b = "master_alt"

	# master 档依赖神经网络权重，先确认是否真的加载上了
	if diff_a == "master" or diff_b == "master" or eff_a == "master_alt" or eff_b == "master_alt":
		print("nn_loaded=", NnAiKoudian.is_loaded(), " nn_version=", NnAiKoudian.loaded_version())

	var st := {
		"a": {"rank": 0.0, "win": 0, "deal": 0, "pts": 0.0, "n": 0, "draw": 0, "riichi": 0, "calls": 0, "ankan": 0, "kakan": 0},
		"b": {"rank": 0.0, "win": 0, "deal": 0, "pts": 0.0, "n": 0, "draw": 0, "riichi": 0, "calls": 0, "ankan": 0, "kakan": 0},
	}
	# 按局记录（bootstrap 用）
	var rec := {"a_rank": [], "b_rank": [], "a_win": [], "b_win": [], "a_deal": [], "b_deal": [], "a_pts": [], "b_pts": []}
	# 配对模式（--paired=1）：同一 seed 的一手牌打两遍（A 坐 0/2 与 A 坐 1/3 各一遍），
	# 按「手牌对」先平均再进 bootstrap，可消掉大部分发牌运气方差（--hands 仍指手牌对数量，实际对局数 ×2）。
	var paired := int(str(args.get("paired", "0"))) == 1
	var t0 := Time.get_ticks_msec()
	for i in range(hands):
		var layouts: Array = [0, 1] if paired else [i % 2]
		var ng := float(layouts.size())
		var acc := {
			"a": {"rank": 0.0, "win": 0.0, "deal": 0.0, "pts": 0.0},
			"b": {"rank": 0.0, "win": 0.0, "deal": 0.0, "pts": 0.0},
		}
		for lay in layouts:
			var a_seats: Array = [0, 2] if int(lay) % 2 == 0 else [1, 3]
			var r := _play_hand(seed0 + i * 7919, mode, eff_a, eff_b, a_seats)
			var b_seats: Array = _other_seats(a_seats)
			for side in ["a", "b"]:
				var seats: Array = a_seats if side == "a" else b_seats
				var s2: Dictionary = st[side]
				s2["n"] += seats.size()
				var pts_sum := float(r["scores"][seats[0]]) + float(r["scores"][seats[1]])
				s2["pts"] += pts_sum
				var rank_sum := 0.0
				var win_n := 0
				var deal_n := 0
				for s in seats:
					rank_sum += float(r["rank"][s])
					s2["rank"] += float(r["rank"][s])
					if int(r["winner"]) == int(s):
						s2["win"] += 1
						win_n += 1
					if int(r["loser"]) == int(s):
						s2["deal"] += 1
						deal_n += 1
					var ev: Dictionary = r["events"][s]
					s2["riichi"] += int(ev["riichi"])
					s2["calls"] += int(ev["calls"])
					s2["ankan"] += int(ev["ankan"])
					s2["kakan"] += int(ev["kakan"])
				if int(r["winner"]) < 0:
					s2["draw"] += seats.size()
				acc[side]["rank"] += rank_sum / 2.0
				acc[side]["pts"] += pts_sum / 2.0
				acc[side]["win"] += win_n / 2.0
				acc[side]["deal"] += deal_n / 2.0
		for side in ["a", "b"]:
			rec[side + "_rank"].append(float(acc[side]["rank"]) / ng)
			rec[side + "_pts"].append(float(acc[side]["pts"]) / ng)
			rec[side + "_win"].append(float(acc[side]["win"]) / ng)
			rec[side + "_deal"].append(float(acc[side]["deal"]) / ng)
		if (i + 1) % 50 == 0:
			print("hands %d/%d paired=%d  elapsed=%.1fs  A(rank=%.3f)  B(rank=%.3f)" % [
				i + 1, hands, 1 if paired else 0, (Time.get_ticks_msec() - t0) / 1000.0,
				float(st["a"]["rank"]) / maxf(1.0, float(st["a"]["n"])),
				float(st["b"]["rank"]) / maxf(1.0, float(st["b"]["n"])),
			])

	var label_a := diff_a + ("[alt]" if eff_a == "master_alt" else "")
	var label_b := diff_b + ("[alt]" if eff_b == "master_alt" else "")
	print("=== RESULT %s vs %s (%s, %d %s) ===" % [label_a, label_b, mode, hands, "paired-deals/%d games" % (hands * 2 if paired else hands) if paired else "hands"])
	for side in ["a", "b"]:
		var s3: Dictionary = st[side]
		var n := maxf(1.0, float(s3["n"]))
		var name := label_a if side == "a" else label_b
		print("%s(%s): avg_rank=%.3f avg_pts=%.0f win_rate=%.1f%% dealin_rate=%.1f%% draw_rate=%.1f%% n=%d" % [
			name, side, float(s3["rank"]) / n, float(s3["pts"]) / n,
			100.0 * float(s3["win"]) / n, 100.0 * float(s3["deal"]) / n,
			100.0 * float(s3["draw"]) / n, int(s3["n"]),
		])
		print("  detail(%s): riichi/seat-hand=%.3f calls/seat-hand=%.3f ankan=%.3f kakan=%.3f" % [
			side, float(s3["riichi"]) / n, float(s3["calls"]) / n, float(s3["ankan"]) / n, float(s3["kakan"]) / n,
		])
	if diff_a == "master_search" or diff_b == "master_search":
		print("value_loaded=%s search_k=%d beta=%.3f pol=%s" % [str(load("res://src/core/nn_value.gd").is_loaded()), AiPlayer._search_topk(), AiPlayer._search_beta(), AiPlayer._search_rollout_pol()])
	if (diff_a == "master_search" or diff_b == "master_search") and int(AiPlayer.search_calls) > 0:
		print("search_stats: calls=%d candidates=%d" % [AiPlayer.search_calls, AiPlayer.search_candidates])
	var dump_path := str(args.get("dump", ""))
	if dump_path != "":
		var df := FileAccess.open(dump_path, FileAccess.WRITE)
		if df != null:
			for k in range(rec["a_rank"].size()):
				df.store_line("%.6f %.6f %.6f %.6f %.6f %.6f %.4f %.4f" % [
					float(rec["a_rank"][k]), float(rec["b_rank"][k]),
					float(rec["a_win"][k]), float(rec["b_win"][k]),
					float(rec["a_deal"][k]), float(rec["b_deal"][k]),
					float(rec["a_pts"][k]), float(rec["b_pts"][k]),
				])
			df.close()
			print("dumped per-deal records: %s (%d deals)" % [dump_path, rec["a_rank"].size()])
	if boot > 0 and hands > 0:
		var rng := RandomNumberGenerator.new()
		rng.seed = 20261219
		var a_rank_ci := _boot_ci(rec["a_rank"], boot, rng)
		var b_rank_ci := _boot_ci(rec["b_rank"], boot, rng)
		var diff_rank := _diff_arr(rec["a_rank"], rec["b_rank"])
		var diff_rank_ci := _boot_ci(diff_rank, boot, rng)
		var diff_pts := _diff_arr(rec["a_pts"], rec["b_pts"])
		var diff_pts_ci := _boot_ci(diff_pts, boot, rng)
		var diff_win := _diff_arr(rec["a_win"], rec["b_win"])
		var diff_win_ci := _boot_ci(diff_win, boot, rng)
		var diff_deal := _diff_arr(rec["a_deal"], rec["b_deal"])
		var diff_deal_ci := _boot_ci(diff_deal, boot, rng)
		print("--- bootstrap 95%% CI (%d resamples over hands) ---" % boot)
		print("avg_rank: A CI=[%.3f, %.3f]  B CI=[%.3f, %.3f]  A-B CI=[%+.3f, %+.3f]%s" % [
			a_rank_ci[0], a_rank_ci[1], b_rank_ci[0], b_rank_ci[1], diff_rank_ci[0], diff_rank_ci[1],
			"  (跨 0 = 噪声)" if diff_rank_ci[0] <= 0.0 and diff_rank_ci[1] >= 0.0 else "  (不跨 0)",
		])
		print("avg_pts: A-B CI=[%+.0f, %+.0f]%s" % [diff_pts_ci[0], diff_pts_ci[1],
			"  (跨 0 = 噪声)" if diff_pts_ci[0] <= 0.0 and diff_pts_ci[1] >= 0.0 else "  (不跨 0)"])
		print("win_rate: A-B CI=[%+.1f, %+.1f] pp%s" % [100.0 * diff_win_ci[0], 100.0 * diff_win_ci[1],
			"  (跨 0 = 噪声)" if diff_win_ci[0] <= 0.0 and diff_win_ci[1] >= 0.0 else "  (不跨 0)"])
		print("dealin_rate: A-B CI=[%+.1f, %+.1f] pp%s" % [100.0 * diff_deal_ci[0], 100.0 * diff_deal_ci[1],
			"  (跨 0 = 噪声)" if diff_deal_ci[0] <= 0.0 and diff_deal_ci[1] >= 0.0 else "  (不跨 0)"])
	quit(0)

func _diff_arr(a: Array, b: Array) -> Array:
	var out: Array = []
	for i in range(mini(a.size(), b.size())):
		out.append(float(a[i]) - float(b[i]))
	return out

func _boot_ci(vals: Array, iters: int, rng: RandomNumberGenerator) -> Array:
	var n := vals.size()
	if n == 0:
		return [0.0, 0.0]
	var means: Array[float] = []
	means.resize(iters)
	for it in range(iters):
		var s := 0.0
		for k in range(n):
			s += float(vals[rng.randi_range(0, n - 1)])
		means[it] = s / float(n)
	means.sort()
	var lo := means[clampi(int(floor(0.025 * float(iters - 1))), 0, iters - 1)]
	var hi := means[clampi(int(ceil(0.975 * float(iters - 1))), 0, iters - 1)]
	return [lo, hi]

func _other_seats(a_seats: Array) -> Array:
	var out: Array = []
	for s in range(4):
		if not a_seats.has(s):
			out.append(s)
	return out

func _play_hand(seed_val: int, mode: String, diff_a: String, diff_b: String, a_seats: Array) -> Dictionary:
	var m := MatchEngine.new()
	m.start_match(RulesConfig.from_mode(mode), seed_val)
	var events: Array = [
		{"riichi": 0, "calls": 0, "ankan": 0, "kakan": 0},
		{"riichi": 0, "calls": 0, "ankan": 0, "kakan": 0},
		{"riichi": 0, "calls": 0, "ankan": 0, "kakan": 0},
		{"riichi": 0, "calls": 0, "ankan": 0, "kakan": 0},
	]
	var guard := 0
	while m.phase != MatchEngine.Phase.ROUND_OVER and m.phase != MatchEngine.Phase.MATCH_OVER:
		guard += 1
		if guard > 4000:
			break
		if m.phase == MatchEngine.Phase.WAIT_SELF_ACTION:
			var s := m.turn_seat
			var diff := diff_a if a_seats.has(s) else diff_b
			var act := AiPlayer.choose_self_action(m, s, diff, null)
			match str(act.get("action", "")):
				"tsumo":
					if not m.do_tsumo(s):
						break
				"ankan":
					if m.do_ankan(s, int(act.get("tile_type", -1))):
						events[s]["ankan"] = int(events[s]["ankan"]) + 1
				"shouminkan":
					if m.do_shouminkan(s, int(act.get("tile_id", -1))):
						events[s]["kakan"] = int(events[s]["kakan"]) + 1
				_:
					var was_riichi: bool = bool(m.is_riichi[s])
					if not m.do_discard(s, int(act.get("tile_id", -1)), bool(act.get("riichi", false))):
						break
					if not was_riichi and bool(m.is_riichi[s]):
						events[s]["riichi"] = int(events[s]["riichi"]) + 1
		elif m.phase == MatchEngine.Phase.WAIT_CLAIMS:
			for s in m.pending_claim_seats:
				if m.submitted_claims.has(s):
					continue
				var diff2 := diff_a if a_seats.has(s) else diff_b
				var dec := AiPlayer.choose_claim_action(m, s, diff2, null)
				var dt := str(dec.get("type", "skip"))
				if dt == "pon" or dt == "daiminkan" or dt == "minkan":
					events[s]["calls"] = int(events[s]["calls"]) + 1
				m.submit_claim(s, dec)

	var res: Dictionary = m.last_round_result
	var scores: Array = m.scores.duplicate()
	# 按分数排名（1 = 最高分）
	var order: Array = [0, 1, 2, 3]
	order.sort_custom(func(x: int, y: int) -> bool: return int(scores[x]) > int(scores[y]))
	var rank: Array = [0, 0, 0, 0]
	for idx in range(order.size()):
		rank[int(order[idx])] = idx + 1
	var win_seat := int(res.get("winner", -1))
	var from_seat := int(res.get("from_player", -1))
	var loser_seat := from_seat if (win_seat >= 0 and from_seat != win_seat) else -1
	return {
		"scores": scores,
		"rank": rank,
		"winner": win_seat,
		"loser": loser_seat,
		"events": events,
	}