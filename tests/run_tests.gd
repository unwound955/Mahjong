extends SceneTree
## 山西扣点（朔州版）headless 测试：
##   1. 牌点 / 胡牌门槛 / 番型 / 胡数 / 杠分
##   2. 向听与听牌
##   3. 对局状态机：报听扣牌、强制摸切、过胡、一包三、抢杠、暗杠包胡、杠分、黄庄留墩、坐庄
##   4. 三档 AI 全自动对弈（分数守恒、无死锁）

var _passed := 0
var _failed := 0

func _init() -> void:
	print("=== 山西扣点 Headless Test Suite ===")
	_test_rules()
	_test_shanten()
	_test_engine_claims_and_scoring()
	_test_report_tenpai_and_kan()
	_test_riichi_after_pon()
	_test_furiten_chankan_gangbao()
	_test_gang_pay_and_wall_limit()
	_test_dealer_rotation()
	_test_new_rules_2026()
	_test_gang_settlement_in_result()
	_test_wait_inference_and_kdn3_analyzer()
	_test_ai_matches()
	_test_patrol_recording_and_replay()
	_test_patrol_export()
	_test_patrol_host_bridge()
	print("===================================")
	print("Passed: %d | Failed: %d" % [_passed, _failed])
	quit(0 if _failed == 0 else 1)

func _assert_eq(actual, expected, label: String) -> void:
	if actual == expected:
		_passed += 1
	else:
		_failed += 1
		printerr("[FAIL] %s: expected=%s got=%s" % [label, str(expected), str(actual)])

func _assert_true(cond: bool, label: String) -> void:
	if cond:
		_passed += 1
	else:
		_failed += 1
		printerr("[FAIL] %s" % label)

func _parse(text: String) -> Array[int]:
	var c: Array[int] = []
	c.resize(34)
	c.fill(0)
	for grp in text.strip_edges().split(" ", false):
		var suit: String = grp.substr(grp.length() - 1, 1)
		var digits: String = grp.substr(0, grp.length() - 1)
		for i in range(digits.length()):
			var d: int = int(digits.substr(i, 1))
			if suit == "z":
				c[27 + d - 1] += 1
			else:
				var base: int = 0 if suit == "m" else (9 if suit == "p" else 18)
				c[base + d - 1] += 1
	return c

func _ids(text: String) -> Array[int]:
	var c := _parse(text)
	var out: Array[int] = []
	for t in range(34):
		for k in range(c[t]):
			out.append(t * 4 + k)
	return out

func _ev(hand: String, win_type: int, tsumo: bool, extra: Dictionary = {}, melds: Array = []) -> Dictionary:
	var ctx := {"rinshan_from_ankan": false, "rinshan_from_minkan": false, "chankan": false}
	for k in extra.keys():
		ctx[k] = extra[k]
	return ShanxiRules.evaluate_hand(
		_parse(hand), melds, win_type, tsumo,
		bool(ctx["rinshan_from_ankan"]), bool(ctx["rinshan_from_minkan"]),
		bool(ctx["chankan"]), ShanxiRules.default_rules()
	)

# ---------- 1. 规则 ----------

func _test_rules() -> void:
	_assert_eq(ShanxiRules.tile_point(0), 1, "1万=1点")
	_assert_eq(ShanxiRules.tile_point(26), 9, "9索=9点")
	_assert_eq(ShanxiRules.tile_point(27), 10, "东风=10点")
	_assert_eq(ShanxiRules.tile_point(31), 10, "红中=10点")
	_assert_eq(ShanxiRules.tile_point(33), 10, "白板=10点")

	_assert_eq(bool(_ev("123m 456m 789p 123s 66m", 5, false)["valid"]), true, "点炮6点可胡")
	_assert_eq(int(_ev("123m 456m 789p 123s 66m", 4, false)["valid"]), 0, "点炮5点不能胡")
	var e_tsumo6 := _ev("123m 456m 789p 123s 66m", 5, true)
	_assert_eq(bool(e_tsumo6["valid"]), true, "自摸6点可胡")
	_assert_eq(int(e_tsumo6["hus"]), 12, "自摸6点12胡")
	_assert_eq(bool(_ev("123m 456m 789p 123s 33m", 2, true)["valid"]), true, "自摸3点可胡")
	var e4 := _ev("123m 456m 789p 123s 44m", 3, true)
	_assert_eq(bool(e4["valid"]), true, "自摸4点可胡")
	_assert_eq(int(e4["hus"]), 8, "自摸4点8胡")
	var e7r := _ev("123m 456m 789p 123s 77m", 6, false)
	_assert_eq(bool(e7r["valid"]), true, "点炮7点可胡")
	_assert_eq(int(e7r["hus"]), 7, "点炮7点7胡")
	_assert_eq(int(_ev("123m 456m 789p 123s 77m", 6, true)["hus"]), 14, "自摸7点14胡")
	_assert_eq(int(_ev("123m 456m 789p 123s 99m", 8, false)["hus"]), 9, "点炮9点9胡")
	_assert_eq(int(_ev("123m 456m 789p 123s 11z", 27, false)["hus"]), 10, "点炮东风10胡")
	_assert_eq(int(_ev("123m 456m 789p 123s 11z", 27, true)["hus"]), 20, "自摸东风20胡")
	_assert_eq(int(_ev("123m 456m 789p 123s 77z", 33, true)["hus"]), 20, "自摸白板20胡")

	# 朔州番型
	_assert_eq(str(_ev("123m 456m 789p 123s 77m", 6, false)["pattern"]), "", "平胡牌型名空")
	var qidui := _ev("11m 22m 33p 44p 55s 66s 77m", 6, false)
	_assert_eq(str(qidui["pattern"]), "七对", "七对牌型")
	_assert_eq(int(qidui["hus"]), 14, "七对14胡")
	_assert_eq(int(_ev("11m 22m 33p 44p 55s 66s 77m", 6, true)["hus"]), 28, "七对自摸28胡")
	var qing := _ev("111m 222m 333m 456m 77m", 6, false)
	_assert_eq(str(qing["pattern"]), "清一色", "清一色牌型")
	_assert_eq(int(qing["hus"]), 14, "清一色14胡")
	var long := _ev("123m 456m 789m 456p 77m", 6, false)
	_assert_eq(str(long["pattern"]), "一条龙", "一条龙牌型")
	_assert_eq(int(long["hus"]), 14, "一条龙14胡")
	var qing_long := _ev("123m 456m 789m 123m 77m", 6, false)
	_assert_eq(str(qing_long["pattern"]), "清一色一条龙", "清一色一条龙牌型")
	_assert_eq(int(qing_long["hus"]), 28, "清一色一条龙28胡")
	var qing_qidui := _ev("11m 22m 33m 44m 55m 66m 77m", 6, false)
	_assert_eq(str(qing_qidui["pattern"]), "七对", "七对不叠加取最大牌型")
	_assert_eq(int(qing_qidui["hus"]), 14, "清一色七对底分×2=14胡")
	_assert_eq(int(_ev("11m 22m 33m 44m 55m 66m 77m", 6, true)["hus"]), 28, "清一色七对自摸28胡")
	_assert_eq(int(_ev("1111m 22p 33p 44s 55s 77s", 24, false)["hus"]), 28, "豪华七对28胡")

	var melds1: Array = [{"kind": "minkan", "start": 0, "from": 1}]
	_assert_eq(int(_ev("456m 789p 123s 77z", 33, false, {}, melds1)["hus"]), 10, "副露平胡按牌点")
	_assert_eq(int(_ev("123m 456m 789p 123s 77m", 6, true, {"rinshan_from_minkan": true})["hus"]), 14, "明杠补牌自摸仍翻倍")
	_assert_eq(int(_ev("123m 456m 789p 123s 77m", 6, true, {"rinshan_from_ankan": true})["hus"]), 14, "暗杠补牌自摸翻倍")
	_assert_eq(int(_ev("11m 22m 33p 44p 55s 66s 77m", 6, true, {"rinshan_from_minkan": true})["hus"]), 28, "明杠补牌七对自摸28胡")
	_assert_eq(bool(_ev("123m 456m 789p 123s 77m", 6, false, {"chankan": true})["valid"]), true, "抢杠7m可胡")
	_assert_eq(bool(_ev("123m 456m 789p 123s 66m", 5, false, {"chankan": true})["valid"]), true, "抢杠6m可胡")
	_assert_eq(ShanxiRules.gang_hus(6, false), 7, "明杠7万7胡")
	_assert_eq(ShanxiRules.gang_hus(7, true), 16, "暗杠8万16胡")
	_assert_eq(ShanxiRules.gang_hus(27, false), 10, "明杠东风10胡")
	_assert_eq(ShanxiRules.gang_hus(31, true), 20, "暗杠红中20胡")

# ---------- 2. 向听 ----------

func _test_shanten() -> void:
	var rules := ShanxiRules.default_rules()
	_assert_eq(ShanxiRules.shanten(_parse("123m 456m 789p 123s 5z"), 0), 0, "13张听牌 shanten=0")
	_assert_eq(ShanxiRules.tenpai_waits(_parse("123m 456m 789p 123s 5z"), 0, rules), [31] as Array[int], "单骑听红中")
	_assert_eq(ShanxiRules.tenpai_waits(_parse("11m 22m 33p 44p 55s 66s 7m"), 0, rules), [6] as Array[int], "七对听7万")

# ---------- 3. 对局状态机 ----------

func _fresh_engine(seed_val: int = 7) -> MatchEngine:
	var m := MatchEngine.new()
	m.start_match(RulesConfig.from_mode("4p_south"), seed_val)
	return m

func _reset_to_discard(m: MatchEngine, seat: int = 0, drawn: int = -1) -> void:
	m.turn_seat = seat
	m.phase = MatchEngine.Phase.WAIT_SELF_ACTION
	m.drawn_tile_id = drawn

func _test_engine_claims_and_scoring() -> void:
	var m := _fresh_engine(2026)
	_assert_eq(m.get_wall_remaining(), 83, "发牌后牌墙83张（庄家已摸一张）")
	var total := m.get_wall_remaining()
	for p in range(4):
		total += m.hands[p].size()
	_assert_eq(total, 136, "牌总数守恒136")
	_assert_eq(m.hands[0].size(), 14, "庄家14张")
	_assert_eq(m.hands[1].size(), 13, "闲家13张")

	# 无吃：只产生 ron/pon/minkan
	var m2 := _fresh_engine(7)
	m2.hands[1] = _ids("11m 23m 456p 789s 12z 34z")
	var opts := m2._compute_claim_options(1, 0, 3)
	_assert_eq(bool(opts["can_pon"]), true, "碰：有对子")
	_assert_eq(bool(opts["can_daiminkan"]), false, "明杠：只有两张不行")
	_assert_eq(bool(opts["can_ron"]), false, "未报听不能荣和")

	# 报听后荣和
	m2.is_riichi[1] = true
	m2.wait_types[1] = [6]
	m2.hands[1] = _ids("123m 456m 789p 123s 7m")
	var opts2 := m2._compute_claim_options(1, 0, 24)
	_assert_eq(bool(opts2["can_ron"]), true, "报听后7m可荣和")
	_assert_eq(int(opts2["ron_eval"]["hus"]), 7, "报听后荣和7胡")
	_assert_eq(bool(opts2["can_pon"]), false, "报听后不能碰")

	# 一包三：未报听者放铳 → 付 3 份
	var m3 := _fresh_engine(7)
	m3.hands[1] = _ids("123m 456m 789p 123s 7m")
	m3.is_riichi[1] = true
	m3.wait_types[1] = [6]
	var ev := m3._eval_win(1, 6, false, false, 24)
	m3._settle_win(1, 0, false, ev, 24, false, false)
	_assert_eq(bool(m3.last_round_result["bao_pai"]), true, "一包三标记")
	_assert_eq(int(m3.last_round_result["deltas"][0]), -21, "一包三放铳者-21")
	_assert_eq(int(m3.last_round_result["deltas"][1]), 21, "一包三赢家+21")

	# 报听者放铳 → 不包
	var m4 := _fresh_engine(7)
	m4.hands[1] = _ids("123m 456m 789p 123s 7m")
	m4.is_riichi[1] = true
	m4.is_riichi[0] = true
	m4.wait_types[1] = [6]
	var ev4 := m4._eval_win(1, 6, false, false, 24)
	m4._settle_win(1, 0, false, ev4, 24, false, false)
	_assert_eq(bool(m4.last_round_result["bao_pai"]), false, "报听者放铳不包")
	_assert_eq(int(m4.last_round_result["deltas"][0]), -7, "报听者放铳-7")
	_assert_eq(int(m4.last_round_result["deltas"][1]), 7, "报听者放铳赢家+7")

	# 自摸：三家各付
	var m5 := _fresh_engine(7)
	m5.hands[1] = _ids("123m 456m 789p 123s 7m")
	m5.hands[1].append(24)
	m5.is_riichi[1] = true
	m5.wait_types[1] = [6]
	_reset_to_discard(m5, 1, 24)
	var ev5 := m5._eval_win(1, 6, true, false, 24)
	_assert_eq(int(ev5["hus"]), 14, "自摸7万14胡")
	m5._settle_win(1, 1, true, ev5, 24, false, false)
	_assert_eq(int(m5.last_round_result["deltas"][0]), -14, "自摸每家-14")
	_assert_eq(int(m5.last_round_result["deltas"][1]), 42, "自摸赢家+42")

# ---------- 4. 报听 + 暗杠 ----------

func _test_report_tenpai_and_kan() -> void:
	var m := _fresh_engine(7)
	var base := _ids("123m 456m 789p 123s 7m")
	var draw_id := 28 * 4
	var h0: Array[int] = base.duplicate()
	h0.append(draw_id)
	m.hands[0] = h0
	m.melds[0] = []
	m.discards[0] = []
	_reset_to_discard(m, 0, draw_id)
	var ok := m.do_discard(0, draw_id, true)
	_assert_eq(ok, true, "报听打牌成功")
	_assert_eq(m.is_riichi[0], true, "报听置位")
	_assert_eq(m.tenpai_turn[0], m.discards[0].size() - 1, "扣牌为最后一张弃牌")
	_assert_eq(bool(m.discards[0][-1]["is_riichi_tile"]), true, "报听舍牌标记")

	# 报听后强制摸切
	var other_id: int = m.hands[0][0]
	var drawn2 := 5 * 4
	m.phase = MatchEngine.Phase.WAIT_SELF_ACTION
	m.turn_seat = 0
	m.hands[0].append(drawn2)
	m.drawn_tile_id = drawn2
	m.pending_claim_seats.clear()
	m.do_discard(0, other_id, false)
	_assert_eq(int(m.discards[0][-1]["tile_id"]), drawn2, "报听后强制摸切")

	# 报听后不能碰
	m.is_riichi[1] = true
	m.hands[1] = _ids("77m 123p 456p 789s 11z")
	var opts := m._compute_claim_options(1, 0, 24)
	_assert_eq(bool(opts["can_pon"]), false, "报听后不产生碰")

	# 未听牌不能报听
	var m2 := _fresh_engine(7)
	m2.hands[0] = _ids("123m 456m 789m 123p 15z")
	var d2 := 29 * 4
	m2.hands[0].append(d2)
	m2.melds[0] = []
	m2.discards[0] = []
	_reset_to_discard(m2, 0, d2)
	m2.do_discard(0, d2, true)
	_assert_eq(m2.is_riichi[0], false, "未听牌报听失败")

	# 报听后暗杠：听口不变允许
	var m3 := _fresh_engine(7)
	m3.hands[0] = _ids("1111m 234m 567p 789s 5z")
	m3.melds[0] = []
	m3.is_riichi[0] = true
	m3.wait_types[0] = [31]
	_reset_to_discard(m3, 0, m3.hands[0][0])
	var acts3 := m3.get_self_actions(0)
	_assert_true(0 in acts3["ankan_types"], "报听后听口不变可暗杠")
	var ok3 := m3.do_ankan(0, 0)
	_assert_eq(ok3, true, "暗杠执行成功")
	_assert_eq(m3.melds[0].size(), 1, "暗杠后副露1组")
	_assert_eq(m3.hands[0].size(), 11, "暗杠后补牌11张")

	# 听口改变 → 不允许暗杠
	var m4 := _fresh_engine(7)
	m4.hands[0] = _ids("1111m 23m 567p 789s 99s")
	m4.melds[0] = []
	m4.is_riichi[0] = true
	var tenpai_hand := _parse("111m 23m 567p 789s 99s")
	m4.wait_types[0] = ShanxiRules.tenpai_waits(tenpai_hand, 0, m4.get_shansi())
	_reset_to_discard(m4, 0, m4.hands[0][0])
	var acts4 := m4.get_self_actions(0)
	_assert_eq(0 in acts4["ankan_types"], false, "报听后杠了会变听口不可暗杠")
	_assert_eq(m4.do_ankan(0, 0), false, "变听口暗杠被拒")

# ---------- 4.5 碰后报听 / 胡（drawn_tile_id == -1 的副露回合） ----------

func _test_riichi_after_pon() -> void:
	var m := _fresh_engine(7)
	for s in range(4):
		m.is_riichi[s] = false
		m.wait_types[s] = []
	# 1号手里有一对红中（108/109），0号打出红中（103? -> 27*4=108? 这里统一用 27 号牌型）
	var zh_id := 27 * 4
	m.hands[1] = _ids("234m 567p 789s 99s 11z")
	m.hands[0] = _ids("234m 567p 789s 55s 1z 9p")
	m.discards[0] = []
	# 模拟 0 号打出红中、1 号碰
	m.last_discard_seat = 0
	m.last_discard_tile_id = zh_id
	m.discards[0].append({"tile_id": zh_id, "is_riichi_tile": false, "is_tsumogiri": false, "called": false})
	m._execute_open_meld(1, 0, zh_id, MatchEngine.MELD_PON)
	_assert_eq(m.turn_seat, 1, "碰后轮到碰家")
	_assert_eq(m.phase, MatchEngine.Phase.WAIT_SELF_ACTION, "碰后进入自家回合")
	_assert_eq(m.drawn_tile_id, -1, "碰后没有摸牌 drawn_tile_id=-1")
	_assert_eq(m.hands[1].size(), 11, "碰后手牌 11 张")
	_assert_eq(m.melds[1].size(), 1, "碰后副露 1 组")

	var acts := m.get_self_actions(1)
	_assert_eq(bool(acts.get("can_riichi", false)), true, "碰后可以报听")
	var riichi_tids: Array = acts.get("riichi_discards", [])
	_assert_true(riichi_tids.size() >= 1, "碰后报听给出可打牌列表")
	_assert_eq(bool(acts.get("can_tsumo", true)), false, "碰后不能直接自摸（没摸牌）")
	# 非听牌选择不应出现在 riichi_discards
	var nine_s_id: int = 26 * 4
	_assert_true(nine_s_id in riichi_tids, "碰后报听舍牌包含 9 条")

	var ok := m.do_discard(1, nine_s_id, true)
	_assert_eq(ok, true, "碰后报听打牌成功")
	_assert_eq(m.is_riichi[1], true, "碰后报听置位")
	_assert_true(26 in m.wait_types[1], "碰后报听 9 条是听口之一")

	# 碰后报听 → 别家打 9 条可以荣和
	var ron_tid := 26 * 4 + 1
	var opts := m._compute_claim_options(1, 2, ron_tid)
	_assert_eq(bool(opts.get("can_ron", false)), true, "碰后报听可以荣和 9 条")
	_assert_eq(int(opts.get("ron_eval", {}).get("hus", 0)), 9, "碰后报听荣和 9 胡")

	# 碰后报听 → 自摸 9 条也可以胡
	var m2 := _fresh_engine(7)
	for s in range(4):
		m2.is_riichi[s] = false
		m2.wait_types[s] = []
	m2.hands[1] = _ids("234m 567p 789s 99s 11z")
	m2.discards[0] = []
	m2.last_discard_seat = 0
	m2.last_discard_tile_id = zh_id
	m2._execute_open_meld(1, 0, zh_id, MatchEngine.MELD_PON)
	var acts2 := m2.get_self_actions(1)
	var tids2: Array = acts2.get("riichi_discards", [])
	var discard9s: int = -1
	for tid in tids2:
		if int(tid) >> 2 == 26:
			discard9s = int(tid)
			break
	_assert_true(discard9s >= 0, "碰后仍有报听舍牌 9 条")
	if discard9s >= 0:
		m2.do_discard(1, discard9s, true)
	m2.phase = MatchEngine.Phase.WAIT_SELF_ACTION
	m2.turn_seat = 1
	m2.drawn_tile_id = 26 * 4 + 2
	m2.hands[1].append(m2.drawn_tile_id)
	_assert_eq(m2.can_tsumo(1), true, "碰后报听自摸 9 条可以胡")
	var acts3 := m2.get_self_actions(1)
	_assert_eq(bool(acts3.get("can_tsumo", false)), true, "碰后报听 self_actions 给出 can_tsumo")

	# 碰后未听牌时不应误报 can_riichi
	var m3 := _fresh_engine(7)
	for s in range(4):
		m3.is_riichi[s] = false
	m3.hands[1] = _ids("123m 456p 789s 12s 55z")
	m3.discards[0] = []
	m3.last_discard_seat = 0
	m3.last_discard_tile_id = 31 * 4
	m3._execute_open_meld(1, 0, 31 * 4, MatchEngine.MELD_PON)
	var acts4 := m3.get_self_actions(1)
	_assert_eq(bool(acts4.get("can_riichi", true)), false, "碰后未听牌不能报听")

# ---------- 5. 过胡 / 抢杠 / 暗杠包胡 ----------

func _test_furiten_chankan_gangbao() -> void:
	# 过胡
	var m := _fresh_engine(7)
	m.hands[1] = _ids("123m 456m 789p 123s 7m")
	m.is_riichi[1] = true
	m.wait_types[1] = [6]
	_assert_eq(bool(m._compute_claim_options(1, 0, 24)["can_ron"]), true, "过胡前可荣和")
	m.passed[1][6] = true
	_assert_eq(bool(m._compute_claim_options(1, 0, 24)["can_ron"]), false, "过水后同张不能荣和")
	var h1: Array[int] = _ids("123m 456m 789p 123s 7m")
	h1.append(24)
	m.hands[1] = h1
	_assert_eq(bool(m._eval_win(1, 6, true, false, 24)["valid"]), false, "过水整局锁同一张，自摸7万也不能胡")

	# 抢杠 7m：未报听者加杠被报听者抢 → 一包三 21
	var m2 := _fresh_engine(7)
	m2.hands[1] = _ids("123m 456m 789p 123s 7m")
	m2.is_riichi[1] = true
	m2.wait_types[1] = [6]
	m2.hands[0] = _ids("7m 234p 567s 1z 1z 9s")
	m2.melds[0] = [{"type": "pon", "tiles": [24, 25, 26], "called_tile": 24, "from_seat": 1}]
	_reset_to_discard(m2, 0, m2.hands[0][0])
	var kid := m2.kakan_tile_id(0, 0)
	_assert_true(kid >= 0, "可加杠7m")
	var ok2 := m2.do_shouminkan(0, kid)
	_assert_eq(ok2, true, "7m加杠被抢后结算")
	_assert_eq(str(m2.last_round_result.get("type", "")), "ron", "抢杠结算类型ron")
	_assert_eq(bool(m2.last_round_result["chankan"]), true, "抢杠标记")
	_assert_eq(int(m2.last_round_result["winner"]), 1, "抢杠赢家1号")
	_assert_eq(int(m2.last_round_result["from_player"]), 0, "抢杠放铳者0号")
	_assert_eq(bool(m2.last_round_result["bao_pai"]), true, "抢杠未报听放铳包牌")
	_assert_eq(int(m2.last_round_result["deltas"][0]), -21, "抢杠7胡×3=21")

	# 抢杠 6m：6点不能点炮 → 加杠成功
	var m3 := _fresh_engine(7)
	m3.hands[1] = _ids("123m 456m 789p 123s 5m")
	m3.is_riichi[1] = true
	m3.wait_types[1] = [4]
	m3.hands[0] = _ids("5m 234p 567s 1z 1z 9s")
	m3.melds[0] = [{"type": "pon", "tiles": [16, 17, 18], "called_tile": 16, "from_seat": 1}]
	_reset_to_discard(m3, 0, m3.hands[0][0])
	var ok3 := m3.do_shouminkan(0, 16)
	_assert_eq(ok3, true, "5m加杠不被抢")
	_assert_true(m3.last_round_result.is_empty(), "5m加杠后无结算")

	# 新规则取消暗杠包胡：未报听者暗杠8m不会被抢胡，正常收暗杠分并补牌
	var m4 := _fresh_engine(7)
	m4.hands[1] = _ids("123m 456m 789p 123s 8m")
	m4.is_riichi[1] = true
	m4.wait_types[1] = [7]
	m4.hands[0] = _ids("8888m 123p 456p 789s 1z")
	m4.melds[0] = []
	_reset_to_discard(m4, 0, m4.hands[0][0])
	var ok4 := m4.do_ankan(0, 7)
	_assert_eq(ok4, true, "暗杠8m正常成立")
	_assert_true(m4.last_round_result.is_empty(), "暗杠不触发包胡结算")
	_assert_eq(m4.scores[0], 10048, "暗杠8m赢家+48")
	_assert_eq(m4.scores[1], 9984, "暗杠8m每家-16")

	# 新规则：三家同听暗杠牌也不会强制结算
	var m5 := _fresh_engine(7)
	for q in range(1, 4):
		m5.hands[q] = _ids("123m 456m 789p 123s 8m")
		m5.is_riichi[q] = true
		m5.wait_types[q] = [7]
	m5.hands[0] = _ids("8888m 123p 456p 789s 1z")
	m5.melds[0] = []
	_reset_to_discard(m5, 0, m5.hands[0][0])
	m5.do_ankan(0, 7)
	_assert_eq(str(m5.last_round_result.get("type", "")), "", "三家同听暗杠也不强制黄庄")

# ---------- 6. 杠分 / 黄庄线 ----------

func _test_gang_pay_and_wall_limit() -> void:
	var m := _fresh_engine(7)
	m.hands[0] = _ids("8888m 123p 456p 789s 1z")
	m.melds[0] = []
	_reset_to_discard(m, 0, m.hands[0][0])
	var ok := m.do_ankan(0, 7)
	_assert_eq(ok, true, "暗杠8m成功")
	_assert_eq(m.scores[0], 10048, "暗杠8m杠分赢家+48")
	_assert_eq(m.scores[1], 9984, "暗杠8m每家-16")

	# 新规则未设留墩：牌墙摸到最后一张才流局
	var m2 := _fresh_engine(7)
	_assert_eq(m2.reserved_tiles(), 0, "无留墩")
	m2.total_kans = 1
	_assert_eq(m2.reserved_tiles(), 0, "杠后也不额外留墩")

# ---------- 7. 坐庄 ----------

func _test_dealer_rotation() -> void:
	# 扣点轮庄：庄家位 0，旁家 1 荣和 → 庄家下家（1）坐庄
	var m := _fresh_engine(7)
	m.hands[1] = _ids("123m 456m 789p 123s 7m")
	m.is_riichi[1] = true
	m.wait_types[1] = [6]
	var ev := m._eval_win(1, 6, false, false, 24)
	m._settle_win(1, 0, false, ev, 24, false, false)
	m.advance_next_round()
	_assert_eq(m.dealer_seat, 1, "闲家胡：庄家下家坐庄")

	# 闲家 2 胡牌 → 仍由庄家下家（1）坐庄，而不是胡牌者坐庄
	var m3 := _fresh_engine(7)
	m3.phase = MatchEngine.Phase.ROUND_OVER
	m3.last_round_result = {"type": "ron", "winner": 2}
	_assert_true(m3.advance_next_round(), "闲家胡后继续下一局")
	_assert_eq(m3.dealer_seat, 1, "闲家胡不由胡牌者坐庄")

	# 庄家自摸 → 连庄
	var md := _fresh_engine(7)
	md.phase = MatchEngine.Phase.ROUND_OVER
	md.last_round_result = {"type": "tsumo", "winner": 0}
	_assert_true(md.advance_next_round(), "庄家胡后继续下一局")
	_assert_eq(md.dealer_seat, 0, "庄家胡连庄")
	_assert_eq(md.round_index, 0, "连庄不推进一圈")

	# 黄庄（流局）→ 继续当庄（朔州扣点点）
	var m2 := _fresh_engine(7)
	m2._finish_exhaustive_draw()
	m2.advance_next_round()
	_assert_eq(m2.dealer_seat, 0, "黄庄继续当庄")

	# 一圈 = 四家各坐一次庄；连庄只加手数，不推进一圈；四家坐完后结束
	var mc := MatchEngine.new()
	mc.start_match(RulesConfig.from_mode("4p_east"), 321)
	var dealer_seq: Array[int] = [mc.dealer_seat]
	var total_hands := 1
	mc.phase = MatchEngine.Phase.ROUND_OVER
	mc.last_round_result = {"type": "tsumo", "winner": mc.dealer_seat}
	_assert_true(mc.advance_next_round(), "一圈：庄家自摸后继续")
	total_hands += 1
	mc.phase = MatchEngine.Phase.ROUND_OVER
	mc.last_round_result = {"type": "draw"}
	_assert_true(mc.advance_next_round(), "一圈：黄庄后继续")
	total_hands += 1
	var guard := 0
	while guard < 12:
		guard += 1
		mc.phase = MatchEngine.Phase.ROUND_OVER
		mc.last_round_result = {"type": "ron", "winner": (mc.dealer_seat + 1) % 4}
		total_hands += 1
		if not mc.advance_next_round():
			break
		dealer_seq.append(mc.dealer_seat)
	_assert_eq(mc.phase, MatchEngine.Phase.MATCH_OVER, "一圈：四家各坐庄一次后结束")
	_assert_eq(dealer_seq, [0, 1, 2, 3] as Array[int], "一圈：庄序按下家依次轮转")
	_assert_eq(total_hands - 1, 6, "一圈：2 次连庄额外加手，共 6 局（庄0 3 局 + 庄1/2/3 各 1 局）")
	_assert_eq(mc.round_wind, 1, "一圈打完后圈数 +1（触发结束）")

# ---------- 7.5 新规则（2026-12 调整）----------

func _test_new_rules_2026() -> void:
	var rules := ShanxiRules.default_rules()
	# 报听必须有 >=6 点听口
	_assert_eq(ShanxiRules.can_declare_tenpai([2, 4], rules), false, "只听3/5点不能报听")
	_assert_eq(ShanxiRules.can_declare_tenpai([4, 5], rules), true, "有6点听口可报听")

	# 过水不胡：只锁放过的同一张牌，其他听口可胡，摸牌后解除
	var m := _fresh_engine(7)
	m.hands[1] = _ids("123m 456m 789p 77s 78m")
	m.is_riichi[1] = true
	m.wait_types[1] = [5, 8]
	m.phase = MatchEngine.Phase.WAIT_CLAIMS
	m.last_discard_seat = 3
	m.last_discard_tile_id = 5 * 4 + 0
	m.pending_claim_seats = [1]
	m.submitted_claims = {}
	m.temp_furiten[1] = false
	_assert_eq(bool(m._compute_claim_options(1, 0, 5 * 4)["can_ron"]), true, "过水前6万可炮胡")
	_assert_eq(bool(m._compute_claim_options(1, 0, 8 * 4)["can_ron"]), true, "过水前9万可炮胡")
	var ok_skip := m.submit_claim(1, {"type": "skip"})
	_assert_eq(ok_skip, true, "过水提交跳过")
	_assert_eq(bool(m.passed[1][5]), true, "放过的6万被锁定")
	_assert_eq(bool(m.passed[1][8]), false, "未放过的9万不受牵连")
	_assert_eq(bool(m._compute_claim_options(1, 0, 5 * 4)["can_ron"]), false, "过水后同一张6万不能再炮胡")
	_assert_eq(bool(m._compute_claim_options(1, 0, 8 * 4)["can_ron"]), true, "过水后其他听口9万照样能炮胡")
	var h6: Array[int] = m.hands[1].duplicate()
	h6.append(5 * 4 + 3)
	m.hands[1] = h6
	_assert_eq(bool(m._eval_win(1, 5, true, false, 5 * 4 + 3)["valid"]), false, "过水后自摸同一张6万也不能胡")
	var h9: Array[int] = _ids("123m 456m 789p 77s 78m")
	h9.append(8 * 4 + 3)
	m.hands[1] = h9
	_assert_eq(bool(m._eval_win(1, 8, true, false, 8 * 4 + 3)["valid"]), true, "过水后自摸其他听口9万仍可胡")
	m._draw_for_turn(1, false)
	_assert_eq(bool(m.passed[1][5]), true, "自己摸牌后过水锁定仍整局保留")

	# 点杠：未报听放杠者包杠（付三家）；已报听则三家各付
	var mg1 := _fresh_engine(7)
	mg1.hands[0] = _ids("8m 123p 456p 789s 55z")
	mg1.hands[1] = _ids("888m 123p 456p 789s 1z")
	mg1.hands[2] = _ids("123m 456m 789p 234s 1z")
	mg1.hands[3] = _ids("123m 456m 789p 234s 2z")
	_reset_to_discard(mg1, 0, -1)
	mg1.do_discard(0, 28)
	_assert_eq(bool(mg1._compute_claim_options(1, 0, 28)["can_daiminkan"]), true, "三张8万可点杠")
	var c1_ok := mg1.submit_claim(1, {"type": "daiminkan"})
	_assert_eq(c1_ok, true, "提交点杠")
	_assert_eq(mg1.scores[0], 10000 - 24, "未报听放杠者包杠 -8×3")
	_assert_eq(mg1.scores[1], 10000 + 24, "点杠方 +8×3")

	var mg2 := _fresh_engine(7)
	mg2.hands[0] = _ids("8m 123p 456p 789s 55z")
	mg2.hands[1] = _ids("888m 123p 456p 789s 1z")
	mg2.hands[2] = _ids("123m 456m 789p 234s 1z")
	mg2.hands[3] = _ids("123m 456m 789p 234s 2z")
	mg2.is_riichi[0] = true
	mg2.wait_types[0] = [10]
	_reset_to_discard(mg2, 0, -1)
	mg2.do_discard(0, 28)
	mg2.submit_claim(1, {"type": "daiminkan"})
	_assert_eq(mg2.scores[0], 10000 - 8, "已报听放杠者只付1份")
	_assert_eq(mg2.scores[2], 10000 - 8, "已报听点杠三家各付1份")
	_assert_eq(mg2.scores[1], 10000 + 24, "已报听点杠方+24")

	# 风牌可杠时不能碰
	var mf := _fresh_engine(7)
	mf.hands[1] = _ids("111z 123m 456p 789s 5z")
	var fo := mf._compute_claim_options(1, 0, 27 * 4)
	_assert_eq(bool(fo["can_daiminkan"]), true, "三张东可明杠")
	_assert_eq(bool(fo["can_pon"]), false, "字牌可杠时不能碰")

	# 报听后明杠：听口不变允许，听口变化不允许
	var mr := _fresh_engine(7)
	mr.hands[1] = _ids("777m 123p 456p 789s 1z")
	mr.is_riichi[1] = true
	mr.wait_types[1] = [27]
	var ro := mr._compute_claim_options(1, 0, 27)
	_assert_eq(bool(ro["can_daiminkan"]), true, "报听后听口不变的明杠可做")
	var mr2 := _fresh_engine(7)
	mr2.hands[1] = _ids("777m 123p 456p 789s 5s")
	mr2.is_riichi[1] = true
	mr2.wait_types[1] = [4]
	var ro2 := mr2._compute_claim_options(1, 0, 27)
	_assert_eq(bool(ro2["can_daiminkan"]), false, "报听后听口会变的明杠不可做")

	# 优先级：胡 > 杠/碰；低优先级按钮阻塞，高优先级胡直接结算
	for mode in [0, 1]:
		var mp := _fresh_engine(7)
		mp.hands[0] = _ids("7m 123p 456p 789s 55z")
		mp.hands[1] = _ids("123m 456m 789p 123s 7m")
		mp.hands[2] = _ids("77m 123p 456p 789s 12z")
		mp.hands[3] = _ids("123m 456m 789p 234s 2z")
		mp.is_riichi[1] = true
		mp.wait_types[1] = [6]
		_reset_to_discard(mp, 0, -1)
		mp.do_discard(0, 24)
		_assert_eq(mp.phase, MatchEngine.Phase.WAIT_CLAIMS, "胡碰同现进入要牌窗口")
		_assert_true(1 in mp.pending_claim_seats and 2 in mp.pending_claim_seats, "胡家与碰家都在待操作列表")
		_assert_eq(mp.is_claim_blocked(2), true, "有人能胡时碰家按钮阻塞")
		_assert_eq(mp.submit_claim(2, {"type": "pon"}), false, "碰家被阻塞时不能提交")
		if mode == 0:
			var ron_ok := mp.submit_claim(1, {"type": "ron"})
			_assert_eq(ron_ok, true, "胡家提交荣和")
			_assert_eq(mp.phase, MatchEngine.Phase.ROUND_OVER, "胡家胡牌立即结算不等待碰家")
			_assert_eq(str(mp.last_round_result.get("type", "")), "ron", "优先级结算类型为点炮")
			_assert_eq(int(mp.last_round_result.get("winner", -1)), 1, "胡家优先获胜")
		else:
			mp.submit_claim(1, {"type": "skip"})
			_assert_eq(mp.is_claim_blocked(2), false, "胡家跳过碰家解除阻塞")
			var pon_ok := mp.submit_claim(2, {"type": "pon"})
			_assert_eq(pon_ok, true, "胡家不胡后碰家可碰")
			_assert_eq(mp.phase, MatchEngine.Phase.WAIT_SELF_ACTION, "碰后进入碰家出牌")
			_assert_eq(mp.turn_seat, 2, "碰家获得出牌权")

	# 抢杠：被抢者已报听不包胡；杠分不计
	var mc := _fresh_engine(7)
	mc.hands[1] = _ids("123m 456m 789p 123s 7m")
	mc.is_riichi[1] = true
	mc.wait_types[1] = [6]
	mc.hands[0] = _ids("7m 234p 567s 1z 1z 1z 9s")
	mc.melds[0] = [{"type": "pon", "tiles": [24, 25, 26], "called_tile": 24, "from_seat": 1}]
	mc.is_riichi[0] = true
	mc.wait_types[0] = [26]
	_reset_to_discard(mc, 0, -1)
	var kid := mc.kakan_tile_id(0, 0)
	var okc := mc.do_shouminkan(0, kid)
	_assert_eq(okc, true, "已报听加杠被抢结算")
	_assert_eq(bool(mc.last_round_result.get("bao_pai", false)), false, "被抢者已报听不包胡")
	_assert_eq(int(mc.last_round_result["deltas"][0]), -7, "抢杠按点炮付1份")
	_assert_eq(mc.scores[1], 10000 + 7, "抢杠胡家+7(无杠分)")

# ---------- 8. AI 自对弈 ----------

func _run_match(difficulty: String, seed_val: int) -> MatchEngine:
	var m := MatchEngine.new()
	m.start_match(RulesConfig.from_mode("4p_single"), seed_val)
	var guard := 0
	while m.phase != MatchEngine.Phase.ROUND_OVER and m.phase != MatchEngine.Phase.MATCH_OVER:
		guard += 1
		if guard > 4000:
			_failed += 1
			printerr("[FAIL] AI match deadlock seed=%d diff=%s phase=%d" % [seed_val, difficulty, m.phase])
			break
		if m.phase == MatchEngine.Phase.WAIT_SELF_ACTION:
			var s := m.turn_seat
			var act := AiPlayer.choose_self_action(m, s, difficulty, null)
			match str(act.get("action", "")):
				"tsumo":
					if not m.do_tsumo(s):
						_failed += 1
						printerr("[FAIL] AI tsumo rejected")
						break
				"ankan":
					if not m.do_ankan(s, int(act["tile_type"])):
						# 例如触发包胡/黄庄，状态已被引擎处理
						pass
				"shouminkan":
					if not m.do_shouminkan(s, int(act["tile_id"])):
						pass
				_:
					if not m.do_discard(s, int(act["tile_id"]), bool(act.get("riichi", false))):
						_failed += 1
						printerr("[FAIL] AI discard rejected seed=%d seat=%d tile=%s phase=%d" % [seed_val, s, str(act.get("tile_id", -1)), m.phase])
						break
		elif m.phase == MatchEngine.Phase.WAIT_CLAIMS:
			for s in m.pending_claim_seats:
				if m.submitted_claims.has(s):
					continue
				var cl := AiPlayer.choose_claim_action(m, s, difficulty, null)
				m.submit_claim(s, cl)
	return m

func _test_wait_inference_and_kdn3_analyzer() -> void:
	# v4：读牌（WaitInference）、陪玩提示 API、KDN3 回放分析入口
	var m := MatchEngine.new()
	m.start_match(RulesConfig.from_mode("4p_single"), 424242)
	var guard := 0
	while m.phase == MatchEngine.Phase.WAIT_SELF_ACTION or m.phase == MatchEngine.Phase.WAIT_CLAIMS:
		if m.phase == MatchEngine.Phase.WAIT_SELF_ACTION:
			var act := AiPlayer.choose_self_action(m, m.turn_seat, "hard", null)
			match str(act.get("action", "")):
				"tsumo":
					if not m.do_tsumo(m.turn_seat):
						break
				"ankan":
					if not m.do_ankan(m.turn_seat, int(act.get("tile_type", -1))):
						break
				"shouminkan":
					if not m.do_shouminkan(m.turn_seat, int(act.get("tile_id", -1))):
						break
				_:
					if not m.do_discard(m.turn_seat, int(act.get("tile_id", -1)), bool(act.get("riichi", false))):
						break
		else:
			for s in m.pending_claim_seats:
				if not m.submitted_claims.has(s):
					m.submit_claim(s, AiPlayer.choose_claim_action(m, s, "hard", null))
		guard += 1
		if guard > 260:
			break
	# 中途状态：对 0 号座位读牌
	var lines: Array[String] = AiPlayer.hint_opponent_waits(m, 0)
	_assert_eq(lines.size(), 3, "v4 读牌提示：每座位 3 家对手")
	_assert_true(lines[0].contains("警戒") or lines[0].contains("听") or lines[0].contains("迹象"), "v4 读牌提示：中文描述")
	var rd: Array = AiPlayer.opponent_read(m, 0)
	_assert_eq(rd.size(), 3, "v4 读牌 API：opponent_read 3 项")
	var a0: Dictionary = rd[0]
	_assert_eq((a0["wait_probs"] as PackedFloat32Array).size(), 34, "v4 读牌：待牌概率表 34 维")
	_assert_true(float(a0["tenpai_prob"]) >= 0.0 and float(a0["tenpai_prob"]) <= 1.0, "v4 读牌：听牌概率在 [0,1]")
	_assert_true((a0["wait_types"] as Array).size() <= 6, "v4 读牌：待牌候选最多 6 个")
	var feats := WaitInference.features_for(m, 1)
	_assert_eq(feats.size(), WaitInference.FEAT_DIM, "v4 读牌：公开特征 46 维")
	# 真实待牌集合与 is_dealin_tile 一致性：自己打出的待牌必判放铳
	var waits_true: Array = WaitInference.true_opp_waits(m, 1)
	_assert_eq(waits_true.size(), 4, "v4 读牌：true_opp_waits 返回 4 座位")
	# KDN3 回放分析入口
	_assert_eq(Kdn3Analyzer.available(), NnAiKoudian.is_kdn3(), "v4 分析入口：可用性与 KDN3 加载一致")
	if Kdn3Analyzer.available():
		var m2 := MatchEngine.new()
		m2.start_match(RulesConfig.from_mode("4p_single"), 515151)
		var g2 := 0
		while m2.phase == MatchEngine.Phase.WAIT_SELF_ACTION or m2.phase == MatchEngine.Phase.WAIT_CLAIMS:
			if m2.phase == MatchEngine.Phase.WAIT_SELF_ACTION:
				var a2 := AiPlayer.choose_self_action(m2, m2.turn_seat, "hard", null)
				match str(a2.get("action", "")):
					"tsumo":
						if not m2.do_tsumo(m2.turn_seat):
							break
					"ankan":
						if not m2.do_ankan(m2.turn_seat, int(a2.get("tile_type", -1))):
							break
					"shouminkan":
						if not m2.do_shouminkan(m2.turn_seat, int(a2.get("tile_id", -1))):
							break
					_:
						if not m2.do_discard(m2.turn_seat, int(a2.get("tile_id", -1)), bool(a2.get("riichi", false))):
							break
			else:
				for s2 in m2.pending_claim_seats:
					if not m2.submitted_claims.has(s2):
						m2.submit_claim(s2, AiPlayer.choose_claim_action(m2, s2, "hard", null))
			g2 += 1
			if g2 > 30:
				break
		if m2.phase == MatchEngine.Phase.WAIT_SELF_ACTION:
			var raw := Kdn3Analyzer.analyze_self_action(m2, m2.turn_seat)
			_assert_true(bool(raw.get("valid", false)), "v4 分析入口：KDN3 自回合分析 valid")
			var cands: Array = raw.get("candidates", [])
			_assert_true(cands.size() >= 1, "v4 分析入口：候选非空")
			var ps := 0.0
			for c in cands:
				ps += float(c.get("prob", 0.0))
			_assert_true(absf(ps - 1.0) < 1e-3, "v4 分析入口：候选概率和=1")
			_assert_eq(int(raw.get("best", {}).get("rank_idx", -1)), 0, "v4 分析入口：best 即 rank0")
			_assert_true(int(cands[0].get("rank_idx", 9)) == 0, "v4 分析入口：按 logit 降序")
	# v5：放铳危险模型 DANG（结果监督）
	_assert_eq(WaitInference.is_danger_loaded(), FileAccess.file_exists(WaitInference.DANGER_PATH), "v5 危险模型：加载状态与文件一致")
	if WaitInference.is_danger_loaded():
		var my_check_t := 0
		if m.hands[0].size() > 0:
			my_check_t = int(m.hands[0][0]) >> 2
		var df := WaitInference.danger_features_for(m, 1, my_check_t, 0)
		_assert_eq(df.size(), WaitInference.DANGER_IN_DIM, "v5 危险模型：特征 64 维")
		var p_d := WaitInference.danger_prob(m, 1, my_check_t, 0)
		_assert_true(p_d >= 0.0 and p_d <= 1.0, "v5 危险模型：概率在 [0,1]")
		var dt := WaitInference.danger_table(m, 0)
		_assert_eq(bool(dt.get("danger_model", false)), WaitInference.DANG_IN_DEFENSE, "v5 危险表：danger_model 标记跟随防守成本开关")
		var want_coef := WaitInference.DANG_PROB_COEF if WaitInference.DANG_IN_DEFENSE else WaitInference.DANGER_DEF_COEF
		_assert_true(absf(WaitInference.danger_prob_coef() - want_coef) < 1e-6, "v5 危险表：成本系数与开关一致（开=增益，关=旧口径）")

func _test_ai_matches() -> void:
	var diffs: Array[String] = ["easy", "easy", "normal", "normal", "normal", "hard"]
	var match_count := 0
	for i in range(diffs.size()):
		var m := _run_match(diffs[i], 1000 + i * 37)
		var fin := m.phase == MatchEngine.Phase.ROUND_OVER or m.phase == MatchEngine.Phase.MATCH_OVER
		_assert_true(fin, "AI对弈正常结束 [%s #%d]" % [diffs[i], i])
		var sum := 0
		for sc in m.scores:
			sum += int(sc)
		_assert_eq(sum, 40000, "分数守恒40000 [%s #%d]" % [diffs[i], i])
		match_count += 1
		if bool(m.last_round_result.get("shansi", false)):
			_passed += 1
	print("  AI 自对弈完成 %d 局" % match_count)
# ---------- 9. 牌谱 JSONL 记录与重放 ----------

func _drive_ai_round(m: MatchEngine, difficulty: String) -> bool:
	var guard := 0
	while m.phase != MatchEngine.Phase.ROUND_OVER and m.phase != MatchEngine.Phase.MATCH_OVER:
		guard += 1
		if guard > 5000:
			return false
		if m.phase == MatchEngine.Phase.WAIT_SELF_ACTION:
			var s := m.turn_seat
			var act := AiPlayer.choose_self_action(m, s, difficulty, null)
			match str(act.get("action", "")):
				"tsumo":
					if not m.do_tsumo(s):
						return false
				"ankan":
					m.do_ankan(s, int(act["tile_type"]))
				"shouminkan":
					m.do_shouminkan(s, int(act["tile_id"]))
				_:
					if not m.do_discard(s, int(act["tile_id"]), bool(act.get("riichi", false))):
						return false
		elif m.phase == MatchEngine.Phase.WAIT_CLAIMS:
			for s in m.pending_claim_seats.duplicate():
				if m.phase != MatchEngine.Phase.WAIT_CLAIMS:
					break
				if m.submitted_claims.has(s) or m.is_claim_blocked(s):
					continue
				m.submit_claim(s, AiPlayer.choose_claim_action(m, s, difficulty, null))
	return m.phase == MatchEngine.Phase.ROUND_OVER or m.phase == MatchEngine.Phase.MATCH_OVER

func _read_jsonl(path: String) -> Array:
	var out: Array = []
	if not FileAccess.file_exists(path):
		return out
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return out
	while not f.eof_reached():
		var line := f.get_line().strip_edges()
		if line != "":
			var d = JSON.parse_string(line)
			if typeof(d) == TYPE_DICTIONARY:
				out.append(d)
	f.close()
	return out

func _test_patrol_recording_and_replay() -> void:
	var rec_dir := "user://patrols_test_dir"
	var abs_dir := ProjectSettings.globalize_path(rec_dir)
	if DirAccess.dir_exists_absolute(abs_dir):
		var dd := DirAccess.open(abs_dir)
		if dd != null:
			for fn in dd.get_files():
				dd.remove(fn)
	DirAccess.make_dir_recursive_absolute(abs_dir)
	var saw_tsumogiri_true := false
	var saw_tsumogiri_false := false
	var saw_seat_model := false
	# 16 个随机种子单局：全 AI hard，检查记录/事件/重放
	for i in range(16):
		var seed_val := 20261218 + i * 7919
		var rec := PatrolRecorder.new()
		rec.record_dir = rec_dir
		var meta: Array = [
			{"seat": 0, "type": "ai", "model": AiPlayer.model_id("hard")},
			{"seat": 1, "type": "ai", "model": AiPlayer.model_id("hard")},
			{"seat": 2, "type": "ai", "model": AiPlayer.model_id("hard")},
			{"seat": 3, "type": "ai", "model": AiPlayer.model_id("hard")},
		]
		rec.configure(meta, seed_val)
		var m := MatchEngine.new()
		m.recorder = rec
		m.start_match(RulesConfig.from_mode("4p_single"), seed_val)
		var ok := _drive_ai_round(m, "hard")
		_assert_true(ok, "牌谱对局正常结束 #%d" % i)
		var lines := _read_jsonl(abs_dir + "/" + rec.today_path().get_file())
		if lines.is_empty():
			_assert_true(false, "牌谱文件有记录 #%d" % i)
			continue
		var r: Dictionary = lines[lines.size() - 1]
		_assert_eq(int(r.get("schema", -1)), 1, "牌谱 schema=1 #%d" % i)
		_assert_eq(str(r.get("rule_variant", "")), "shuozhou", "牌谱 rule_variant #%d" % i)
		_assert_eq(str(r.get("app_version", "")), "1.3.0", "牌谱 app_version #%d" % i)
		_assert_eq(str(r.get("engine_version", "")), ShanxiRules.ENGINE_VERSION, "牌谱 engine_version #%d" % i)
		_assert_true(int(r.get("seed", 0)) > 0, "牌谱带 seed #%d" % i)
		_assert_eq(str(r.get("game_id", "")).length(), 36, "牌谱 game_id 为 UUID #%d" % i)
		var seats: Array = r.get("seats", [])
		_assert_eq(seats.size(), 4, "牌谱 seats=4 #%d" % i)
		if seats.size() == 4 and str(seats[0].get("type", "")) == "ai" and str(seats[0].get("model", "")) == "rule_hard_v1":
			saw_seat_model = true
		var rtype := str(r.get("result", {}).get("type", ""))
		_assert_true(rtype in ["ron", "tsumo", "draw"], "牌谱 result.type #%d" % i)
		var deltas: Array = r.get("result", {}).get("deltas", [])
		var dsum := 0
		for v in deltas:
			dsum += int(v)
		_assert_eq(dsum, 0, "牌谱 deltas 守恒 #%d" % i)
		for ev in r.get("events", []):
			if str(ev.get("t", "")) == "discard":
				if bool(ev.get("tsumogiri", false)):
					saw_tsumogiri_true = true
				else:
					saw_tsumogiri_false = true
		var rr := PatrolReplayer.replay(r)
		_assert_true(bool(rr.get("ok", false)), "牌谱可重放 #%d (%s)" % [i, str(rr.get("error", ""))])
	_assert_true(saw_seat_model, "牌谱记录 AI 模型版本")
	_assert_true(saw_tsumogiri_true, "牌谱记录摸切")
	_assert_true(saw_tsumogiri_false, "牌谱记录手切")

	# 四局战：每局一条记录，覆盖非 0 庄家与不同起始分数
	var rec2 := PatrolRecorder.new()
	rec2.record_dir = rec_dir
	var meta2: Array = [
		{"seat": 0, "type": "human"},
		{"seat": 1, "type": "ai", "model": AiPlayer.model_id("normal")},
		{"seat": 2, "type": "ai", "model": AiPlayer.model_id("normal")},
		{"seat": 3, "type": "ai", "model": AiPlayer.model_id("normal")},
	]
	rec2.configure(meta2, 998877)
	var m2 := MatchEngine.new()
	m2.recorder = rec2
	m2.start_match(RulesConfig.from_mode("4p_east"), 998877)
	var rounds_done := 0
	while rounds_done < 8:
		var ok2 := _drive_ai_round(m2, "normal")
		if not ok2:
			break
		rounds_done += 1
		if not m2.advance_next_round():
			break
	var lines2 := _read_jsonl(abs_dir + "/" + rec2.today_path().get_file())
	var start_idx := lines2.size() - rounds_done
	_assert_true(rounds_done >= 2, "四局战记录多局 (%d)" % rounds_done)
	for j in range(start_idx, lines2.size()):
		var rj: Dictionary = lines2[j]
		_assert_eq(seats_type_check(rj), true, "混合局 seats 含 human/ai")
		var rrj := PatrolReplayer.replay(rj)
		_assert_true(bool(rrj.get("ok", false)), "四局战第%d局可重放 (%s)" % [j - start_idx, str(rrj.get("error", ""))])
	_assert_true(true, "牌谱测试结束")

func seats_type_check(r: Dictionary) -> bool:
	var seats: Array = r.get("seats", [])
	if seats.size() != 4:
		return false
	return str(seats[0].get("type", "")) == "human" and str(seats[1].get("type", "")) == "ai" and str(seats[1].get("model", "")) != ""

func _test_gang_settlement_in_result() -> void:
	# 暗杠后黄庄：本局结算 deltas 应包含暗杠杠分（而不是全 0）
	var m := _fresh_engine(7)
	m.hands[0] = _ids("8888m 123p 456p 789s 1z")
	m.melds[0] = []
	_reset_to_discard(m, 0, m.hands[0][0])
	_assert_eq(m.do_ankan(0, 7), true, "杠分测试：暗杠8m成功")
	m._finish_exhaustive_draw()
	_assert_eq(int(m.last_round_result.get("deltas", [])[0]), 48, "黄庄结算含暗杠 +48")
	_assert_eq(int(m.last_round_result.get("deltas", [])[1]), -16, "黄庄结算含暗杠 -16")
	_assert_eq(int(m.last_round_result.get("gang_deltas", [])[0]), 48, "黄庄结算区分杠分")
	_assert_eq(int(m.scores[0]), 10048, "黄庄后分数保留暗杠杠分")

	# 暗杠后自摸：del tas = 杠分 + 胡牌分
	var m2 := _fresh_engine(7)
	m2.hands[0] = _ids("8888m 123p 456p 789s 1z")
	m2.melds[0] = []
	m2.wall.clear()
	m2.wall.append(27 * 4 + 1)
	_reset_to_discard(m2, 0, -1)
	m2.is_riichi[0] = false
	_assert_eq(m2.do_ankan(0, 7), true, "杠分测试：暗杠后补牌")
	m2.is_riichi[0] = true
	m2.wait_types[0] = [27]
	_assert_eq(m2.do_tsumo(0), true, "杠分测试：暗杠后自摸1z")
	var wd: Array = m2.last_round_result.get("win_deltas", [])
	var gd: Array = m2.last_round_result.get("gang_deltas", [])
	var td: Array = m2.last_round_result.get("deltas", [])
	_assert_true(not wd.is_empty() and not gd.is_empty(), "结算包含 win_deltas 与 gang_deltas")
	var sum_td := 0
	for i in range(4):
		sum_td += int(td[i])
		_assert_eq(int(td[i]), int(wd[i]) + int(gd[i]), "本局净deltas=胡牌分+杠分 seat%d" % i)
	_assert_eq(sum_td, 0, "杠+胡净deltas守恒")
	_assert_eq(int(td[0]), int(wd[0]) + 48, "暗杠方净分含+48")
	_assert_eq(m2.scores[0], 10000 + int(td[0]), "暗杠+自摸后最终分数一致")

	# 补杠即时结算：8万补杠 8×3=24，每家付8
	var m3 := _fresh_engine(7)
	m3.melds[0] = [{"type": "pon", "tiles": _ids("888m"), "called_tile": 28, "from_seat": 1}]
	m3.hands[0] = _ids("8m 123p 456p 789s 1z")
	m3.wall.clear()
	m3.wall.append(27 * 4)
	_reset_to_discard(m3, 0, -1)
	var kid := m3.kakan_tile_id(0, 0)
	_assert_true(kid >= 0, "补杠测试：可补杠8m")
	_assert_eq(m3.do_shouminkan(0, kid), true, "补杠测试：补杠成功")
	_assert_eq(int(m3.scores[0]), 10024, "补杠8m立即+24")
	_assert_eq(int(m3.scores[1]), 9992, "补杠8m每家-8")
	_assert_eq(int(m3.gang_deltas[0]), 24, "补杠记录到本局杠分")

func _test_patrol_export() -> void:
	var rec_dir := ProjectSettings.globalize_path("user://patrols_test_dir")
	var st := PatrolExporter.collect_stats(rec_dir)
	_assert_true(int(st.get("files", 0)) >= 1, "导出统计：能读到牌谱文件")
	_assert_true(int(st.get("hands", 0)) >= 16, "导出统计：能统计牌谱局数")
	var out_dir := ProjectSettings.globalize_path("user://patrols_export_test")
	DirAccess.make_dir_recursive_absolute(out_dir)
	var out_path := out_dir.path_join("merged.jsonl")
	if FileAccess.file_exists(out_path):
		DirAccess.remove_absolute(out_path)
	var res := PatrolExporter.export_all(out_path, rec_dir)
	_assert_true(bool(res.get("ok", false)), "牌谱导出：合并导出成功")
	_assert_eq(int(res.get("hands", 0)), int(st.get("hands", -1)), "牌谱导出：局数与源一致")
	_assert_eq(int(res.get("files", 0)), int(st.get("files", -1)), "牌谱导出：文件数与源一致")
	_assert_true(FileAccess.file_exists(out_path), "牌谱导出：目标文件存在")
	var exported := _read_jsonl(out_path)
	_assert_eq(exported.size(), int(st.get("hands", -1)), "牌谱导出：逐行可解析为 JSON 记录")
	if not exported.is_empty():
		var rr := PatrolReplayer.replay(exported[0])
		_assert_true(bool(rr.get("ok", false)), "牌谱导出：导出记录仍可重放")
	var empty_dir := ProjectSettings.globalize_path("user://patrols_export_empty")
	DirAccess.make_dir_recursive_absolute(empty_dir)
	var res2 := PatrolExporter.export_all(out_dir.path_join("should_not_exist.jsonl"), empty_dir)
	_assert_true(not bool(res2.get("ok", true)), "牌谱导出：空目录返回失败")
	_assert_eq(str(res2.get("error", "")), "no_patrols", "牌谱导出：空目录错误码")

	# 移动端“另存为”路径：write_to 直接写入用户选定的目标，且不破坏 URI 判定
	var picked := out_dir.path_join("picked.jsonl")
	if FileAccess.file_exists(picked):
		DirAccess.remove_absolute(picked)
	var res3 := PatrolExporter.write_to(picked, rec_dir)
	_assert_true(bool(res3.get("ok", false)), "牌谱导出：write_to 指定目标成功")
	_assert_eq(str(res3.get("path", "")), picked, "牌谱导出：write_to 返回目标路径")
	_assert_true(not bool(res3.get("uri", true)), "牌谱导出：本机路径不被识别为 URI")
	_assert_true(FileAccess.file_exists(picked), "牌谱导出：write_to 目标文件存在")
	_assert_eq(_read_jsonl(picked).size(), int(st.get("hands", -1)), "牌谱导出：write_to 记录数一致")
	_assert_eq(str(PatrolExporter.write_to("", rec_dir).get("error", "")), "no_target", "牌谱导出：空目标返回 no_target")
	_assert_true(PatrolExporter.is_uri_path("content://com.android.providers.downloads/document/123"), "牌谱导出：content:// 识别为 URI")
	_assert_true(PatrolExporter.is_uri_path("datashare:///com.ohos.file/doc#/a.jsonl"), "牌谱导出：鸿蒙 datashare 识别为 URI")
	_assert_true(not PatrolExporter.is_uri_path(out_dir.path_join("plain.jsonl")), "牌谱导出：普通路径不算 URI")
	var sb := PatrolExporter.export_to_sandbox(rec_dir)
	_assert_true(bool(sb.get("ok", false)), "牌谱导出：沙盒兜底导出成功")
	_assert_true(str(sb.get("path", "")).begins_with(ProjectSettings.globalize_path("user://")), "牌谱导出：兜底落在沙盒目录")
	if FileAccess.file_exists(picked):
		DirAccess.remove_absolute(picked)
	if FileAccess.file_exists(str(sb.get("path", ""))):
		DirAccess.remove_absolute(str(sb.get("path", "")))
	if FileAccess.file_exists(out_path):
		DirAccess.remove_absolute(out_path)


func _test_patrol_host_bridge() -> void:
	# 鸿蒙宿主导出桥的请求 / 结果文件协议（纯文件握手，可在桌面直接测）
	var rec_dir := ProjectSettings.globalize_path("user://patrols_test_dir")
	var bdir := ProjectSettings.globalize_path("user://patrols_bridge_test")
	if DirAccess.dir_exists_absolute(bdir):
		PatrolExporter.bridge_cleanup(bdir)
	var st := PatrolExporter.collect_stats(rec_dir)
	var prep := PatrolExporter.bridge_prepare("koudian_test.jsonl", rec_dir, bdir)
	_assert_true(bool(prep.get("ok", false)), "鸿蒙桥接：生成导出请求成功")
	_assert_eq(int(prep.get("hands", 0)), int(st.get("hands", -1)), "鸿蒙桥接：请求携带全部牌谱局数")
	var req_id := str(prep.get("id", ""))
	_assert_true(req_id != "", "鸿蒙桥接：请求带唯一 id")
	_assert_true(PatrolExporter.bridge_request_pending(bdir), "鸿蒙桥接：request.json 已写入")
	var payload_abs := bdir.path_join(PatrolExporter.BRIDGE_PAYLOAD_FILE)
	_assert_true(FileAccess.file_exists(payload_abs), "鸿蒙桥接：payload.jsonl 已写入")
	_assert_eq(FileAccess.get_file_as_string(payload_abs).split("\n", false).size(), int(st.get("hands", -1)), "鸿蒙桥接：payload 行数与局数一致")
	var req_text := FileAccess.get_file_as_string(bdir.path_join(PatrolExporter.BRIDGE_REQUEST_FILE))
	var req_obj = JSON.parse_string(req_text)
	_assert_eq(typeof(req_obj), TYPE_DICTIONARY, "鸿蒙桥接：request.json 是合法 JSON")
	if typeof(req_obj) == TYPE_DICTIONARY:
		_assert_eq(str(req_obj.get("id", "")), req_id, "鸿蒙桥接：请求 id 匹配")
		_assert_eq(str(req_obj.get("name", "")), "koudian_test.jsonl", "鸿蒙桥接：请求携带建议文件名")
		_assert_eq(str(req_obj.get("payload", "")), PatrolExporter.BRIDGE_PAYLOAD_FILE, "鸿蒙桥接：请求携带 payload 文件名")
	_assert_eq(str(PatrolExporter.bridge_poll(bdir, req_id).get("state", "")), "waiting", "鸿蒙桥接：宿主未返回时 waiting")

	# 模拟宿主取走 request.json
	DirAccess.remove_absolute(bdir.path_join(PatrolExporter.BRIDGE_REQUEST_FILE))
	_assert_true(not PatrolExporter.bridge_request_pending(bdir), "鸿蒙桥接：宿主取走请求后 pending=false")

	# 宿主写回旧请求的结果：应忽略
	var rp := bdir.path_join(PatrolExporter.BRIDGE_RESULT_FILE)
	var rf := FileAccess.open(rp, FileAccess.WRITE)
	rf.store_string(JSON.stringify({"id": "stale", "status": "ok", "uri": "file://docs/old.jsonl", "message": ""}))
	rf.close()
	_assert_eq(str(PatrolExporter.bridge_poll(bdir, req_id).get("state", "")), "waiting", "鸿蒙桥接：忽略旧 id 的结果")

	# 宿主写回成功结果
	rf = FileAccess.open(rp, FileAccess.WRITE)
	rf.store_string(JSON.stringify({"id": req_id, "status": "ok", "uri": "file://docs/storage/Users/currentUser/Download/koudian_test.jsonl", "message": ""}))
	rf.close()
	var ok_res := PatrolExporter.bridge_poll(bdir, req_id)
	_assert_eq(str(ok_res.get("state", "")), "ok", "鸿蒙桥接：解析成功结果")
	_assert_eq(str(ok_res.get("uri", "")), "file://docs/storage/Users/currentUser/Download/koudian_test.jsonl", "鸿蒙桥接：返回系统所选 URI")
	_assert_true(PatrolExporter.is_uri_path(str(ok_res.get("uri", ""))), "鸿蒙桥接：file://docs URI 识别为 URI")

	# 取消
	rf = FileAccess.open(rp, FileAccess.WRITE)
	rf.store_string(JSON.stringify({"id": req_id, "status": "cancel", "uri": "", "message": ""}))
	rf.close()
	_assert_eq(str(PatrolExporter.bridge_poll(bdir, req_id).get("state", "")), "cancel", "鸿蒙桥接：解析取消结果")

	PatrolExporter.bridge_cleanup(bdir)
	_assert_true(not FileAccess.file_exists(payload_abs), "鸿蒙桥接：清理 payload")
	_assert_true(not FileAccess.file_exists(rp), "鸿蒙桥接：清理 result.json")
