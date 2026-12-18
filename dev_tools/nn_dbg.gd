extends SceneTree
## 逐层导出中间量，用于定位 Node 实现与上游的差异。

const OUT := "res://dev_tools/nn_dbg.json"

static func _tf0() -> PackedFloat32Array:
	var tf := PackedFloat32Array(); tf.resize(34 * 64); tf.fill(0.0); return tf

static func _gf0() -> PackedFloat32Array:
	var gf := PackedFloat32Array(); gf.resize(48); gf.fill(0.0); return gf


func _lst(a) -> Array:
	var out: Array = []
	for i in range(a.size()):
		var e = a[i]
		if e is Vector4:
			out.append(e.x); out.append(e.y); out.append(e.z); out.append(e.w)
		else:
			out.append(float(e))
	return out


func _init() -> void:
	NnAi4P.load_weights(NnAi4P.TIER_WEIGHTS_PATHS["hard"], "hard", true)
	NnAi4P.load_weights(NnAi4P.TIER_WEIGHTS_PATHS["master"], "master", true)

	var tf := _tf0()
	var gf := _gf0()
	var res := {}

	var m: Dictionary = NnAi4P._models["hard"]
	var disc: Dictionary = m["disc"]
	var cfg: Dictionary = m["disc_cfg"]
	res["hard_cfg"] = cfg
	res["hard_tw_head"] = _lst(disc["tw_v4"]).slice(0, 8)
	res["hard_gw_head"] = _lst(disc["gw_v4"]).slice(0, 8)
	res["hard_gb_head"] = _lst(disc["gb"]).slice(0, 8)
	res["hard_blk0_dw"] = _lst(disc["blocks"][0]["dw_w"]).slice(0, 10)
	res["hard_blk0_tm"] = _lst(disc["blocks"][0]["tm_w"]).slice(0, 6)
	res["hard_comp_w"] = _lst(disc["comp_v4"]).slice(0, 8)
	res["hard_film"] = _lst(disc["film_v4"]).slice(0, 8)

	var x := NnAi4P._run_backbone(disc, cfg, tf, gf)
	res["hard_backbone"] = _lst(x)

	# 弃牌头各阶段
	var H: int = cfg["H"]
	var comp_c: int = cfg["comp"]
	var fc_dim: int = cfg["fc"]
	var H4 := H / 4
	var x_v4 := PackedVector4Array()
	x_v4.resize(34 * H4)
	NnAi4P._pack_to_v4(x, x_v4, 34 * H)
	var comp_v4: PackedVector4Array = disc["comp_v4"]
	var comp_b: PackedFloat32Array = disc["comp_b"]
	var wcat := PackedFloat32Array(); wcat.resize(34 * comp_c + 48)
	for t in range(34):
		for o in range(comp_c):
			var v: float = comp_b[o] + NnAi4P._dot_v4(x_v4, t * H4, comp_v4, o * H4, H4)
			wcat[t * comp_c + o] = v if v > 0.0 else 0.0
	res["hard_wcat"] = _lst(wcat)

	res["hard_logits"] = _lst(NnAi4P.forward_discard(tf, gf, "hard"))

	var f := FileAccess.open(OUT, FileAccess.WRITE)
	f.store_string(JSON.stringify(res))
	f.close()
	print("DBG_DONE")
	quit(0)
