extends SceneTree
## 动作级 Q 标签生成（P5-A）：四座 master 自博弈；按采样概率对自回合决策做 K 候选前瞻
## （snapshot → 执行 → hard_v3 推进到己方下一自回合/本局结束 → VALU 期望效用 → restore），
## 记录 (feat 325×f4, n u8, [slot u16, q f32]×n) 二进制流，供 train_qadv.py 训练动作级优势头 A(s,a)。
## 用法：godot --headless --path . --script tools/gen_q_labels.gd -- --hands=80 --cap=600 --p=0.15 --k=3 \
##         --seed=71000 --out=res://train/data/qadv_0.bin
var _out: FileAccess
var _cap := 600
var _k := 3
var _p := 0.15
var _hands := 80
var _seed0 := 71000
var _rng := RandomNumberGenerator.new()
var _groups := 0
var _vals := 0
var _games_played := 0
var _t0 := 0

func _initialize() -> void:
	call_deferred("_run")

func _parse_args() -> Dictionary:
	var out := {"hands": "80", "cap": "600", "p": "0.15", "k": "3", "seed": "71000", "out": ""}
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--"):
			var kv := a.substr(2).split("=", true, 1)
			if kv.size() == 2:
				out[kv[0]] = kv[1]
	return out

func _run() -> void:
	var args := _parse_args()
	_hands = int(args["hands"])
	_cap = int(args["cap"])
	_p = float(args["p"])
	_k = clampi(int(args["k"]), 2, 6)
	_seed0 = int(args["seed"])
	var path := str(args["out"])
	if path == "":
		printerr("missing --out")
		quit(1)
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path.get_base_dir()))
	_out = FileAccess.open(path, FileAccess.WRITE)
	if _out == null:
		printerr("cannot write ", path)
		quit(1)
		return
	_rng.seed = _seed0 * 7919 + 17
	_t0 = Time.get_ticks_msec()
	if not NnAiKoudian.is_loaded() or not load("res://src/core/nn_value.gd").is_loaded():
		printerr("KDN3 or VALU not loaded")
		quit(1)
		return
	for g in range(_hands):
		if _groups >= _cap:
			break
		_play(_seed0 + g * 7919, g)
		_games_played += 1
		if (g + 1) % 10 == 0:
			print("games=%d groups=%d vals=%d elapsed=%.1fs" % [_games_played, _groups, _vals, (Time.get_ticks_msec() - _t0) / 1000.0])
	_out.close()
	print("DONE games=%d groups=%d vals=%d elapsed=%.1fs out=%s" % [_games_played, _groups, _vals, (Time.get_ticks_msec() - _t0) / 1000.0, path])
	quit(0)

func _write_group(feats: PackedFloat32Array, slots: Array, vals: Array) -> void:
	var n := vals.size()
	var buf := PackedByteArray()
	buf.resize(325 * 4 + 1 + n * 6)
	for i in range(325):
		buf.encode_float(i * 4, feats[i])
	buf.encode_u8(325 * 4, n)
	var off := 325 * 4 + 1
	for j in range(n):
		buf.encode_u16(off, int(slots[j]))
		buf.encode_float(off + 2, float(vals[j]))
		off += 6
	_out.store_buffer(buf)
	_groups += 1
	_vals += n

func _maybe_label(m: MatchEngine, s: int) -> void:
	if _groups >= _cap:
		return
	if _rng.randf() > _p:
		return
	var slots: Array = AiPlayer.v3_self_action_scores(m, s, null)
	if slots.is_empty():
		return
	var by_slot := {}
	var mask := PackedByteArray()
	mask.resize(136)
	mask.fill(0)
	var best_sc := -INF
	for e in slots:
		var idx := AiPlayer.self_slot_index(str(e["action"]), int(e["tile_type"]))
		if idx < 0:
			continue
		by_slot[idx] = e
		mask[idx] = 1
		best_sc = maxf(best_sc, float(e["score"]))
	var feats: PackedFloat32Array = NnFeatures.encode_v3(m, s)
	var logits: PackedFloat32Array = NnAiKoudian.predict_logits(feats, mask)
	if logits.size() != 136:
		return
	var cands: Array = []
	for k in range(136):
		if int(mask[k]) > 0:
			cands.append([float(logits[k]), k])
	cands.sort_custom(func(a, b): return float(a[0]) > float(b[0]))
	if cands.is_empty():
		return
	var top_lg := float(cands[0][0])
	var pool: Array = []
	for c in cands:
		if pool.size() >= _k:
			break
		if float(c[0]) < top_lg - 2.0:
			break
		var kk := int(c[1])
		if by_slot.has(kk) and best_sc - float((by_slot[kk] as Dictionary)["score"]) <= 1.0:
			pool.append(kk)
	if pool.size() < 2:
		return
	var ok_slots: Array = []
	var ok_vals: Array = []
	for kk in pool:
		var tt := int(kk) % 34
		var act := "discard"
		if int(kk) >= 102:
			act = "shouminkan"
		elif int(kk) >= 68:
			act = "ankan"
		elif int(kk) >= 34:
			act = "riichi"
		var v: float = AiPlayer._lookahead_value(m, s, {"action": act, "tile_type": tt, "tile_id": -1})
		if not is_nan(v):
			ok_slots.append(int(kk))
			ok_vals.append(v)
	if ok_vals.size() >= 2:
		_write_group(feats, ok_slots, ok_vals)

func _play(seed_val: int, _g: int) -> void:
	var m := MatchEngine.new()
	m.start_match(RulesConfig.from_mode("4p_single"), seed_val)
	var guard := 0
	while m.phase != MatchEngine.Phase.ROUND_OVER and m.phase != MatchEngine.Phase.MATCH_OVER:
		guard += 1
		if guard > 4000:
			break
		if m.phase == MatchEngine.Phase.WAIT_SELF_ACTION:
			var s := m.turn_seat
			if not m.can_tsumo(s) and _groups < _cap:
				_maybe_label(m, s)
			var act := AiPlayer.choose_self_action(m, s, "master", null)
			var done := false
			match str(act.get("action", "")):
				"tsumo":
					done = m.do_tsumo(s)
				"ankan":
					done = m.do_ankan(s, int(act.get("tile_type", -1)))
				"shouminkan":
					done = m.do_shouminkan(s, int(act.get("tile_id", -1)))
				_:
					done = m.do_discard(s, int(act.get("tile_id", -1)), bool(act.get("riichi", false)))
			if not done:
				break
		elif m.phase == MatchEngine.Phase.WAIT_CLAIMS:
			var pending: Array = m.pending_claim_seats.duplicate()
			pending.sort_custom(func(a, b) -> bool: return m.get_claim_priority(int(a)) > m.get_claim_priority(int(b)))
			for sv in pending:
				var s2 := int(sv)
				if m.submitted_claims.has(s2):
					continue
				m.submit_claim(s2, AiPlayer.choose_claim_action(m, s2, "master", null))