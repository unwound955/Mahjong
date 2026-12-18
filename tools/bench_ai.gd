extends SceneTree
## 档位配对基准（headless）：同一批牌局里让两档 AI 各坐两个座位，轮换座位抵消座次偏差
## 用法：
##   godot --headless --path . --script tools/bench_ai.gd -- --hands=200 --a=master --b=hard --mode=4p_single
## 输出：双方的平均顺位、和了率、放铳率、平均点差，以及每 50 局的进度行

func _initialize() -> void:
	call_deferred("_run")

func _parse_args() -> Dictionary:
	var out := {"hands": 200, "a": "master", "b": "hard", "mode": "4p_single", "seed": 90000}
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

	# master 档依赖神经网络权重，先确认是否真的加载上了
	if diff_a == "master" or diff_b == "master":
		print("nn_loaded=", NnAiKoudian.is_loaded())

	var st := {
		"a": {"rank": 0.0, "win": 0, "deal": 0, "pts": 0.0, "n": 0, "draw": 0},
		"b": {"rank": 0.0, "win": 0, "deal": 0, "pts": 0.0, "n": 0, "draw": 0},
	}
	var t0 := Time.get_ticks_msec()
	for i in range(hands):
		var a_seats: Array = [0, 2] if i % 2 == 0 else [1, 3]
		var r := _play_hand(seed0 + i * 7919, mode, diff_a, diff_b, a_seats)
		for side in ["a", "b"]:
			var seats: Array = a_seats if side == "a" else _other_seats(a_seats)
			var s2: Dictionary = st[side]
			s2["n"] += seats.size()
			s2["pts"] += float(r["scores"][seats[0]]) + float(r["scores"][seats[1]])
			for s in seats:
				s2["rank"] += float(r["rank"][s])
				if int(r["winner"]) == int(s):
					s2["win"] += 1
				if int(r["loser"]) == int(s):
					s2["deal"] += 1
			if int(r["winner"]) < 0:
				s2["draw"] += seats.size()
		if (i + 1) % 50 == 0:
			print("hands %d/%d  elapsed=%.1fs  A(rank=%.3f)  B(rank=%.3f)" % [
				i + 1, hands, (Time.get_ticks_msec() - t0) / 1000.0,
				float(st["a"]["rank"]) / maxf(1.0, float(st["a"]["n"])),
				float(st["b"]["rank"]) / maxf(1.0, float(st["b"]["n"])),
			])

	print("=== RESULT %s vs %s (%s, %d hands) ===" % [diff_a, diff_b, mode, hands])
	for side in ["a", "b"]:
		var s3: Dictionary = st[side]
		var n := maxf(1.0, float(s3["n"]))
		var name := diff_a if side == "a" else diff_b
		print("%s(%s): avg_rank=%.3f avg_pts=%.0f win_rate=%.1f%% dealin_rate=%.1f%% draw_rate=%.1f%% n=%d" % [
			name, side, float(s3["rank"]) / n, float(s3["pts"]) / n,
			100.0 * float(s3["win"]) / n, 100.0 * float(s3["deal"]) / n,
			100.0 * float(s3["draw"]) / n, int(s3["n"]),
		])
	quit(0)

func _other_seats(a_seats: Array) -> Array:
	var out: Array = []
	for s in range(4):
		if not a_seats.has(s):
			out.append(s)
	return out

func _play_hand(seed_val: int, mode: String, diff_a: String, diff_b: String, a_seats: Array) -> Dictionary:
	var m := MatchEngine.new()
	m.start_match(RulesConfig.from_mode(mode), seed_val)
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
					m.do_ankan(s, int(act.get("tile_type", -1)))
				"shouminkan":
					m.do_shouminkan(s, int(act.get("tile_id", -1)))
				_:
					if not m.do_discard(s, int(act.get("tile_id", -1)), bool(act.get("riichi", false))):
						break
		elif m.phase == MatchEngine.Phase.WAIT_CLAIMS:
			for s in m.pending_claim_seats:
				if m.submitted_claims.has(s):
					continue
				var diff2 := diff_a if a_seats.has(s) else diff_b
				m.submit_claim(s, AiPlayer.choose_claim_action(m, s, diff2, null))

	var res: Dictionary = m.last_round_result
	var scores: Array = m.scores.duplicate()
	# 按分数排名（1 = 最高分）
	var order: Array = [0, 1, 2, 3]
	order.sort_custom(func(x: int, y: int) -> bool: return int(scores[x]) > int(scores[y]))
	var rank: Array = [0, 0, 0, 0]
	for idx in range(order.size()):
		rank[int(order[idx])] = idx + 1
	return {
		"scores": scores,
		"rank": rank,
		"winner": int(res.get("winner", -1)),
		"loser": int(res.get("from_player", -1)),
	}