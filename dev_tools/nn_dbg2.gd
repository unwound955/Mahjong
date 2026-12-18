extends SceneTree
const OUT := "res://dev_tools/nn_dbg2.json"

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
	var tf := PackedFloat32Array(); tf.resize(34 * 64); tf.fill(0.0)
	var gf := PackedFloat32Array(); gf.resize(48); gf.fill(0.0)
	var m: Dictionary = NnAi4P._models["hard"]
	var disc: Dictionary = m["disc"]
	var cfg: Dictionary = m["disc_cfg"]

	# 手动跑一次主干，逐个阶段 dump
	var H: int = cfg["H"]
	var H4: int = H / 4
	var G: int = cfg["G"]
	var Cg: int = H / G
	NnAi4P._pack_to_v4(tf, NnAi4P._tf_v4, 34 * 64)
	NnAi4P._pack_to_v4(gf, NnAi4P._gf_v4, 48)
	var gw_v4: PackedVector4Array = disc["gw_v4"]
	var gb: PackedFloat32Array = disc["gb"]
	for o in range(H):
		NnAi4P._g_ctx[o] = gb[o] + NnAi4P._dot_v4(NnAi4P._gf_v4, 0, gw_v4, o * 12, 12)
	var gctx0 := _lst(NnAi4P._g_ctx)

	var tw_v4: PackedVector4Array = disc["tw_v4"]
	for t in range(34):
		var t4 := t * 16
		var xb := t * H
		for o in range(H):
			var acc := NnAi4P._g_ctx[o] + NnAi4P._dot_v4(NnAi4P._tf_v4, t4, tw_v4, o * 16, 16)
			NnAi4P._x_a[xb + o] = acc if acc > 0.0 else 0.0
	var xa0 := _lst(NnAi4P._x_a).slice(0, H)

	# block 0, tile 0 的 mixer 项
	var blk: Dictionary = disc["blocks"][0]
	NnAi4P._pack_to_v4(NnAi4P._x_a, NnAi4P._x_v4, 34 * H)
	var mixer: Array = []
	for c in range(H):
		mixer.append(0.0)
	for g in range(G):
		var w_row := (g * 34 + 0) * 34
		var c_start := g * Cg
		for dc in range(Cg):
			var c := c_start + dc
			var msum := 0.0
			for j in range(34):
				msum += NnAi4P._x_a[j * H + c] * (blk["tm_w"] as PackedFloat32Array)[w_row + j]
			mixer[c] = msum
	var gm := []
	var gx := []
	for c in range(H):
		var ss := 0.0
		var sm := -1e30
		for t in range(34):
			var v := NnAi4P._x_a[t * H + c]
			ss += v
			if v > sm: sm = v
		gm.append(ss / 34.0)
		gx.append(sm)

	var res := {"cfg": cfg, "gctx0": gctx0, "xa0": xa0, "mixer": mixer, "gm": gm, "gx": gx}
	var f := FileAccess.open(OUT, FileAccess.WRITE)
	f.store_string(JSON.stringify(res))
	f.close()
	print("DBG2_DONE")
	quit(0)
