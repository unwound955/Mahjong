class_name NnAiKoudian
extends RefCounted
## 山西扣点轻量神经网络策略（纯 GDScript 推理）。
## 权重格式：magic "KDNN" + 5*u32(version,in,h1,h2,out) + f16 权重：
##   W1[h1][in], b1[h1], W2[h2][h1], b2[h2], policy[out][h2], b_policy[out], value_w[h2], value_b
## 输入特征见 NnFeatures（153 维），输出 34 种牌型的出牌 logits（非法牌型 mask 掉）。

const WEIGHTS_PATH := "res://assets/ai/mahjong_nn_koudian.bin"

static var _loaded: bool = false
static var _attempted: bool = false
static var _in_dim: int = 0
static var _h1: int = 0
static var _h2: int = 0
static var _out_dim: int = 0
static var _w1: PackedFloat32Array = PackedFloat32Array()
static var _b1: PackedFloat32Array = PackedFloat32Array()
static var _w2: PackedFloat32Array = PackedFloat32Array()
static var _b2: PackedFloat32Array = PackedFloat32Array()
static var _wp: PackedFloat32Array = PackedFloat32Array()
static var _bp: PackedFloat32Array = PackedFloat32Array()

static func is_loaded() -> bool:
	if not _attempted:
		preload_model(WEIGHTS_PATH)
	return _loaded

static func preload_model(path: String = WEIGHTS_PATH, force_reload: bool = false) -> bool:
	if _loaded and not force_reload and path == WEIGHTS_PATH:
		return true
	_attempted = true
	_loaded = false
	if not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var bytes := f.get_buffer(f.get_length())
	f.close()
	if bytes.size() < 24:
		return false
	if bytes.slice(0, 4).get_string_from_ascii() != "KDNN":
		return false
	var version := bytes.decode_u32(4)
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

static func predict(features: PackedFloat32Array, mask: PackedByteArray) -> int:
	var logits := predict_logits(features, mask)
	if logits.is_empty():
		return -1
	var best_t := -1
	var best_v := -INF
	for t in range(logits.size()):
		if mask.size() == _out_dim and int(mask[t]) <= 0:
			continue
		if logits[t] > best_v:
			best_v = logits[t]
			best_t = t
	return best_t

## 返回全部 34 个牌型的 logits（非法牌型已置 -INF），供硬档仲裁/调试使用
static func predict_logits(features: PackedFloat32Array, mask: PackedByteArray) -> PackedFloat32Array:
	if not is_loaded():
		return PackedFloat32Array()
	if features.size() != _in_dim:
		return PackedFloat32Array()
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
	var out := PackedFloat32Array()
	out.resize(_out_dim)
	for t in range(_out_dim):
		if mask.size() == _out_dim and int(mask[t]) <= 0:
			out[t] = -INF
			continue
		var s: float = _bp[t]
		var base: int = t * _h2
		for j in range(_h2):
			s += _wp[base + j] * a2[j]
		out[t] = s
	return out

static func choose_discard_type(engine: MatchEngine, seat: int) -> int:
	if not is_loaded():
		return -1
	var feats := NnFeatures.encode(engine, seat)
	var mask := NnFeatures.discard_mask(engine, seat)
	return predict(feats, mask)

static func reset_cache() -> void:
	_loaded = false
	_attempted = false