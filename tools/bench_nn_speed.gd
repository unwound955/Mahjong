extends SceneTree
## KDN 权重加载 + 纯 GDScript 推理耗时基准（headless，自适应 KDNN v1 / KDN2 / KDN3）
## 用法：
##   godot --headless --path . --script tools/bench_nn_speed.gd -- --iters=200 [--path=res://assets/ai/mahjong_nn_koudian_v3.bin]
##   缺省 --path：存在 v3 权重时用 v3，否则用旧 mahjong_nn_koudian.bin(v1)

func _initialize() -> void:
	call_deferred("_run")

func _run() -> void:
	var iters := 200
	var wpath := NnAiKoudian.WEIGHTS_PATH_V3 if FileAccess.file_exists(NnAiKoudian.WEIGHTS_PATH_V3) else NnAiKoudian.WEIGHTS_PATH
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--"):
			var kv := a.substr(2).split("=", true, 1)
			if kv.size() == 2:
				if kv[0] == "iters":
					iters = int(kv[1])
				elif kv[0] == "path":
					wpath = kv[1]
	var ok := NnAiKoudian.preload_model(wpath, true)
	if not ok:
		print("LOAD FAILED: ", wpath)
		quit(1)
		return
	var ver := NnAiKoudian.loaded_version()
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	var feat_dim := NnFeatures.V3_FEATURE_DIM if ver == 3 else NnFeatures.FEATURE_DIM
	var out_dim := 136 if ver >= 2 else 34
	var claim_in := NnFeatures.V3_CLAIM_FEATURE_DIM if ver == 3 else (NnFeatures.CLAIM_FEATURE_DIM if ver == 2 else 0)
	var feats := PackedFloat32Array()
	feats.resize(feat_dim)
	for i in range(feats.size()):
		feats[i] = rng.randf_range(0.0, 0.25)
	var mask := PackedByteArray()
	mask.resize(out_dim)
	for t in range(out_dim):
		mask[t] = 1 if (t % 3 == 0) else 0
	# 预热
	for i in range(20):
		NnAiKoudian.predict_logits(feats, mask)
	var t0 := Time.get_ticks_usec()
	for i in range(iters):
		NnAiKoudian.predict_logits(feats, mask)
	var dt := float(Time.get_ticks_usec() - t0) / 1000.0 / float(iters)
	var msg := "NN_SPEED version=%d path=%s iters=%d self_ms=%.2f" % [ver, wpath, iters, dt]
	if claim_in > 0:
		var cf := PackedFloat32Array()
		cf.resize(claim_in)
		for i in range(claim_in):
			cf[i] = rng.randf_range(0.0, 0.25)
		var cm := PackedByteArray([1, 1, 0])
		for i in range(10):
			NnAiKoudian.predict_claim_logits(cf, cm)
		var t1 := Time.get_ticks_usec()
		for i in range(iters):
			NnAiKoudian.predict_claim_logits(cf, cm)
		msg += " claim_ms=%.2f" % (float(Time.get_ticks_usec() - t1) / 1000.0 / float(iters))
	print(msg)
	quit(0)