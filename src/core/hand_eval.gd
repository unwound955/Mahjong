class_name HandEval
extends RefCounted
## 山西扣点胡牌评估兼容层。
## 保留旧版 HandEval.evaluate(closed_ids, melds, win_tile_id, ctx) 的调用约定，
## 内部全部委托给 ShanxiRules.evaluate_hand，并附带旧 UI 读取的兼容字段
## （han / fu / yaku / total_win_points 等）。

static func evaluate(closed_ids: Array, melds: Array, win_tile_id: int, ctx: Dictionary = {}) -> Dictionary:
	var counts := ShanxiRules.counts34_from_ids(closed_ids)
	var minfo := ShanxiRules.meld_infos(melds)
	var t: int = win_tile_id >> 2
	var tsumo: bool = bool(ctx.get("is_tsumo", false))
	var chankan: bool = bool(ctx.get("is_chankan", false))
	var rules: Dictionary = ctx.get("shansi_rules", ShanxiRules.default_rules())
	var ev := ShanxiRules.evaluate_hand(counts, minfo, t, tsumo, false, false, chankan, rules)
	var out := ev.duplicate(true)
	var hus := int(ev.get("hus", 0))
	out["han"] = hus
	out["fu"] = 0
	out["yakuman_mult"] = 0
	out["limit_key"] = ""
	out["base_points"] = hus
	out["ron_points"] = hus
	out["tsumo_dealer"] = hus
	out["tsumo_non_dealer"] = hus
	out["total_win_points"] = hus
	out["yaku"] = []
	if bool(ev.get("valid", false)) and str(ev.get("pattern", "")) != "":
		out["yaku"] = [{"key": "shansi_pattern", "name": str(ev["pattern"]), "han": hus}]
	return out