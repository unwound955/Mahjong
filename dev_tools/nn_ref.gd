extends SceneTree
## 参考实现：调用上游 NnAi4P 的纯推理路径，把 logits 导出成 JSON 供 Node 版对拍。
## 只用合成输入（不依赖 MatchEngine），把「网络数学」这一步单独钉死。

const OUT_PATH := "res://dev_tools/nn_ref.json"


func _mk_tf(pattern: int) -> PackedFloat32Array:
	var tf := PackedFloat32Array()
	tf.resize(34 * 64)
	for i in range(34 * 64):
		match pattern:
			0:
				tf[i] = 0.0
			1:
				tf[i] = ((i * 37) % 97) / 97.0
			2:
				# 稀疏二值，模拟真实特征分布（大多数为 0/1）
				tf[i] = 1.0 if ((i * 53 + 11) % 29) < 5 else 0.0
			_:
				tf[i] = ((i * 13) % 17) / 8.5 - 1.0
	return tf


func _mk_gf(pattern: int) -> PackedFloat32Array:
	var gf := PackedFloat32Array()
	gf.resize(48)
	for i in range(48):
		match pattern:
			0:
				gf[i] = 0.0
			1:
				gf[i] = ((i * 29) % 71) / 71.0
			2:
				gf[i] = ((i * 7) % 11) / 5.5 - 1.0
			_:
				gf[i] = 1.0 if (i % 3) == 0 else 0.0
	return gf


func _arr_to_list(a: PackedFloat32Array) -> Array:
	var out: Array = []
	for i in range(a.size()):
		out.append(float(a[i]))
	return out


func _init() -> void:
	var res := {}
	for tier in ["master", "hard"]:
		if not NnAi4P.load_weights(NnAi4P.TIER_WEIGHTS_PATHS[tier], tier, true):
			printerr("load failed: ", tier)
			quit(1)
			return
		var tier_out := {}
		for pat in [0, 1, 2, 3]:
			var tf := _mk_tf(pat)
			var gf := _mk_gf(pat)
			tier_out["disc_%d" % pat] = _arr_to_list(NnAi4P.forward_discard(tf, gf, tier))
			# 副露 head 需要 opts（6 个候选 × 10 维）
			var opts := PackedFloat32Array()
			opts.resize(60)
			for i in range(60):
				opts[i] = ((i * 19) % 43) / 43.0
			tier_out["claim_%d" % pat] = _arr_to_list(NnAi4P.forward_claim(tf, gf, opts, tier))
			tier_out["tf_%d" % pat] = _arr_to_list(tf)
			tier_out["gf_%d" % pat] = _arr_to_list(gf)
			tier_out["opts_%d" % pat] = _arr_to_list(opts)
		res[tier] = tier_out

	var f := FileAccess.open(OUT_PATH, FileAccess.WRITE)
	if f == null:
		printerr("cannot write ", OUT_PATH)
		quit(1)
		return
	f.store_string(JSON.stringify(res))
	f.close()
	print("REF_DONE ", OUT_PATH)
	quit(0)
