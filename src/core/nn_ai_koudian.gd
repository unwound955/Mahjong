class_name NnAiKoudian
extends RefCounted
## 山西扣点轻量神经网络策略（纯 GDScript 推理）。
## 支持三种权重格式：
##   · KDNN v1（153 维出牌网络）：magic "KDNN" + 5*u32(1,in,h1,h2,34) + f16
##       W1[h1][in], b1[h1], W2[h2][h1], b2[h2], policy[34][h2], b_policy[34], value_w[h2], value_b[1]
##       输出 34 种牌型 logits。
##   · KDN2（v2 回放分析网络）：magic "KDN2" + <9I(2,153,h1,h2,136,191,hc,3,0) + 12 个 f16 张量
##   · KDN3（v3 对局网络）：magic "KDN3" + <9I(3,325,h1,h2,136,363,hc,3,0) + 12 个 f16 张量
##       张量顺序：W1[h1][in], b1[h1], W2[h2][h1], b2[h2], W_self[self_out][h2], b_self[self_out],
##                 value_w[h2], value_b[1], Wc1[hc][claim_in], bc1[hc], Wc2[claim_out][hc], bc2[claim_out]
##       self 头输出 136 个自回合槽位（discard 0..33 / riichi 34..67 / ankan 68..101 / shouminkan 102..135），
##       claim 头输出 3 个鸣牌槽位（skip / pon / daiminkan）。非法槽位由 mask 置 -INF。

## 旧的 KDNN v1 权重（master 档回退路径 / bench_nn_speed 默认）
const WEIGHTS_PATH := "res://assets/ai/mahjong_nn_koudian.bin"
## v3 对局网络权重（存在时自动优先加载，master 档走 KDN3 全动作仲裁闭环）
const WEIGHTS_PATH_V3 := "res://assets/ai/mahjong_nn_koudian_v3.bin"

static var _loaded: bool = false
static var _attempted: bool = false
static var _cur_path: String = ""
static var _version: int = 0
static var _in_dim: int = 0
static var _h1: int = 0
static var _h2: int = 0
static var _out_dim: int = 0
static var _claim_in: int = 0
static var _hc: int = 0
static var _claim_out: int = 0
static var _w1: PackedFloat32Array = PackedFloat32Array()
static var _b1: PackedFloat32Array = PackedFloat32Array()
static var _w2: PackedFloat32Array = PackedFloat32Array()
static var _b2: PackedFloat32Array = PackedFloat32Array()
# 自回合输出头（v1: policy[34][h2]；v2/v3: W_self[136][h2]）
static var _wp: PackedFloat32Array = PackedFloat32Array()
static var _bp: PackedFloat32Array = PackedFloat32Array()
# v2/v3 附加：价值头 / 鸣牌头
static var _value_w: PackedFloat32Array = PackedFloat32Array()
static var _value_b: PackedFloat32Array = PackedFloat32Array()
static var _wc1: PackedFloat32Array = PackedFloat32Array()
static var _bc1: PackedFloat32Array = PackedFloat32Array()
static var _wc2: PackedFloat32Array = PackedFloat32Array()
static var _bc2: PackedFloat32Array = PackedFloat32Array()
## KDN3 头第 9 个 u32（保留字段）存放的「报听组 logit 偏置」f32（@2 校准用；0 = 不偏置）
static var _dama_bias: float = 0.0

static func dama_logit_bias() -> float:
	return _dama_bias

static func _auto_path() -> String:
	if FileAccess.file_exists(WEIGHTS_PATH_V3):
		return WEIGHTS_PATH_V3
	return WEIGHTS_PATH

static func is_loaded() -> bool:
	if not _attempted:
		preload_model(_auto_path())
	return _loaded

## 已加载权重版本：0=未加载 1=KDNN v1 2=KDN2 3=KDN3
static func loaded_version() -> int:
	if not _attempted:
		preload_model(_auto_path())
	if not _loaded:
		return 0
	return _version

## KDN3（v3 325 维特征 + 136 自回合槽 + 3 鸣牌槽）是否可用
static func is_kdn3() -> bool:
	return loaded_version() == 3

static func preload_model(path: String = WEIGHTS_PATH, force_reload: bool = false) -> bool:
	if _loaded and not force_reload and path == _cur_path:
		return true
	_attempted = true
	_loaded = false
	_version = 0
	_dama_bias = 0.0
	_cur_path = path
	if not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var bytes := f.get_buffer(f.get_length())
	f.close()
	if bytes.size() < 24:
		return false
	var magic := bytes.slice(0, 4).get_string_from_ascii()
	if magic == "KDNN":
		return _parse_kdnn_v1(bytes)
	if magic == "KDN2" or magic == "KDN3":
		return _parse_kdn23(bytes, 2 if magic == "KDN2" else 3)
	return false

static func _parse_kdnn_v1(bytes: PackedByteArray) -> bool:
	var version := int(bytes.decode_u32(4))
	if version != 1:
		return false
	_in_dim = int(bytes.decode_u32(8))
	_h1 = int(bytes.decode_u32(12))
	_h2 = int(bytes.decode_u32(16))
	_out_dim = int(bytes.decode_u32(20))
	if _in_dim != NnFeatures.FEATURE_DIM or _out_dim != 34 or _h1 <= 0 or _h2 <= 0:
		return false
	var off := [24]
	_w1 = _read_f16(bytes, off, _h1 * _in_dim)
	_b1 = _read_f16(bytes, off, _h1)
	_w2 = _read_f16(bytes, off, _h2 * _h1)
	_b2 = _read_f16(bytes, off, _h2)
	_wp = _read_f16(bytes, off, _out_dim * _h2)
	_bp = _read_f16(bytes, off, _out_dim)
	# 价值头权重存在但推理出牌暂不使用，读取时跳过即可（格式校验保持完整）
	if bytes.size() < int(off[0]) + _h2 * 2 + 2:
		return false
	_claim_in = 0
	_hc = 0
	_claim_out = 0
	_value_w = PackedFloat32Array()
	_value_b = PackedFloat32Array()
	_wc1 = PackedFloat32Array()
	_bc1 = PackedFloat32Array()
	_wc2 = PackedFloat32Array()
	_bc2 = PackedFloat32Array()
	_version = 1
	_loaded = true
	_dama_bias = 0.0
	return true

static func _parse_kdn23(bytes: PackedByteArray, expect_ver: int) -> bool:
	if bytes.size() < 40:
		return false
	var hdr_ver := int(bytes.decode_u32(4))
	if hdr_ver != expect_ver:
		return false
	var in_dim := int(bytes.decode_u32(8))
	var h1 := int(bytes.decode_u32(12))
	var h2 := int(bytes.decode_u32(16))
	var self_out := int(bytes.decode_u32(20))
	var claim_in := int(bytes.decode_u32(24))
	var hc := int(bytes.decode_u32(28))
	var claim_out := int(bytes.decode_u32(32))
	if h1 <= 0 or h2 <= 0 or hc <= 0 or claim_out != 3:
		return false
	if hdr_ver == 2:
		if in_dim != NnFeatures.FEATURE_DIM or self_out != 136 or claim_in != NnFeatures.CLAIM_FEATURE_DIM:
			return false
	else:
		if in_dim != NnFeatures.V3_FEATURE_DIM or self_out != 136 or claim_in != NnFeatures.V3_CLAIM_FEATURE_DIM:
			return false
	_in_dim = in_dim
	_h1 = h1
	_h2 = h2
	_out_dim = self_out
	_claim_in = claim_in
	_hc = hc
	_claim_out = claim_out
	# 文件大小校验：40B 头 + 全部 f16 张量
	var expect_bytes := 40 + 2 * (_h1 * _in_dim + _h1 + _h2 * _h1 + _h2 + _out_dim * _h2 + _out_dim \
			+ _h2 + 1 + _hc * _claim_in + _hc + _claim_out * _hc + _claim_out)
	if bytes.size() != expect_bytes:
		push_warning("NnAiKoudian: 权重大小不匹配 %d != %d (%s)" % [bytes.size(), expect_bytes, _cur_path])
		return false
	var off := [40]
	_w1 = _read_f16(bytes, off, _h1 * _in_dim)
	_b1 = _read_f16(bytes, off, _h1)
	_w2 = _read_f16(bytes, off, _h2 * _h1)
	_b2 = _read_f16(bytes, off, _h2)
	_wp = _read_f16(bytes, off, _out_dim * _h2)
	_bp = _read_f16(bytes, off, _out_dim)
	_value_w = _read_f16(bytes, off, _h2)
	_value_b = _read_f16(bytes, off, 1)
	_wc1 = _read_f16(bytes, off, _hc * _claim_in)
	_bc1 = _read_f16(bytes, off, _hc)
	_wc2 = _read_f16(bytes, off, _claim_out * _hc)
	_bc2 = _read_f16(bytes, off, _claim_out)
	if hdr_ver == 3:
		# 头保留字段（字节偏移 36）按 f32 解释为报听组 logit 偏置；非法/NaN 时归零
		var bias := bytes.decode_float(36)
		_dama_bias = bias if is_finite(bias) and absf(bias) <= 10.0 else 0.0
	else:
		_dama_bias = 0.0
	_version = hdr_ver
	_loaded = true
	return true

static func _read_f16(buf: PackedByteArray, off: Array, count: int) -> PackedFloat32Array:
	var arr := PackedFloat32Array()
	arr.resize(count)
	var pos: int = int(off[0])
	for i in range(count):
		arr[i] = buf.decode_half(pos)
		pos += 2
	off[0] = pos
	return arr

## 取隐藏层输出 a2（长度 h2）
static func _hidden(features: PackedFloat32Array) -> PackedFloat32Array:
	var a1 := PackedFloat32Array()
	a1.resize(_h1)
	for i in range(_h1):
		var s: float = _b1[i]
		var base: int = i * _in_dim
		for j in range(_in_dim):
			s += _w1[base + j] * features[j]
		a1[i] = s if s > 0.0 else 0.0
	var a2 := PackedFloat32Array()
	a2.resize(_h2)
	for i in range(_h2):
		var s: float = _b2[i]
		var base: int = i * _h1
		for j in range(_h1):
			s += _w2[base + j] * a1[j]
		a2[i] = s if s > 0.0 else 0.0
	return a2

## v1：(features 153, mask 34) → 34 牌型 logits；v2/v3：(features, mask 136) → 136 槽位 logits。非法槽位置 -INF
static func predict_logits(features: PackedFloat32Array, mask: PackedByteArray) -> PackedFloat32Array:
	if not is_loaded():
		return PackedFloat32Array()
	if features.size() != _in_dim:
		return PackedFloat32Array()
	var a2 := _hidden(features)
	var out := PackedFloat32Array()
	out.resize(_out_dim)
	var use_mask := mask.size() == _out_dim
	for t in range(_out_dim):
		if use_mask and int(mask[t]) <= 0:
			out[t] = -INF
			continue
		var s: float = _bp[t]
		var base: int = t * _h2
		for j in range(_h2):
			s += _wp[base + j] * a2[j]
		out[t] = s
	return out

## 自回合 argmax；v1 返回牌型 0..33，v2/v3 返回槽位 0..135（非法返回 -1）
static func predict(features: PackedFloat32Array, mask: PackedByteArray) -> int:
	var logits := predict_logits(features, mask)
	if logits.is_empty():
		return -1
	var best_t := -1
	var best_v := -INF
	for t in range(logits.size()):
		if logits[t] == -INF:
			continue
		if logits[t] > best_v:
			best_v = logits[t]
			best_t = t
	return best_t

## 鸣牌 3 槽 logits（仅 KDN2/KDN3）；非法槽位置 -INF
static func predict_claim_logits(features: PackedFloat32Array, mask: PackedByteArray) -> PackedFloat32Array:
	if not is_loaded():
		return PackedFloat32Array()
	if _claim_in <= 0 or features.size() != _claim_in:
		return PackedFloat32Array()
	var a1 := PackedFloat32Array()
	a1.resize(_hc)
	for i in range(_hc):
		var s: float = _bc1[i]
		var base: int = i * _claim_in
		for j in range(_claim_in):
			s += _wc1[base + j] * features[j]
		a1[i] = s if s > 0.0 else 0.0
	var out := PackedFloat32Array()
	out.resize(_claim_out)
	var use_mask := mask.size() == _claim_out
	for k in range(_claim_out):
		if use_mask and int(mask[k]) <= 0:
			out[k] = -INF
			continue
		var s: float = _bc2[k]
		var base: int = k * _hc
		for j in range(_hc):
			s += _wc2[base + j] * a1[j]
		out[k] = s
	return out

static func predict_claim(features: PackedFloat32Array, mask: PackedByteArray) -> int:
	var logits := predict_claim_logits(features, mask)
	if logits.is_empty():
		return -1
	var best_k := -1
	var best_v := -INF
	for k in range(logits.size()):
		if logits[k] == -INF:
			continue
		if logits[k] > best_v:
			best_v = logits[k]
			best_k = k
	return best_k

## 自回合槽位 mask（v2/v3 用）：与 AiPlayer.v3_self_action_scores 的槽位集合一致
static func self_slot_mask(engine: MatchEngine, seat: int) -> PackedByteArray:
	var mask := PackedByteArray()
	mask.resize(AiPlayer.SELF_SLOT_COUNT)
	mask.fill(0)
	if engine.phase != MatchEngine.Phase.WAIT_SELF_ACTION or engine.turn_seat != seat:
		return mask
	for tid_v in engine.get_legal_discards(seat):
		var t := int(tid_v) >> 2
		if t >= 0 and t < 34:
			mask[t] = 1
	if not engine.is_riichi[seat]:
		var acts := engine.get_self_actions(seat)
		for tid_v in acts.get("riichi_discards", []):
			var rt := int(tid_v) >> 2
			if rt >= 0 and rt < 34:
				mask[AiPlayer.SLOT_RIICHI_BASE + rt] = 1
		for tv in acts.get("ankan_types", []):
			var at := int(tv)
			if at >= 0 and at < 34:
				mask[AiPlayer.SLOT_ANKAN_BASE + at] = 1
		for tid_v in acts.get("shouminkan_tiles", []):
			var kt := int(tid_v) >> 2
			if kt >= 0 and kt < 34:
				mask[AiPlayer.SLOT_SHOUMINKAN_BASE + kt] = 1
	return mask

static func choose_discard_type(engine: MatchEngine, seat: int) -> int:
	if not is_loaded():
		return -1
	if _version == 3:
		return predict(NnFeatures.encode_v3(engine, seat), self_slot_mask(engine, seat))
	if _version == 2:
		# v2 无 v3 特征：用 encode_v3 前 325 维不可得 153 布局 → 仅支持 v1/v3 的便捷入口
		return -1
	var feats := NnFeatures.encode(engine, seat)
	var mask := NnFeatures.discard_mask(engine, seat)
	return predict(feats, mask)

# ============================================================
# 备用权重槽（仅用于对照基准 bench_ai 的 master_alt 档位；不影响主档/线上路径）
# ============================================================
static var _alt_loaded: bool = false
static var _alt_path: String = ""
static var _alt_version: int = 0
static var _alt_in_dim: int = 0
static var _alt_h1: int = 0
static var _alt_h2: int = 0
static var _alt_out_dim: int = 0
static var _alt_claim_in: int = 0
static var _alt_hc: int = 0
static var _alt_claim_out: int = 0
static var _alt_w1: PackedFloat32Array = PackedFloat32Array()
static var _alt_b1: PackedFloat32Array = PackedFloat32Array()
static var _alt_w2: PackedFloat32Array = PackedFloat32Array()
static var _alt_b2: PackedFloat32Array = PackedFloat32Array()
static var _alt_wp: PackedFloat32Array = PackedFloat32Array()
static var _alt_bp: PackedFloat32Array = PackedFloat32Array()
static var _alt_value_w: PackedFloat32Array = PackedFloat32Array()
static var _alt_value_b: PackedFloat32Array = PackedFloat32Array()
static var _alt_wc1: PackedFloat32Array = PackedFloat32Array()
static var _alt_bc1: PackedFloat32Array = PackedFloat32Array()
static var _alt_wc2: PackedFloat32Array = PackedFloat32Array()
static var _alt_bc2: PackedFloat32Array = PackedFloat32Array()
static var _alt_dama_bias: float = 0.0

static func preload_alt(path: String) -> bool:
	_alt_loaded = false
	_alt_version = 0
	_alt_dama_bias = 0.0
	_alt_path = path
	if not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var bytes := f.get_buffer(f.get_length())
	f.close()
	if bytes.size() < 40:
		return false
	var magic := bytes.slice(0, 4).get_string_from_ascii()
	if magic != "KDN3":
		return false
	return _parse_kdn3_alt(bytes)

static func is_alt_kdn3() -> bool:
	return _alt_loaded and _alt_version == 3

static func alt_dama_logit_bias() -> float:
	return _alt_dama_bias

static func _parse_kdn3_alt(bytes: PackedByteArray) -> bool:
	var hdr_ver := int(bytes.decode_u32(4))
	var in_dim := int(bytes.decode_u32(8))
	var h1 := int(bytes.decode_u32(12))
	var h2 := int(bytes.decode_u32(16))
	var self_out := int(bytes.decode_u32(20))
	var claim_in := int(bytes.decode_u32(24))
	var hc := int(bytes.decode_u32(28))
	var claim_out := int(bytes.decode_u32(32))
	if hdr_ver != 3 or h1 <= 0 or h2 <= 0 or hc <= 0 or claim_out != 3:
		return false
	if in_dim != NnFeatures.V3_FEATURE_DIM or self_out != 136 or claim_in != NnFeatures.V3_CLAIM_FEATURE_DIM:
		return false
	var expect_bytes := 40 + 2 * (h1 * in_dim + h1 + h2 * h1 + h2 + self_out * h2 + self_out \
			+ h2 + 1 + hc * claim_in + hc + claim_out * hc + claim_out)
	if bytes.size() != expect_bytes:
		push_warning("NnAiKoudian: alt 权重大小不匹配 %d != %d (%s)" % [bytes.size(), expect_bytes, _alt_path])
		return false
	_alt_in_dim = in_dim
	_alt_h1 = h1
	_alt_h2 = h2
	_alt_out_dim = self_out
	_alt_claim_in = claim_in
	_alt_hc = hc
	_alt_claim_out = claim_out
	var off := [40]
	_alt_w1 = _read_f16(bytes, off, h1 * in_dim)
	_alt_b1 = _read_f16(bytes, off, h1)
	_alt_w2 = _read_f16(bytes, off, h2 * h1)
	_alt_b2 = _read_f16(bytes, off, h2)
	_alt_wp = _read_f16(bytes, off, self_out * h2)
	_alt_bp = _read_f16(bytes, off, self_out)
	_alt_value_w = _read_f16(bytes, off, h2)
	_alt_value_b = _read_f16(bytes, off, 1)
	_alt_wc1 = _read_f16(bytes, off, hc * claim_in)
	_alt_bc1 = _read_f16(bytes, off, hc)
	_alt_wc2 = _read_f16(bytes, off, claim_out * hc)
	_alt_bc2 = _read_f16(bytes, off, claim_out)
	var bias := bytes.decode_float(36)
	_alt_dama_bias = bias if is_finite(bias) and absf(bias) <= 10.0 else 0.0
	_alt_version = 3
	_alt_loaded = true
	return true

static func predict_logits_alt(features: PackedFloat32Array, mask: PackedByteArray) -> PackedFloat32Array:
	if not is_alt_kdn3():
		return PackedFloat32Array()
	if features.size() != _alt_in_dim:
		return PackedFloat32Array()
	var a1 := PackedFloat32Array()
	a1.resize(_alt_h1)
	for i in range(_alt_h1):
		var s: float = _alt_b1[i]
		var base: int = i * _alt_in_dim
		for j in range(_alt_in_dim):
			s += _alt_w1[base + j] * features[j]
		a1[i] = s if s > 0.0 else 0.0
	var a2 := PackedFloat32Array()
	a2.resize(_alt_h2)
	for i in range(_alt_h2):
		var s: float = _alt_b2[i]
		var base: int = i * _alt_h1
		for j in range(_alt_h1):
			s += _alt_w2[base + j] * a1[j]
		a2[i] = s if s > 0.0 else 0.0
	var out := PackedFloat32Array()
	out.resize(_alt_out_dim)
	var use_mask := mask.size() == _alt_out_dim
	for t in range(_alt_out_dim):
		if use_mask and int(mask[t]) <= 0:
			out[t] = -INF
			continue
		var s: float = _alt_bp[t]
		var base: int = t * _alt_h2
		for j in range(_alt_h2):
			s += _alt_wp[base + j] * a2[j]
		out[t] = s
	return out

static func predict_claim_logits_alt(features: PackedFloat32Array, mask: PackedByteArray) -> PackedFloat32Array:
	if not is_alt_kdn3():
		return PackedFloat32Array()
	if features.size() != _alt_claim_in:
		return PackedFloat32Array()
	var a1 := PackedFloat32Array()
	a1.resize(_alt_hc)
	for i in range(_alt_hc):
		var s: float = _alt_bc1[i]
		var base: int = i * _alt_claim_in
		for j in range(_alt_claim_in):
			s += _alt_wc1[base + j] * features[j]
		a1[i] = s if s > 0.0 else 0.0
	var out := PackedFloat32Array()
	out.resize(_alt_claim_out)
	var use_mask := mask.size() == _alt_claim_out
	for k in range(_alt_claim_out):
		if use_mask and int(mask[k]) <= 0:
			out[k] = -INF
			continue
		var s: float = _alt_bc2[k]
		var base: int = k * _alt_hc
		for j in range(_alt_hc):
			s += _alt_wc2[base + j] * a1[j]
		out[k] = s
	return out

static func reset_cache() -> void:
	_loaded = false
	_attempted = false
	_cur_path = ""
	_version = 0
	_dama_bias = 0.0