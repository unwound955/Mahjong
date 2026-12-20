extends SceneTree
## 山西扣点自对弈采样脚本 v2（headless，四家硬档 AI；导师 = 硬档统一评分表）
##
## 用法：
##   godot --headless --path . --script tools/collect_training.gd -- --hands=2000 --split=both \
##       --out=res://train/data/koudian_v2_self.bin --out-claim=res://train/data/koudian_v2_claim.bin \
##       --difficulty=hard --start_seed=31000
##   --split=self|claim|both（默认 both）可只采一种，省掉另一半的导师计算。
##
## 采样边界与 ReplayAnalyzer.get_decision_steps() 一致（特征快照都在动作执行之前取）：
##   自回合：phase=WAIT_SELF_ACTION, turn_seat=seat, not can_tsumo；
##           未报听 → 每个回合都采；已报听 → 仅当有合法暗杠/加杠时采。
##   鸣牌：  phase=WAIT_CLAIMS，seat ∈ pending_claim_seats，opts.has_any；
##           跳过的局面四家里有碰/杠选项且可荣和但放过的（过水）不采（回放同样不评估）；
##           实际结果全部跳过 → 记录每个「有碰/杠选项且不能荣和」的座位（actual=skip）；
##           实际结果某人碰/明杠 → 只记录该人（与回放只给动作执行者出分析步一致）；
##           有人荣和 → 整个鸣牌窗口不采（回放直接跳过）。
##
## 文件格式（小端，固定记录长度，无文件头）：
##   自回合 koudian_v2_self.bin，每条 1026 字节：
##     153×f32 特征(612) + 136×u8 合法 mask + u16 动作槽位 + f32 价值目标 + 136×f16 评分差(272)
##     槽位：discard:t=0..33, riichi:t=34..67, ankan:t=68..101, shouminkan:t=102..135
##   鸣牌 koudian_v2_claim.bin，每条 778 字节：
##     191×f32 特征(764) + 3×u8 合法 mask + u8 动作槽位 + f32 价值目标 + 3×f16 评分差(6)
##     槽位：0=skip, 1=pon, 2=daiminkan
##   评分差 = clamp(该槽 score − 本状态合法槽最高分, -60, 0)，非法槽写哨兵 -30。
##   价值目标 = clamp(本局该座位最终分差 / 4000, -2, 2)。

const SELF_BYTES_V2 := 153 * 4 + 136 + 2 + 4 + 136 * 2
const CLAIM_BYTES_V2 := 191 * 4 + 3 + 1 + 4 + 3 * 2
const SELF_BYTES_V3 := 325 * 4 + 136 + 2 + 4 + 136 * 2
const CLAIM_BYTES_V3 := 363 * 4 + 3 + 1 + 4 + 3 * 2
## v4 读牌样本（每生一条自回合样本 × 3 家对手各写 1 条）：46×f32 + 34×u8 待牌 mask + u8 听牌标签
const TENPAI_DIM := 46
const TENPAI_BYTES := TENPAI_DIM * 4 + 34 + 1
## v5 放铳危险模型样本：64×f32 + u8 标签（1 = 该对手正听该牌且可荣和/未过水）；每个 (决策, 对手, 候选牌) 一条
const DANGER_DIM := 64
const DANGER_BYTES := DANGER_DIM * 4 + 1
const DANG_CAND_CAP := 6
var _v3 := false
var _use_v3b := false
var _f_label: FileAccess = null
var _f_tenpai: FileAccess = null
var _f_danger: FileAccess = null
var _f_outcome: FileAccess = null
var _f_claim_outcome: FileAccess = null
var _tenpai_buf := PackedByteArray()
var _label_buf := PackedByteArray()
var _danger_buf := PackedByteArray()
var _outcome_buf := PackedByteArray()
var _claim_outcome_buf := PackedByteArray()
var _srng := RandomNumberGenerator.new()
const GAP_SENTINEL := -30.0
const GAP_CLIP := 60.0
const SELF_SLOTS := 136
const CLAIM_SLOTS := 3

func _initialize() -> void:
	call_deferred("_run")

func _parse_args() -> Dictionary:
	var out := {
		"hands": "100",
		"split": "both",
		"out": "res://train/data/koudian_v2_self.bin",
		"out-claim": "res://train/data/koudian_v2_claim.bin",
		"difficulty": "",
		"start_seed": "1000",
		"ver": "2",
		"out-labels": "",
		"out-tenpai": "",
		"out-danger": "",
		"out-outcome": "",
		"out-claim-outcome": "",
		"opponents": "",
		"profiles": "",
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
	var split := str(args["split"])
	var do_self := split == "both" or split == "self"
	var do_claim := split == "both" or split == "claim"
	_v3 = str(args["ver"]) == "3"
	var difficulty := str(args["difficulty"])
	if difficulty == "":
		difficulty = "hard_v3" if _v3 else "hard"
	var start_seed := int(args["start_seed"])
	# 对手池：--opponents=master,master,master,master 按座位指定档位（留扩展位：可混 hard_v3 等）；缺省四座同 --difficulty
	var opps: Array = []
	var opp_spec := str(args.get("opponents", "")).strip_edges()
	if opp_spec != "":
		for tok in opp_spec.split(",", false):
			opps.append(str(tok).strip_edges())
		if opps.size() != 4:
			printerr("--opponents 需要 4 个逗号分隔的档位")
			quit(1)
			return
	else:
		for _s in range(4):
			opps.append(difficulty)
	# master 自博弈：默认关闭 v5 角色档案多样化（走线上 null 行为，避免混合专家分布）
	var use_profiles := true
	for tok in opps:
		if str(tok).to_lower().begins_with("master"):
			use_profiles = false
		if str(tok).to_lower() == "hard_v3b":
			_use_v3b = true
	# P4 ExIt：教师与行动者解耦 —— 行动者按 --opponents（如 master 自博弈），样本标签用增强教师（--teacher=v3b）
	if str(args.get("teacher", "")).strip_edges().to_lower() == "v3b":
		_use_v3b = true
	if str(args.get("profiles", "")) != "":
		use_profiles = str(args["profiles"]) != "0"
	var f_self: FileAccess = null
	var f_claim: FileAccess = null
	if do_self:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(str(args["out"]).get_base_dir()))
		f_self = FileAccess.open(str(args["out"]), FileAccess.WRITE)
		if f_self == null:
			printerr("无法写入: ", args["out"])
			quit(1)
			return
	if do_claim:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(str(args["out-claim"]).get_base_dir()))
		f_claim = FileAccess.open(str(args["out-claim"]), FileAccess.WRITE)
		if f_claim == null:
			printerr("无法写入: ", args["out-claim"])
			quit(1)
			return

	var st := {
		"self": 0, "claim": 0, "won": 0,
		"self_riichi_opt": 0, "self_ankan_opt": 0, "self_shouminkan_opt": 0, "self_tenpai_turn": 0,
		"self_act_discard": 0, "self_act_riichi": 0, "self_act_ankan": 0, "self_act_shouminkan": 0,
		"claim_skip": 0, "claim_pon": 0, "claim_daiminkan": 0,
		"claim_can_pon": 0, "claim_can_daiminkan": 0, "claim_ron_skipped": 0,
		"bad_slot": 0, "dama_choice": 0, "riichi_choice": 0, "tenpai_opt": 0,
		"dealin": 0, "tenpai_records": 0, "tenpai_pos": 0,
		"danger_records": 0, "danger_pos": 0, "self_kp": 0, "prof_seats": 0,
		"hands_done": 0, "rank_hist": [0, 0, 0, 0], "sample_rank_hist": [0, 0, 0, 0], "outcome_records": 0, "claim_outcome_records": 0,
	}
	# v4：自回合放铳标签 sidecar（1 字节/条，与 self 记录同序）与读牌样本（46 维公开特征 → 34 待牌 + 听牌）
	if do_self and _v3:
		var lp := str(args.get("out-labels", ""))
		if lp != "":
			DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(lp.get_base_dir()))
			_f_label = FileAccess.open(lp, FileAccess.WRITE)
			if _f_label == null:
				printerr("无法写入: ", lp)
				quit(1)
				return
		var tp := str(args.get("out-tenpai", ""))
		if tp != "":
			DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(tp.get_base_dir()))
			_f_tenpai = FileAccess.open(tp, FileAccess.WRITE)
			if _f_tenpai == null:
				printerr("无法写入: ", tp)
				quit(1)
				return
		var dp := str(args.get("out-danger", ""))
		if dp != "":
			DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dp.get_base_dir()))
			_f_danger = FileAccess.open(dp, FileAccess.WRITE)
			if _f_danger == null:
				printerr("无法写入: ", dp)
				quit(1)
				return
	# v5 自博弈结果 sidecar：每条样本 12 字节（<I hand_id, B seat, B rank0(0=1st..3=4th), B winner, B dealin, f pts）
	if do_self:
		var op := str(args.get("out-outcome", ""))
		if op != "":
			DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(op.get_base_dir()))
			_f_outcome = FileAccess.open(op, FileAccess.WRITE)
			if _f_outcome == null:
				printerr("无法写入: ", op)
				quit(1)
				return
	if do_claim:
		var ocp := str(args.get("out-claim-outcome", ""))
		if ocp != "":
			DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(ocp.get_base_dir()))
			_f_claim_outcome = FileAccess.open(ocp, FileAccess.WRITE)
			if _f_claim_outcome == null:
				printerr("无法写入: ", ocp)
				quit(1)
				return
	var t0 := Time.get_ticks_msec()
	var last_print := t0
	for i in range(hands):
		var seed_val := start_seed + i * 7919
		var profs: Array = _make_profiles(seed_val) if use_profiles else [null, null, null, null]
		_run_hand(seed_val, opps, profs, i, do_self, do_claim, f_self, f_claim, st)
		if _outcome_buf.size() >= 4096:
			_flush_outcome_buf()
		if _claim_outcome_buf.size() >= 4096:
			_flush_claim_outcome_buf()
		var now := Time.get_ticks_msec()
		if now - last_print >= 15000:
			last_print = now
			print("[%d/%d] self=%d claim=%d won=%d rate=%.2f hands/s elapsed=%.0fs" % [
				i + 1, hands, int(st["self"]), int(st["claim"]), int(st["won"]),
				float(i + 1) / maxf(0.001, float(now - t0) / 1000.0), float(now - t0) / 1000.0])
	_flush_label_buf()
	_flush_tenpai_buf()
	_flush_danger_buf()
	_flush_outcome_buf()
	_flush_claim_outcome_buf()
	if f_self != null:
		f_self.close()
	if f_claim != null:
		f_claim.close()
	if _f_label != null:
		_f_label.close()
	if _f_tenpai != null:
		_f_tenpai.close()
	if _f_danger != null:
		_f_danger.close()
	if _f_outcome != null:
		_f_outcome.close()
	if _f_claim_outcome != null:
		_f_claim_outcome.close()
	print("DONE hands=%d ver=%s difficulty=%s opponents=%s start_seed=%d elapsed=%.1fs" % [hands, "3" if _v3 else "2", difficulty, ",".join(opps), start_seed, float(Time.get_ticks_msec() - t0) / 1000.0])
	var rh: Array = st["rank_hist"]
	var srh: Array = st["sample_rank_hist"]
	var hd := maxi(1, int(st["hands_done"]))
	var sh_tot := maxf(1.0, float(int(srh[0]) + int(srh[1]) + int(srh[2]) + int(srh[3])))
	print("  hands_done=%d won_hands=%d rank_hist(seat-hands 1st..4th)=[%d,%d,%d,%d] selfplay=%s profiles=%s" % [
		int(st["hands_done"]), int(st["won"]), int(rh[0]), int(rh[1]), int(rh[2]), int(rh[3]),
		str(not use_profiles), str(use_profiles)])
	print("  sample_rank_hist(self, 1st..4th)=[%d, %d, %d, %d] pct=[%.1f%%, %.1f%%, %.1f%%, %.1f%%] (n=%d, hands=%d)" % [
		int(srh[0]), int(srh[1]), int(srh[2]), int(srh[3]),
		100.0 * float(srh[0]) / sh_tot, 100.0 * float(srh[1]) / sh_tot,
		100.0 * float(srh[2]) / sh_tot, 100.0 * float(srh[3]) / sh_tot,
		int(sh_tot), hd])
	if _f_outcome != null:
		print("  v5 outcome_records=%d (12B/sample) claim_outcome_records=%d" % [int(st["outcome_records"]), int(st["claim_outcome_records"])])
	if _f_label != null:
		print("  v4 dealin_labels=%d (self_keypoint=%d)" % [int(st["dealin"]), int(st["self_kp"])])
	if _f_tenpai != null:
		print("  v4 tenpai_records=%d (tenpai_pos=%d, rate=%.1f%%) bytes=%d" % [
			int(st["tenpai_records"]), int(st["tenpai_pos"]),
			100.0 * float(int(st["tenpai_pos"])) / maxf(1.0, float(int(st["tenpai_records"]))),
			int(st["tenpai_records"]) * TENPAI_BYTES])
	if _f_danger != null:
		print("  v5 danger_records=%d (danger_pos=%d, rate=%.2f%%) bytes=%d" % [
			int(st["danger_records"]), int(st["danger_pos"]),
			100.0 * float(int(st["danger_pos"])) / maxf(1.0, float(int(st["danger_records"]))),
			int(st["danger_records"]) * DANGER_BYTES])
	print("  v5 profile_seats=%d" % int(st["prof_seats"]))
	print("  self_samples=%d claim_samples=%d" % [int(st["self"]), int(st["claim"])])
	print("  self: riichi_option=%d ankan_option=%d shouminkan_option=%d (among them tenpai_turn=%d)" % [
		int(st["self_riichi_opt"]), int(st["self_ankan_opt"]), int(st["self_shouminkan_opt"]), int(st["self_tenpai_turn"])])
	print("  self actual: discard=%d riichi=%d ankan=%d shouminkan=%d" % [
		int(st["self_act_discard"]), int(st["self_act_riichi"]), int(st["self_act_ankan"]), int(st["self_act_shouminkan"])])
	print("  claim: skip=%d pon=%d daiminkan=%d | can_pon=%d can_daiminkan=%d | ron_window_skipped=%d" % [
		int(st["claim_skip"]), int(st["claim_pon"]), int(st["claim_daiminkan"]),
		int(st["claim_can_pon"]), int(st["claim_can_daiminkan"]), int(st["claim_ron_skipped"])])
	if _v3:
		print("  v3 tenpai_option=%d dama_choice=%d riichi_choice=%d" % [int(st["tenpai_opt"]), int(st["dama_choice"]), int(st["riichi_choice"])])
	if int(st["bad_slot"]) > 0:
		print("  WARN bad_slot=%d（硬档动作不在导师合法槽位里，已跳过该条样本）" % int(st["bad_slot"]))
	var sb: int = SELF_BYTES_V3 if _v3 else SELF_BYTES_V2
	var cb: int = CLAIM_BYTES_V3 if _v3 else CLAIM_BYTES_V2
	print("  bytes: self=%d claim=%d" % [int(st["self"]) * sb, int(st["claim"]) * cb])
	quit(0)

func _slot_index(action: String, tile_type: int) -> int:
	return AiPlayer.self_slot_index(action, tile_type)

func _append_self_record(f: FileAccess, feats: PackedFloat32Array, mask: PackedByteArray, slot: int, gap: PackedByteArray, value: float) -> void:
	f.store_buffer(feats.to_byte_array())
	f.store_buffer(mask)
	f.store_16(slot)
	f.store_float(value)
	f.store_buffer(gap)

func _append_claim_record(f: FileAccess, feats: PackedFloat32Array, mask: PackedByteArray, slot: int, gap: PackedByteArray, value: float) -> void:
	f.store_buffer(feats.to_byte_array())
	f.store_buffer(mask)
	f.store_8(slot)
	f.store_float(value)
	f.store_buffer(gap)

func _flush_label_buf() -> void:
	if _f_label != null and _label_buf.size() > 0:
		_f_label.store_buffer(_label_buf)
		_label_buf = PackedByteArray()

func _flush_tenpai_buf() -> void:
	if _f_tenpai != null and _tenpai_buf.size() > 0:
		_f_tenpai.store_buffer(_tenpai_buf)
		_tenpai_buf = PackedByteArray()

func _flush_danger_buf() -> void:
	if _f_danger != null and _danger_buf.size() > 0:
		_f_danger.store_buffer(_danger_buf)
		_danger_buf = PackedByteArray()

func _flush_outcome_buf() -> void:
	if _f_outcome != null and _outcome_buf.size() > 0:
		_f_outcome.store_buffer(_outcome_buf)
		_outcome_buf = PackedByteArray()

func _flush_claim_outcome_buf() -> void:
	if _f_claim_outcome != null and _claim_outcome_buf.size() > 0:
		_f_claim_outcome.store_buffer(_claim_outcome_buf)
		_claim_outcome_buf = PackedByteArray()

## 12B/sample：<I hand_id, B seat, B rank0(0=1st..3=4th), B winner(该座位是否自摸/荣和), B dealin(该决策是否放铳), f pts(座位最终分)
func _pack_outcome(hand_id: int, seat: int, rank0: int, winner_flag: int, dealin: int, pts: float) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(12)
	b.encode_u32(0, hand_id)
	b[4] = seat
	b[5] = rank0
	b[6] = winner_flag
	b[7] = dealin
	b.encode_float(8, pts)
	return b

## v5 教师多样性：每局每座位按种子确定性地抽角色档案（约 45% 保持默认 null，其余为 攻击/防守/不报听/副露流色 4 类）
## 只使用确定性评分档案（temperature/blunder 等随机噪声会与导师评分 argmax 冲突，不纳入采样）
func _make_profiles(seed_val: int) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_val * 2654435761 + 97
	var out: Array = [null, null, null, null]
	for s in range(4):
		if rng.randf() < 0.45:
			out[s] = null
			continue
		match rng.randi_range(0, 3):
			0:
				out[s] = {"call_tendency": 0.78, "defense_bias": 0.32, "riichi_aggression": 0.85, "dama_bias": 0.08, "flush_weight": 0.5}
			1:
				out[s] = {"call_tendency": 0.28, "defense_bias": 0.82, "riichi_aggression": 0.42, "dama_bias": 0.38, "flush_weight": 0.35}
			2:
				out[s] = {"dama_bias": 0.62, "riichi_aggression": 0.38, "defense_bias": 0.5, "call_tendency": 0.45}
			_:
				out[s] = {"call_tendency": 0.85, "flush_weight": 0.78, "defense_bias": 0.42, "riichi_aggression": 0.6}
	return out

## v5 关键点判定：对手已报听 / 副露≥1 / 牌河≥8 张
func _opp_keypoint(m: MatchEngine, q: int) -> bool:
	return bool(m.is_riichi[q]) or m.melds[q].size() >= 1 or m.discards[q].size() >= 8

## v4 读牌样本：对该座位 3 家对手，各写一条（46 维公开特征 + 34 位待牌 mask + 听牌标签）
## v5：关键点对手（听牌/副露/牌河≥8）的记录额外重复写 1 遍（等效加权 ×2）
func _emit_tenpai(m: MatchEngine, seat: int, opp_waits: Array, st: Dictionary) -> void:
	for q in range(4):
		if q == seat:
			continue
		var feats := WaitInference.features_for(m, q)
		var wm := PackedByteArray()
		wm.resize(34)
		wm.fill(0)
		var waits: Array = opp_waits[q] if q < opp_waits.size() else []
		for t_v in waits:
			var t := int(t_v)
			if t >= 0 and t < 34:
				wm[t] = 1
		var pos := 1 if not waits.is_empty() else 0
		var rec := feats.to_byte_array()
		rec.append_array(wm)
		rec.append(pos)
		var reps := 2 if _opp_keypoint(m, q) else 1
		for _r in range(reps):
			_tenpai_buf.append_array(rec)
			st["tenpai_records"] = int(st["tenpai_records"]) + 1
			if pos > 0:
				st["tenpai_pos"] = int(st["tenpai_pos"]) + 1
	if _tenpai_buf.size() >= 65536:
		_flush_tenpai_buf()

## v5 放铳危险样本：对每家对手 q，从自己手牌里抽至多 DANG_CAND_CAP 种牌型 t，
## 各写 64 维特征 + 1 字节标签（1 = q 正听 t 且点炮分够/未过水）；对手关键点时重复写 1 遍
func _emit_danger(m: MatchEngine, seat: int, opp_waits: Array, st: Dictionary) -> void:
	var rules: Dictionary = m.get_shansi()
	var min_ron: int = int(rules.get("minRonPoint", 6))
	var uniq: Array[int] = []
	var seen: Array[bool] = []
	seen.resize(34)
	seen.fill(false)
	for tid_v in m.hands[seat]:
		var tt: int = int(tid_v) >> 2
		if tt >= 0 and tt < 34 and not seen[tt]:
			seen[tt] = true
			uniq.append(tt)
	# Fisher-Yates 洗牌，取前 DANG_CAND_CAP 个
	for i in range(uniq.size() - 1, 0, -1):
		var j := _srng.randi_range(0, i)
		var tmp := uniq[i]
		uniq[i] = uniq[j]
		uniq[j] = tmp
	if uniq.size() > DANG_CAND_CAP:
		uniq.resize(DANG_CAND_CAP)
	for q in range(4):
		if q == seat:
			continue
		var waits: Array = opp_waits[q] if q < opp_waits.size() else []
		var base := WaitInference.features_for(m, q)
		var reps := 2 if _opp_keypoint(m, q) else 1
		for t in uniq:
			var feats := WaitInference.danger_features_for(m, q, t, seat, base)
			var lbl := 0
			if waits.has(t) and ShanxiRules.tile_point(t) >= min_ron and not bool(m.passed[q][t]):
				lbl = 1
			var rec := feats.to_byte_array()
			rec.append(lbl)
			for _r in range(reps):
				_danger_buf.append_array(rec)
				st["danger_records"] = int(st["danger_records"]) + 1
				if lbl > 0:
					st["danger_pos"] = int(st["danger_pos"]) + 1
	if _danger_buf.size() >= 65536:
		_flush_danger_buf()

func _run_hand(seed_val: int, opps: Array, profs: Array, hand_id: int, do_self: bool, do_claim: bool, f_self: FileAccess, f_claim: FileAccess, st: Dictionary) -> void:
	var m := MatchEngine.new()
	m.start_match(RulesConfig.from_mode("4p_single"), seed_val)
	# v5：全局 RNG 按局播种（profile 温度/失误采样可复现）；每座位独立角色档案
	seed(seed_val * 7 + 555)
	_srng.seed = seed_val * 31 + 17
	for s0 in range(4):
		if profs[s0] != null:
			st["prof_seats"] = int(st["prof_seats"]) + 1
	var self_samples: Array = []   # {seat, feats, mask, slot, gap}
	var claim_samples: Array = []
	var guard := 0
	while m.phase != MatchEngine.Phase.ROUND_OVER and m.phase != MatchEngine.Phase.MATCH_OVER:
		guard += 1
		if guard > 6000:
			break
		if m.phase == MatchEngine.Phase.WAIT_SELF_ACTION:
			var s := m.turn_seat
			var acts := m.get_self_actions(s)
			var can_tsumo := bool(acts.get("can_tsumo", false))
			var act := AiPlayer.choose_self_action(m, s, str(opps[s]), profs[s])
			if do_self and not can_tsumo:
				var ankan_types: Array = acts.get("ankan_types", [])
				var shouminkan_tiles: Array = acts.get("shouminkan_tiles", [])
				# 与回放 get_decision_steps 自回合边界一致：未报听每回合采；已报听仅当有暗杠/加杠时采
				if not bool(m.is_riichi[s]) or not ankan_types.is_empty() or not shouminkan_tiles.is_empty():
					var act_tid := int(act.get("tile_id", -1))
					var act_slot := -1
					var action := str(act.get("action", ""))
					if action == "discard":
						var tt := act_tid >> 2
						var is_ri := bool(act.get("riichi", false))
						act_slot = _slot_index("riichi" if is_ri else "discard", tt)
					elif action == "ankan":
						act_slot = _slot_index("ankan", int(act.get("tile_type", -1)))
					elif action == "shouminkan":
						act_slot = _slot_index("shouminkan", act_tid >> 2)
					if act_slot < 0:
						st["bad_slot"] = int(st["bad_slot"]) + 1
					else:
						var slots: Array = (AiPlayer.v3b_self_action_scores(m, s, profs[s]) if _use_v3b else AiPlayer.v3_self_action_scores(m, s, profs[s])) if _v3 else AiPlayer.hard_self_action_scores(m, s)
						var mask := PackedByteArray()
						mask.resize(SELF_SLOTS)
						mask.fill(0)
						var scores := PackedFloat32Array()
						scores.resize(SELF_SLOTS)
						scores.fill(-1e30)
						var best := -INF
						var has_riichi_opt := false
						var has_ankan_opt := false
						var has_shouminkan_opt := false
						for e in slots:
							var astr := str(e["action"])
							var t := int(e["tile_type"])
							var idx := _slot_index(astr, t)
							if idx < 0 or idx >= SELF_SLOTS:
								continue
							if astr == "riichi":
								has_riichi_opt = true
							elif astr == "ankan":
								has_ankan_opt = true
							elif astr == "shouminkan":
								has_shouminkan_opt = true
							mask[idx] = 1
							var sc := float(e["score"])
							scores[idx] = sc
							if sc > best:
								best = sc
						if int(mask[act_slot]) > 0 and best > -INF:
							var gap := PackedByteArray()
							gap.resize(SELF_SLOTS * 2)
							for k in range(SELF_SLOTS):
								if int(mask[k]) > 0:
									gap.encode_half(k * 2, clampf(scores[k] - best, -GAP_CLIP, 0.0))
								else:
									gap.encode_half(k * 2, GAP_SENTINEL)
							# v4/v5：放铳标签（bit0）+ 关键点标记（bit1：任意对手已报听/副露≥2/牌墙≤32）+ 读牌/危险样本
							var dealin := 0
							var kp_flag := 0
							if _v3 and (_f_label != null or _f_tenpai != null or _f_danger != null):
								var opp_waits: Array = WaitInference.true_opp_waits(m, s)
								if _f_tenpai != null:
									_emit_tenpai(m, s, opp_waits, st)
								if action == "discard" and WaitInference.is_dealin_tile(m, s, act_tid >> 2, opp_waits):
									dealin = 1
									st["dealin"] = int(st["dealin"]) + 1
								if action == "discard" and _f_danger != null:
									_emit_danger(m, s, opp_waits, st)
								for qq in range(4):
									if qq == s:
										continue
									if bool(m.is_riichi[qq]) or m.melds[qq].size() >= 2:
										kp_flag = 1
										break
								if m.wall.size() <= 32:
									kp_flag = 1
								if kp_flag > 0:
									st["self_kp"] = int(st["self_kp"]) + 1
							self_samples.append({
						"seat": s, "feats": NnFeatures.encode_v3(m, s) if _v3 else NnFeatures.encode(m, s), "mask": mask, "slot": act_slot, "gap": gap, "dealin": dealin, "label_byte": dealin | (kp_flag << 1),
							})
							if has_riichi_opt:
								st["self_riichi_opt"] = int(st["self_riichi_opt"]) + 1
							if has_ankan_opt:
								st["self_ankan_opt"] = int(st["self_ankan_opt"]) + 1
							if has_shouminkan_opt:
								st["self_shouminkan_opt"] = int(st["self_shouminkan_opt"]) + 1
							if bool(m.is_riichi[s]):
								st["self_tenpai_turn"] = int(st["self_tenpai_turn"]) + 1
							if action == "ankan":
								st["self_act_ankan"] = int(st["self_act_ankan"]) + 1
							elif action == "shouminkan":
								st["self_act_shouminkan"] = int(st["self_act_shouminkan"]) + 1
							elif bool(act.get("riichi", false)):
								st["self_act_riichi"] = int(st["self_act_riichi"]) + 1
							else:
								st["self_act_discard"] = int(st["self_act_discard"]) + 1
							if _v3 and not bool(m.is_riichi[s]) and action == "discard":
								if has_riichi_opt:
									st["tenpai_opt"] = int(st["tenpai_opt"]) + 1
								var chosen_tt := act_tid >> 2
								if has_riichi_opt and int(mask[_slot_index("riichi", chosen_tt)]) > 0:
									if bool(act.get("riichi", false)):
										st["riichi_choice"] = int(st["riichi_choice"]) + 1
									else:
										st["dama_choice"] = int(st["dama_choice"]) + 1
						else:
							st["bad_slot"] = int(st["bad_slot"]) + 1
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
			# 优先级高的先决策/先提交（胡 > 杠 > 碰）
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
				var dec := AiPlayer.choose_claim_action(m, s, str(opps[s]), profs[s])
				dec_map[s] = dec
				var dtype := str(dec.get("type", "skip"))
				if dtype == "ron":
					winner_ron = true
				elif caller < 0 and (dtype == "pon" or dtype == "daiminkan" or dtype == "minkan"):
					caller = s
					caller_kind = "daiminkan" if dtype == "minkan" else dtype
			if do_claim:
				if winner_ron:
					# 回放：ntype == "ron" → 该弃牌的鸣牌窗口整体不出分析步
					st["claim_ron_skipped"] = int(st["claim_ron_skipped"]) + 1
				else:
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
						if caller >= 0:
							if s == caller and has_call:
								actual_slot = 1 if caller_kind == "pon" else 2
						else:
							# 全部跳过：只有「有碰/杠选项且不能荣和」的座位会被回放分析
							if has_call and not can_ron:
								actual_slot = 0
						if actual_slot < 0:
							continue
						var hs: Dictionary = (AiPlayer.v3b_claim_scores(m, s, opts, profs[s]) if _use_v3b else AiPlayer.v3_claim_scores(m, s, opts, profs[s])) if _v3 else AiPlayer.hard_claim_scores(m, s, opts)
						var sc_arr: Array = hs["scores"]
						var lg_arr: Array = hs["legal"]
						var mask := PackedByteArray()
						mask.resize(CLAIM_SLOTS)
						mask.fill(0)
						var best := -INF
						for k in range(CLAIM_SLOTS):
							if bool(lg_arr[k]):
								mask[k] = 1
								if float(sc_arr[k]) > best:
									best = float(sc_arr[k])
						var gap := PackedByteArray()
						gap.resize(CLAIM_SLOTS * 2)
						for k in range(CLAIM_SLOTS):
							if int(mask[k]) > 0 and best > -INF:
								gap.encode_half(k * 2, clampf(float(sc_arr[k]) - best, -GAP_CLIP, 0.0))
							else:
								gap.encode_half(k * 2, GAP_SENTINEL)
						claim_samples.append({
							"seat": s, "feats": NnFeatures.encode_claim_v3(m, s) if _v3 else NnFeatures.encode_claim(m, s), "mask": mask, "slot": actual_slot, "gap": gap,
						})
						if actual_slot == 0:
							st["claim_skip"] = int(st["claim_skip"]) + 1
						elif actual_slot == 1:
							st["claim_pon"] = int(st["claim_pon"]) + 1
						else:
							st["claim_daiminkan"] = int(st["claim_daiminkan"]) + 1
						if can_pon:
							st["claim_can_pon"] = int(st["claim_can_pon"]) + 1
						if can_daiminkan:
							st["claim_can_daiminkan"] = int(st["claim_can_daiminkan"]) + 1
			for s_v in pending:
				var s := int(s_v)
				if m.submitted_claims.has(s) or not dec_map.has(s):
					continue
				m.submit_claim(s, dec_map[s])
		# 安全兜底：避免异常状态下死循环
		if m.phase == MatchEngine.Phase.ROUND_OVER or m.phase == MatchEngine.Phase.MATCH_OVER:
			break

	var deltas: Array = m.last_round_result.get("deltas", [0, 0, 0, 0])
	var winner := int(m.last_round_result.get("winner", -1))
	if winner >= 0:
		st["won"] = int(st["won"]) + 1
	# 整局结果：按最终分排名（0=1st..3=4th，与 bench_ai 同口径）；名次分布按单局 4 个座位统计
	var scores_final: Array = m.scores.duplicate()
	var order: Array = [0, 1, 2, 3]
	order.sort_custom(func(x: int, y: int) -> bool: return int(scores_final[x]) > int(scores_final[y]))
	var rank0_of: Array = [0, 0, 0, 0]
	for idx in range(4):
		rank0_of[int(order[idx])] = idx
	st["hands_done"] = int(st["hands_done"]) + 1
	for s0 in range(4):
		st["rank_hist"][int(rank0_of[s0])] = int(st["rank_hist"][int(rank0_of[s0])]) + 1
	var win_rate_cnt := 0
	if winner >= 0:
		win_rate_cnt = 1
	st["wins_or_tsumo"] = int(st.get("wins_or_tsumo", 0)) + win_rate_cnt
	if f_self != null:
		for smp in self_samples:
			var s: int = int(smp["seat"])
			var d: int = int(deltas[s]) if s < deltas.size() else 0
			var val := clampf(float(d) / 4000.0, -2.0, 2.0)
			_append_self_record(f_self, smp["feats"], smp["mask"], int(smp["slot"]), smp["gap"], val)
			st["sample_rank_hist"][int(rank0_of[s])] = int(st["sample_rank_hist"][int(rank0_of[s])]) + 1
			if _f_label != null:
				_label_buf.append(int(smp.get("label_byte", int(smp.get("dealin", 0)))))
			if _f_outcome != null:
				var pts_s := float(scores_final[s]) if s < scores_final.size() else 0.0
				_outcome_buf.append_array(_pack_outcome(hand_id, s, int(rank0_of[s]), 1 if winner == s else 0, int(smp.get("dealin", 0)), pts_s))
				st["outcome_records"] = int(st["outcome_records"]) + 1
		if _label_buf.size() >= 4096:
			_flush_label_buf()
		st["self"] = int(st["self"]) + self_samples.size()
	if f_claim != null:
		for smp in claim_samples:
			var s2: int = int(smp["seat"])
			var d2: int = int(deltas[s2]) if s2 < deltas.size() else 0
			var val2 := clampf(float(d2) / 4000.0, -2.0, 2.0)
			_append_claim_record(f_claim, smp["feats"], smp["mask"], int(smp["slot"]), smp["gap"], val2)
			if _f_claim_outcome != null:
				var pts_c := float(scores_final[s2]) if s2 < scores_final.size() else 0.0
				_claim_outcome_buf.append_array(_pack_outcome(hand_id, s2, int(rank0_of[s2]), 1 if winner == s2 else 0, 0, pts_c))
				st["claim_outcome_records"] = int(st["claim_outcome_records"]) + 1
		st["claim"] = int(st["claim"]) + claim_samples.size()
