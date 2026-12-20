class_name NnValue
extends RefCounted
## P3 终局价值头（VALU 格式，纯 GDScript 推理）：
##   magic "VALU" + <4I(in_dim=325, h, out_dim=5, 0) + f16 W1[h][in], b1[h], W2[5][h], b2[5]
##   输入 325 维 v3 特征（NnFeatures.encode_v3）；输出 5 维：0..3 = 名次 logits（1st..4th），4 = 终分回归（(pts-10000)/10000）。
## 用途：P2b/P3 的 1 步价值前瞻 / 离线 RL 优势基线；缺失时所有调用返回空，不影响旧路径。

const MODEL_PATH := "res://assets/ai/mahjong_value.bin"
const IN_DIM := 325
const OUT_DIM := 5

static var _attempted: bool = false
static var _loaded: bool = false
static var _h: int = 0
static var _w1: PackedFloat32Array = PackedFloat32Array()
static var _b1: PackedFloat32Array = PackedFloat32Array()
static var _w2: PackedFloat32Array = PackedFloat32Array()
static var _b2: PackedFloat32Array = PackedFloat32Array()

static func is_loaded() -> bool:
	if not _attempted:
		load_model(MODEL_PATH)
	return _loaded

static func load_model(path: String = MODEL_PATH) -> bool:
	_attempted = true
	_loaded = false
	if not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var bytes := f.get_buffer(f.get_length())
	f.close()
	if bytes.size() < 20 or bytes.slice(0, 4).get_string_from_ascii() != "VALU":
		return false
	var in_dim := int(bytes.decode_u32(4))
	var h := int(bytes.decode_u32(8))
	var out_dim := int(bytes.decode_u32(12))
	if in_dim != IN_DIM or out_dim != OUT_DIM or h <= 0 or h > 512:
		return false
	var expect := 20 + 2 * (h * in_dim + h + out_dim * h + out_dim)
	if bytes.size() != expect:
		return false
	var off := [20]
	_h = h
	_w1 = _read_f16(bytes, off, h * in_dim)
	_b1 = _read_f16(bytes, off, h)
	_w2 = _read_f16(bytes, off, out_dim * h)
	_b2 = _read_f16(bytes, off, out_dim)
	_loaded = true
	return true

static func load_from(path: String) -> bool:
	return load_model(path)

static func _read_f16(buf: PackedByteArray, off: Array, count: int) -> PackedFloat32Array:
	var arr := PackedFloat32Array()
	arr.resize(count)
	var pos: int = int(off[0])
	for i in range(count):
		arr[i] = buf.decode_half(pos)
		pos += 2
	off[0] = pos
	return arr

## 前向：返回 5 维输出（4 名次 logits + 1 终分回归）；未加载/维度不符返回空数组
static func predict(feats: PackedFloat32Array) -> PackedFloat32Array:
	if not is_loaded() or feats.size() != IN_DIM:
		return PackedFloat32Array()
	var a1 := PackedFloat32Array()
	a1.resize(_h)
	for i in range(_h):
		var s: float = _b1[i]
		var base: int = i * IN_DIM
		for j in range(IN_DIM):
			s += _w1[base + j] * feats[j]
		a1[i] = s if s > 0.0 else 0.0
	var out := PackedFloat32Array()
	out.resize(OUT_DIM)
	for i in range(OUT_DIM):
		var s: float = _b2[i]
		var base: int = i * _h
		for j in range(_h):
			s += _w2[base + j] * a1[j]
		out[i] = s
	return out

## 期望效用（名次效用 u=[1.0,0.25,-0.25,-1.0]，数值越大越好）；未加载返回 NaN
static func expected_utility(feats: PackedFloat32Array) -> float:
	var o := predict(feats)
	if o.size() != OUT_DIM:
		return NAN
	var m := maxf(maxf(o[0], o[1]), maxf(o[2], o[3]))
	var e := 0.0
	var z := 0.0
	var u := [1.0, 0.25, -0.25, -1.0]
	for k in range(4):
		var p := exp(o[k] - m)
		z += p
		e += p * float(u[k])
	return e / maxf(1e-9, z)