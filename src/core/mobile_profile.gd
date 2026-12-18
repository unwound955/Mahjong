class_name MobileProfile
extends RefCounted
## 移动端（Android / HarmonyOS Next / iOS）统一适配开关。
## 桌面端保持原有画质与操作方式，只在移动端启用触控容错与性能降档。

static func is_mobile() -> bool:
	var osn := OS.get_name().to_lower()
	if osn in ["android", "ios", "openharmony", "harmonyos", "ohos"]:
		return true
	return (
		OS.has_feature("mobile")
		or OS.has_feature("android")
		or OS.has_feature("ios")
		or OS.has_feature("openharmony")
		or OS.has_feature("ohos")
	)

static func is_android() -> bool:
	return OS.has_feature("android")

static func is_ohos() -> bool:
	return OS.has_feature("openharmony") or OS.has_feature("ohos")

## 高清 3D 牌桌在移动端的内部渲染分辨率：上限 1600x900，下限 1280x720，保持 16:9。
static func hd_3d_size(win_sz: Vector2i) -> Vector2i:
	if win_sz.x < 960 or win_sz.y < 540:
		return Vector2i(1280, 720) if is_mobile() else Vector2i(1920, 1080)
	var target_w := mini(win_sz.x, int(roundf(float(win_sz.y) * 16.0 / 9.0)))
	var target_h := mini(win_sz.y, int(roundf(float(win_sz.x) * 9.0 / 16.0)))
	if is_mobile():
		target_w = mini(target_w, 1600)
		target_h = mini(target_h, 900)
		return Vector2i(maxi(1280, target_w), maxi(720, target_h))
	return Vector2i(maxi(1920, target_w), maxi(1080, target_h))

## 像素 3D 牌桌内部渲染分辨率：桌面 1440x810，移动端 1152x648 省电。
static func pixel_3d_size() -> Vector2i:
	return Vector2i(1152, 648) if is_mobile() else Vector2i(1440, 810)

static func msaa_3d(desktop_msaa: int) -> int:
	return Viewport.MSAA_DISABLED if is_mobile() else desktop_msaa

static func anisotropy(desktop_level: int) -> int:
	return Viewport.ANISOTROPY_4X if is_mobile() else desktop_level

static func use_debanding() -> bool:
	return not is_mobile()