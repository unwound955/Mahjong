extends SceneTree
## 山西扣点自对弈采样脚本（headless）
## 用法：
##   godot --headless --path . --script tools/collect_training.gd -- --hands=200 --out=res://train/data/koudian_hard.bin
## 每条样本二进制格式（小端）：
##   153 * float32 特征 + 34 * uint8 合法出牌 mask + uint8 动作(牌型 0..33) + float32 价值目标
## 每手牌结束后用最终分数变动回填价值目标。

const SAMPLE_BYTES := 153 * 4 + 34 + 1 + 4

func _initialize() -> void:
	call_deferred("_run")

func _parse_args() -> Dictionary:
	var out := {
		"hands": 100,
		"out": "res://train/data/koudian_hard.bin",
		"difficulty": "hard",
		"start_seed": 1000,
	}
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--"):
			var kv := a.substr(2).split("=", true, 1)
			if kv.size() == 2:
				out[kv[0]] = kv[1]
	return out

func _run() -> void:
	var args := _parse_args()
	var hands := int(args["hands"])
	var out_path := str(args["out"])
	var difficulty := str(args["difficulty"])
	var start_seed := int(args["start_seed"])
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(out_path.get_base_dir()))
	var f := FileAccess.open(out_path, FileAccess.WRITE)
	if f == null:
		printerr("无法写入: ", out_path)
		quit(1)
		return

	var total_samples := 0
	var total_wins := 0
	var t0 := Time.get_ticks_msec()
	for i in range(hands):
		var seed_val := start_seed + i * 7919
		var res := _run_hand(seed_val, difficulty, f)
		total_samples += int(res["samples"])
		if bool(res["won"]):
			total_wins += 1
		if (i + 1) % maxi(1, hands / 10) == 0:
			var el := (Time.get_ticks_msec() - t0) / 1000.0
			print("hands %d/%d samples=%d wins=%d time=%.1fs" % [i + 1, hands, total_samples, total_wins, el])
	f.close()
	print("DONE hands=%d samples=%d wins=%d bytes=%d file=%s" % [hands, total_samples, total_wins, total_samples * SAMPLE_BYTES, out_path])
	quit(0)

func _run_hand(seed_val: int, difficulty: String, f: FileAccess) -> Dictionary:
	var m := MatchEngine.new()
	m.start_match(RulesConfig.from_mode("4p_single"), seed_val)
	var samples: Array = []
	var guard := 0
	while m.phase != MatchEngine.Phase.ROUND_OVER and m.phase != MatchEngine.Phase.MATCH_OVER:
		guard += 1
		if guard > 4000:
			break
		if m.phase == MatchEngine.Phase.WAIT_SELF_ACTION:
			var s := m.turn_seat
			var act := AiPlayer.choose_self_action(m, s, difficulty, null)
			var action := str(act.get("action", ""))
			if action == "discard" and not bool(m.is_riichi[s]):
				var tid := int(act.get("tile_id", -1))
				var ttype := (tid >> 2) if tid >= 0 else -1
				if tid >= 0 and ttype >= 0 and ttype < 34:
					samples.append({
						"seat": s,
						"features": NnFeatures.encode(m, s),
						"mask": NnFeatures.discard_mask(m, s),
						"action": ttype,
					})
			match action:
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
				var cl := AiPlayer.choose_claim_action(m, s, difficulty, null)
				m.submit_claim(s, cl)

	var deltas: Array = m.last_round_result.get("deltas", [0, 0, 0, 0])
	var winner := int(m.last_round_result.get("winner", -1))
	var won_any := winner >= 0
	for smp in samples:
		var s: int = int(smp["seat"])
		var d: int = int(deltas[s]) if s < deltas.size() else 0
		var val := clampf(float(d) / 4000.0, -2.0, 2.0)
		var feats: PackedFloat32Array = smp["features"]
		var mask: PackedByteArray = smp["mask"]
		for v in feats:
			f.store_float(v)
		f.store_buffer(mask)
		f.store_8(int(smp["action"]))
		f.store_float(val)
	return {"samples": samples.size(), "won": won_any}