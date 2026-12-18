extends Node
## Persistent game settings: default Maximized window, Fullscreen <-> Windowed
## state memory, locale, solo match rules (4P/3P East/South, AI diff, Aka/Kuitan),
## character choice, player nickname, helper, SFX, BGM, voice, and discard shake.

signal settings_changed
signal tile_back_color_changed(color_id: String)
signal table_style_changed(style_id: String)
signal color_contrast_changed(value: float)

const CFG_PATH := "user://settings.cfg"
const TILE_BACK_COLORS: Array[String] = ["green", "blue", "yellow", "pink", "purple", "red"]
const TABLE_STYLES: Array[String] = ["pixel", "hd"]

var fullscreen: bool = false
var was_maximized: bool = true
var locale: String = "zh_CN"
var helper_enabled: bool = true
var sound_enabled: bool = true
var bgm_enabled: bool = true
var voice_enabled: bool = true
var sound_volume: float = 1.0
var bgm_volume: float = 1.0
var voice_volume: float = 1.0
var discard_shake_enabled: bool = false
var ai_speed_fast: bool = false
var auto_sort_enabled: bool = true
var auto_win_enabled: bool = false
var no_call_enabled: bool = false
var auto_tsumogiri_enabled: bool = false
var tile_back_color: String = "green"   # "green", "blue", "yellow", "pink", "purple"
var table_style: String = "pixel"       # "pixel" (default) | "hd"
var color_contrast: float = 1.0         # 0.0 (pure grayscale) .. 1.0 (default full color)

var _contrast_layer: CanvasLayer = null
var _contrast_rect: ColorRect = null
var _contrast_mat: ShaderMaterial = null

# Solo match rule defaults (configurable inside Settings modal)
var match_mode: String = "4p_east"     # 山西扣点：4p_single（一局）/ 4p_east（四局）/ 4p_south（八局）
var ai_difficulty: String = "normal"   # "easy", "normal", "hard", "master"
var aka_dora_enabled: bool = false
var kuitan_allowed: bool = false
var player_character_id: String = "roxy"
var player_character_skins: Dictionary = {}
var player_nickname: String = ""

func _ready() -> void:
	load_settings()
	I18n.set_locale(locale)
	if not DisplayServer.get_name().to_lower().contains("headless"):
		apply_display()
		_ensure_contrast_overlay()
		_apply_contrast_shader()

func load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(CFG_PATH) != OK:
		return
	fullscreen = bool(cfg.get_value("display", "fullscreen", false))
	was_maximized = bool(cfg.get_value("display", "was_maximized", true))
	locale = str(cfg.get_value("general", "locale", "zh_CN"))
	helper_enabled = bool(cfg.get_value("gameplay", "helper_enabled", true))
	sound_enabled = bool(cfg.get_value("audio", "sound_enabled", true))
	bgm_enabled = bool(cfg.get_value("audio", "bgm_enabled", true))
	voice_enabled = bool(cfg.get_value("audio", "voice_enabled", true))
	sound_volume = clampf(float(cfg.get_value("audio", "sound_volume", 1.0)), 0.0, 1.0)
	bgm_volume = clampf(float(cfg.get_value("audio", "bgm_volume", 1.0)), 0.0, 1.0)
	voice_volume = clampf(float(cfg.get_value("audio", "voice_volume", 1.0)), 0.0, 1.0)
	discard_shake_enabled = bool(cfg.get_value("gameplay", "discard_shake_enabled", false))
	ai_speed_fast = bool(cfg.get_value("gameplay", "ai_speed_fast", false))
	auto_sort_enabled = bool(cfg.get_value("gameplay", "auto_sort_enabled", true))
	auto_win_enabled = bool(cfg.get_value("gameplay", "auto_win_enabled", false))
	no_call_enabled = bool(cfg.get_value("gameplay", "no_call_enabled", false))
	auto_tsumogiri_enabled = bool(cfg.get_value("gameplay", "auto_tsumogiri_enabled", false))
	var raw_tc := str(cfg.get_value("visual", "tile_back_color", "green"))
	tile_back_color = raw_tc if raw_tc in TILE_BACK_COLORS else "green"
	var raw_ts := str(cfg.get_value("visual", "table_style", "pixel"))
	table_style = raw_ts if raw_ts in TABLE_STYLES else "pixel"
	color_contrast = clampf(float(cfg.get_value("visual", "color_contrast", 1.0)), 0.0, 1.0)

	match_mode = normalize_match_mode(str(cfg.get_value("rules", "match_mode", "4p_east")))
	ai_difficulty = str(cfg.get_value("rules", "ai_difficulty", "normal"))
	aka_dora_enabled = false
	kuitan_allowed = false
	player_character_id = str(cfg.get_value("profile", "character_id", "roxy"))
	var raw_skins = cfg.get_value("profile", "character_skins", {})
	player_character_skins = raw_skins.duplicate() if typeof(raw_skins) == TYPE_DICTIONARY else {}
	if player_character_id == "neco_arc":
		player_character_id = "arcueid"
		player_character_skins["arcueid"] = "neco_arc"
	elif player_character_id in ["tsumugi", "momo", "rin", "yoi", "mio", ""]:
		player_character_id = "roxy"
	player_nickname = str(cfg.get_value("profile", "nickname", ""))

func save_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("display", "fullscreen", fullscreen)
	cfg.set_value("display", "was_maximized", was_maximized)
	cfg.set_value("general", "locale", I18n.current_locale)
	cfg.set_value("gameplay", "helper_enabled", helper_enabled)
	cfg.set_value("audio", "sound_enabled", sound_enabled)
	cfg.set_value("audio", "bgm_enabled", bgm_enabled)
	cfg.set_value("audio", "voice_enabled", voice_enabled)
	cfg.set_value("audio", "sound_volume", sound_volume)
	cfg.set_value("audio", "bgm_volume", bgm_volume)
	cfg.set_value("audio", "voice_volume", voice_volume)
	cfg.set_value("gameplay", "discard_shake_enabled", discard_shake_enabled)
	cfg.set_value("gameplay", "ai_speed_fast", ai_speed_fast)
	cfg.set_value("gameplay", "auto_sort_enabled", auto_sort_enabled)
	cfg.set_value("gameplay", "auto_win_enabled", auto_win_enabled)
	cfg.set_value("gameplay", "no_call_enabled", no_call_enabled)
	cfg.set_value("gameplay", "auto_tsumogiri_enabled", auto_tsumogiri_enabled)
	cfg.set_value("visual", "tile_back_color", tile_back_color)
	cfg.set_value("visual", "table_style", table_style)
	cfg.set_value("visual", "color_contrast", color_contrast)

	cfg.set_value("rules", "match_mode", match_mode)
	cfg.set_value("rules", "ai_difficulty", ai_difficulty)
	cfg.set_value("rules", "aka_dora_enabled", aka_dora_enabled)
	cfg.set_value("rules", "kuitan_allowed", kuitan_allowed)
	cfg.set_value("profile", "character_id", player_character_id)
	cfg.set_value("profile", "character_skins", player_character_skins)
	cfg.set_value("profile", "nickname", player_nickname)
	cfg.save(CFG_PATH)
	settings_changed.emit()

func notify_settings_changed() -> void:
	settings_changed.emit()

static func normalize_match_mode(raw: String) -> String:
	match raw:
		"tonpuu", "4p_east", "3p_east": return "4p_east"
		"hanchan", "4p_south", "3p_south": return "4p_south"
		"single", "4p_single", "3p_single": return "4p_single"
		_: return "4p_east"

func apply_display() -> void:
	var root_win := get_tree().root
	if root_win == null:
		return
	root_win.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
	root_win.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_KEEP
	root_win.content_scale_stretch = Window.CONTENT_SCALE_STRETCH_FRACTIONAL

	# 移动端：固定 16:9 舞台居中留边，全屏常亮，不调用桌面窗口最大化 API
	if MobileProfile.is_mobile():
		DisplayServer.screen_set_keep_on(true)
		return

	if fullscreen:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN)
	else:
		var cur_mode := DisplayServer.window_get_mode()
		var leaving_fs := (
			cur_mode == DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN
			or cur_mode == DisplayServer.WINDOW_MODE_FULLSCREEN
		)
		if was_maximized:
			if leaving_fs:
				DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
				_restore_maximized_deferred.call_deferred()
			elif cur_mode != DisplayServer.WINDOW_MODE_MAXIMIZED:
				DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_MAXIMIZED)
		else:
			if leaving_fs or cur_mode == DisplayServer.WINDOW_MODE_MAXIMIZED:
				DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)

func _restore_maximized_deferred() -> void:
	await get_tree().process_frame
	if not fullscreen and was_maximized:
		DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_MAXIMIZED)

func set_tile_back_color(color_id: String) -> void:
	if color_id not in TILE_BACK_COLORS:
		return
	if tile_back_color == color_id:
		return
	tile_back_color = color_id
	save_settings()
	tile_back_color_changed.emit(tile_back_color)

func set_table_style(style_id: String) -> void:
	if style_id not in TABLE_STYLES:
		return
	if table_style == style_id:
		return
	table_style = style_id
	save_settings()
	table_style_changed.emit(table_style)

func set_color_contrast(val: float, save_now: bool = true) -> void:
	var clamped := clampf(val, 0.0, 1.0)
	if absf(color_contrast - clamped) < 0.001 and not save_now:
		return
	color_contrast = clamped
	if not DisplayServer.get_name().to_lower().contains("headless"):
		_ensure_contrast_overlay()
		_apply_contrast_shader()
	if save_now:
		save_settings()
	color_contrast_changed.emit(color_contrast)

func _ensure_contrast_overlay() -> void:
	if _contrast_layer != null and is_instance_valid(_contrast_layer):
		return
	_contrast_layer = CanvasLayer.new()
	_contrast_layer.name = "ColorContrastOverlay"
	_contrast_layer.layer = 120
	add_child(_contrast_layer)

	var sh := Shader.new()
	sh.code = """shader_type canvas_item;
uniform sampler2D screen_texture : hint_screen_texture, filter_linear;
uniform float contrast_level : hint_range(0.0, 1.0) = 1.0;

void fragment() {
	vec4 src = texture(screen_texture, SCREEN_UV);
	float luma = dot(src.rgb, vec3(0.2126, 0.7152, 0.0722));
	vec3 gray = vec3(luma);
	vec3 col = mix(gray, src.rgb, contrast_level);
	float c_fac = mix(0.86, 1.0, contrast_level);
	col = clamp((col - vec3(0.42)) * c_fac + vec3(0.42), 0.0, 1.0);
	COLOR = vec4(col, src.a);
}
"""
	_contrast_mat = ShaderMaterial.new()
	_contrast_mat.shader = sh
	_contrast_mat.set_shader_parameter("contrast_level", color_contrast)

	_contrast_rect = ColorRect.new()
	_contrast_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	_contrast_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_contrast_rect.color = Color(1.0, 1.0, 1.0, 1.0)
	_contrast_rect.material = _contrast_mat
	_contrast_rect.visible = (color_contrast < 0.999)
	_contrast_layer.add_child(_contrast_rect)

func _apply_contrast_shader() -> void:
	if _contrast_rect == null or not is_instance_valid(_contrast_rect):
		return
	var active := (color_contrast < 0.999)
	_contrast_rect.visible = active
	if _contrast_mat != null:
		_contrast_mat.set_shader_parameter("contrast_level", color_contrast)

func set_fullscreen(enabled: bool) -> void:
	if MobileProfile.is_mobile():
		return
	if fullscreen == enabled:
		return
	if enabled:
		var cur_mode := DisplayServer.window_get_mode()
		if cur_mode == DisplayServer.WINDOW_MODE_MAXIMIZED:
			was_maximized = true
		elif cur_mode == DisplayServer.WINDOW_MODE_WINDOWED:
			was_maximized = false
	fullscreen = enabled
	if not DisplayServer.get_name().to_lower().contains("headless"):
		apply_display()
	save_settings()

func get_character_skin(char_id: String) -> String:
	var parts := CharacterRegistry.split_spec(char_id)
	if parts[1] != "":
		return parts[1]
	return str(player_character_skins.get(parts[0], ""))

func set_character_skin(char_id: String, skin_id: String) -> void:
	var base_id := CharacterRegistry.split_spec(char_id)[0]
	if skin_id == "":
		player_character_skins.erase(base_id)
	else:
		player_character_skins[base_id] = skin_id
	save_settings()

func get_character_spec(char_id: String = "") -> String:
	var cid := char_id if char_id != "" else player_character_id
	var prof := CharacterRegistry.resolve_character(cid, get_character_skin(cid))
	if prof != null:
		return prof.get_full_spec()
	return CharacterRegistry.split_spec(cid)[0]
