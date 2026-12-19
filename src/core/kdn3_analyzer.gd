class_name Kdn3Analyzer
extends RefCounted
## v4：把 KDN3（v3 325 维 + 136 自回合槽 + 3 鸣牌槽）接进回放分析（ReplayAnalyzer）。
## 对外的 raw 结构与 NnAi4P.analyze_self_action / analyze_claim_action 一致：
##   {"valid": true, "kind": "self"|"claim", "seat": seat, "best": cand, "candidates": [按 logit 降序]}
## 候选：key / action / tile_type / tile_id / logit / prob / delta / rank_idx
## logit 取 KDN3 输出（报听组加 KDN3 头里的校准偏置，与 master 档一致）；KDN3 不可用时返回 {"valid": false}。

static func available() -> bool:
	return NnAiKoudian.is_kdn3()

static func _rank(raw: Array) -> Array:
	if raw.is_empty():
		return []
	var ranked: Array = raw.duplicate()
	ranked.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["logit"]) > float(b["logit"])
	)
	var max_lg := float(ranked[0]["logit"])
	var sum_exp := 0.0
	var exps: Array = []
	for c in ranked:
		var e := exp(clampf(float(c["logit"]) - max_lg, -30.0, 0.0))
		exps.append(e)
		sum_exp += e
	var inv := 1.0 / maxf(1e-9, sum_exp)
	for i in range(ranked.size()):
		var c2: Dictionary = ranked[i]
		c2["prob"] = float(exps[i]) * inv
		c2["delta"] = maxf(0.0, max_lg - float(c2["logit"]))
		c2["rank_idx"] = i
	return ranked

static func analyze_self_action(engine: MatchEngine, seat: int) -> Dictionary:
	if not available():
		return {"valid": false}
	var slots := AiPlayer.v3_self_action_scores(engine, seat, null)
	if slots.is_empty():
		return {"valid": false}
	var mask := PackedByteArray()
	mask.resize(AiPlayer.SELF_SLOT_COUNT)
	mask.fill(0)
	var items: Array = []
	for e in slots:
		var idx := AiPlayer.self_slot_index(str(e["action"]), int(e["tile_type"]))
		if idx < 0 or idx >= AiPlayer.SELF_SLOT_COUNT:
			continue
		mask[idx] = 1
		items.append({"e": e, "idx": idx})
	if items.is_empty():
		return {"valid": false}
	var logits := NnAiKoudian.predict_logits(NnFeatures.encode_v3(engine, seat), mask)
	var bias := NnAiKoudian.dama_logit_bias()
	var raw: Array = []
	for it in items:
		var e2: Dictionary = it["e"]
		var idx2: int = int(it["idx"])
		var lg := float(e2["score"]) / 10.0
		if logits.size() == AiPlayer.SELF_SLOT_COUNT:
			var l2 := float(logits[idx2])
			if idx2 >= AiPlayer.SLOT_RIICHI_BASE and idx2 < AiPlayer.SLOT_ANKAN_BASE:
				l2 += bias
			if l2 != -INF:
				lg = l2
		raw.append({
			"key": "%s:%d" % [str(e2["action"]), int(e2["tile_type"])],
			"action": str(e2["action"]),
			"tile_type": int(e2["tile_type"]),
			"tile_id": int(e2["tile_id"]),
			"logit": lg,
		})
	var ranked := _rank(raw)
	if ranked.is_empty():
		return {"valid": false}
	return {"valid": true, "kind": "self", "seat": seat, "best": ranked[0], "candidates": ranked}

static func analyze_claim_action(engine: MatchEngine, seat: int, opts: Dictionary) -> Dictionary:
	if not available():
		return {"valid": false}
	if not bool(opts.get("has_any", false)):
		return {"valid": false}
	var r := AiPlayer.v3_claim_scores(engine, seat, opts, null)
	var legal: Array = r["legal"]
	var scores: Array = r["scores"]
	var mask := PackedByteArray()
	mask.resize(AiPlayer.CLAIM_SLOT_COUNT)
	mask[0] = 1
	mask[1] = 1 if bool(legal[1]) else 0
	mask[2] = 1 if bool(legal[2]) else 0
	var logits := NnAiKoudian.predict_claim_logits(NnFeatures.encode_claim_v3(engine, seat), mask)
	var call_tid := int(engine.last_discard_tile_id)
	var names := ["skip", "pon", "daiminkan"]
	var raw: Array = []
	for k in range(AiPlayer.CLAIM_SLOT_COUNT):
		if not bool(legal[k]):
			continue
		var lg := float(scores[k]) / 10.0
		if logits.size() == AiPlayer.CLAIM_SLOT_COUNT and float(logits[k]) != -INF:
			lg = float(logits[k])
		raw.append({
			"key": names[k],
			"action": names[k],
			"tile_type": -1 if k == 0 else (call_tid >> 2),
			"tile_id": call_tid,
			"logit": lg,
		})
	var ranked := _rank(raw)
	if ranked.is_empty():
		return {"valid": false}
	return {"valid": true, "kind": "claim", "seat": seat, "best": ranked[0], "candidates": ranked, "called_tile_id": call_tid}