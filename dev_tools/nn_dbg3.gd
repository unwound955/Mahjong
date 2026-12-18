extends SceneTree
const OUT := "res://dev_tools/nn_dbg3.json"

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
	var H: int = cfg["H"]
	var H4: int = H / 4
	var G: int = cfg["G"]
	var Cg: int = H / G
	var two_H4: int = 2 * H4

	NnAi4P._pack_to_v4(tf, NnAi4P._tf_v4, 34 * 64)
	NnAi4P._pack_to_v4(gf, NnAi4P._gf_v4, 48)
	var gw_v4: PackedVector4Array = disc["gw_v4"]
	var gb: PackedFloat32Array = disc["gb"]
	for o in range(H):
		NnAi4P._g_ctx[o] = gb[o] + NnAi4P._dot_v4(NnAi4P._gf_v4, 0, gw_v4, o * 12, 12)
	var tw_v4: PackedVector4Array = disc["tw_v4"]
	for t in range(34):
		var t4 := t * 16
		var xb := t * H
		for o in range(H):
			var acc := NnAi4P._g_ctx[o] + NnAi4P._dot_v4(NnAi4P._tf_v4, t4, tw_v4, o * 16, 16)
			NnAi4P._x_a[xb + o] = acc if acc > 0.0 else 0.0

	# block 0: 池化 + 全局上下文
	var gm := []
	var gx := []
	for c in range(H):
		var ss := 0.0
		var sm := -1e30
		for t in range(34):
			var v := NnAi4P._x_a[t * H + c]
			ss += v
			if v > sm: sm = v
		gm.append(ss / 34.0); gx.append(sm)
	var g_cat := PackedVector4Array(); g_cat.resize(two_H4)
	for i in range(H4):
		var j := i * 4
		g_cat[i] = Vector4(gm[j], gm[j+1], gm[j+2], gm[j+3])
		g_cat[H4 + i] = Vector4(gx[j], gx[j+1], gx[j+2], gx[j+3])
	var blk: Dictionary = disc["blocks"][0]
	var bgw: PackedVector4Array = blk["gw_v4"]
	var bgb: PackedFloat32Array = blk["gb"]
	var gctx_b := []
	for o in range(H):
		gctx_b.append(bgb[o] + NnAi4P._dot_v4(g_cat, 0, bgw, o * two_H4, two_H4))

	# tile 0 的混合项（走 vec4 路径，和上游完全一致）
	NnAi4P._pack_to_v4(NnAi4P._x_a, NnAi4P._x_v4, 34 * H)
	var Cg4 := Cg / 4
	var mixer := []
	for c in range(H):
		mixer.append(0.0)
	for g in range(G):
		var w_row := (g * 34 + 0) * 34
		var g_v4 := g * Cg4
		if Cg % 4 == 0:
			for k4 in range(Cg4):
				var acc_v := Vector4.ZERO
				for j in range(34):
					acc_v += NnAi4P._x_v4[j * H4 + g_v4 + k4] * (blk["tm_w"] as PackedFloat32Array)[w_row + j]
				var base := (g_v4 + k4) * 4
				mixer[base] = acc_v.x; mixer[base+1] = acc_v.y; mixer[base+2] = acc_v.z; mixer[base+3] = acc_v.w

	var dw_w: PackedFloat32Array = blk["dw_w"]
	var rank_w: PackedFloat32Array = blk["rank_w"]
	var tm_s: PackedFloat32Array = blk["tm_s"]
	var accs := []
	for c in range(H):
		var k5 := c * 5
		var dw := NnAi4P._x_a[0 * H + c] * dw_w[k5 + 2]
		dw += NnAi4P._x_a[1 * H + c] * dw_w[k5 + 3]
		dw += NnAi4P._x_a[2 * H + c] * dw_w[k5 + 4]
		var rk := (NnAi4P._x_a[0 * H + c] + NnAi4P._x_a[9 * H + c] + NnAi4P._x_a[18 * H + c]) * rank_w[c]
		accs.append({"c": c, "gctx": gctx_b[c], "mixer": mixer[c], "tms": tm_s[c], "dw": dw, "rank": rk,
			"sum": gctx_b[c] + mixer[c] * tm_s[c] + dw + rk})

	var res := {"gctx_b": gctx_b, "mixer": mixer, "accs": accs,
		"dw_w0": _lst(dw_w).slice(0, 8), "rank_w0": _lst(rank_w).slice(0, 8), "tm_s0": _lst(tm_s).slice(0, 8)}
	var f := FileAccess.open(OUT, FileAccess.WRITE)
	f.store_string(JSON.stringify(res))
	f.close()
	print("DBG3_DONE")
	quit(0)
