class_name SettingsModal
extends ColorRect
## Unified Tabbed Settings Modal used by both Title Screen and In-Game Gear Settings.
## Organizes settings cleanly into 4 uncluttered pages:
##   1. General    ("general"):    Language, Display Mode (Windowed/Fullscreen), Discard Shake
##   2. Audio      ("audio"):      BGM, Character Voice, Mahjong SFX (Mute toggles + sliders)
##   3. Appearance ("appearance"): 3D Table Style (Pixel Art default / HD Classic), Tile Back Color (5 colors)
##   4. Gameplay   ("gameplay"):   In-Match Assist (Ri/Ho/Naki/Kiri/Speed/Helper) + Solo Match Rules (Title only)

signal settings_updated
signal assist_option_changed(option_id: String)
signal exit_match_requested
signal modal_closed

const TAB_ORDER: Array[String] = ["general", "audio", "appearance", "gameplay", "patrols"]
const TAB_ACCENTS := {
	"general": NeonStyle.NEON_GREEN,
	"audio": NeonStyle.NEON_MAGENTA,
	"appearance": NeonStyle.NEON_AMBER,
	"gameplay": NeonStyle.NEON_CYAN,
	"patrols": NeonStyle.NEON_AMBER,
}

var in_match_mode: bool = false
var _active_tab: String = "general"

var _panel: PanelContainer
var _title_lbl: Label
var _tab_buttons: Dictionary = {}
var _pages: Dictionary = {}

# Page 1: General
var _lang_lbl: Label
var _lang_ctrl: Dictionary = {}
var _lang_buttons: Dictionary = {}
var _display_sec_lbl: Label
var _win_btn: Button
var _fs_btn: Button
var _shake_btn: Button

# Page 2: Audio
var _audio_lbl: Label
var _bgm_ctrl: Dictionary = {}
var _voice_ctrl: Dictionary = {}
var _sound_ctrl: Dictionary = {}
var _bgm_btn: Button
var _voice_btn: Button
var _sound_btn: Button

# Page 3: Appearance
var _style_lbl: Label
var _table_style_buttons: Dictionary = {}
var _style_desc_lbl: Label
var _tile_color_lbl: Label
var _tc_ctrl: Dictionary = {}
var _tile_color_buttons: Dictionary = {}
var _contrast_lbl: Label
var _contrast_min_lbl: Label
var _contrast_slider: HSlider
var _contrast_val_lbl: Label

# Page 4: Gameplay
var _assist_lbl: Label
var _assist_buttons: Dictionary = {}
var _rules_box: VBoxContainer
var _mode_lbl: Label
var _mode_buttons: Dictionary = {}
var _diff_buttons: Dictionary = {}
var _aka_btn: Button
var _kuitan_btn: Button

# Page 5: Patrol Log Export
var _patrol_stats_lbl: Label
var _patrol_hint_lbl: Label
var _patrol_export_btn: Button
var _patrol_saveas_btn: Button
var _patrol_open_btn: Button
var _patrol_copy_btn: Button
var _patrol_path_lbl: Label
var _patrol_last_export_path: String = ""
var _patrol_last_export_name: String = ""
## 鸿蒙宿主导出桥的进行中请求（非空表示正在等系统“保存到…”结果）
var _patrol_bridge: Dictionary = {}

# Footer
var _exit_match_btn: Button
var _close_btn: Button

func _ready() -> void:
	color = Color(0.03, 0.05, 0.10, 0.82)
	size = Vector2(960, 540)
	visible = false
	_build_ui()

func open_modal(initial_tab: String = "") -> void:
	if initial_tab != "" and initial_tab in TAB_ORDER:
		_active_tab = initial_tab
	visible = true
	refresh()

func close_modal() -> void:
	if not visible:
		return
	Settings.save_settings()
	visible = false
	modal_closed.emit()

func select_tab(tab_id: String) -> void:
	if tab_id not in TAB_ORDER:
		return
	_active_tab = tab_id
	_sync_tab_visibility()

func get_active_tab() -> String:
	return _active_tab

func _unhandled_input(event: InputEvent) -> void:
	if not visible:
		return
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		close_modal()
		get_viewport().set_input_as_handled()

func _build_ui() -> void:
	var border_col := Color("#7c8aa3") if in_match_mode else NeonStyle.NEON_GREEN
	var panel_h := 436.0 if not in_match_mode else 424.0
	var panel_y := (540.0 - panel_h) * 0.5
	_panel = PanelContainer.new()
	_panel.name = "SettingsPanel"
	_panel.position = Vector2(170, panel_y)
	_panel.size = Vector2(620, panel_h)
	_panel.add_theme_stylebox_override("panel", NeonStyle.panel(border_col, Color("#0d1626", 0.98), 2, 14))
	add_child(_panel)

	var root_vb := VBoxContainer.new()
	root_vb.add_theme_constant_override("separation", 10)
	_panel.add_child(root_vb)

	# Title
	_title_lbl = Label.new()
	_title_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	NeonStyle.apply_label(_title_lbl, 24, NeonStyle.NEON_CYAN if in_match_mode else NeonStyle.NEON_GREEN)
	root_vb.add_child(_title_lbl)

	# Horizontal 4-Tab Bar
	var tab_row := HBoxContainer.new()
	tab_row.add_theme_constant_override("separation", 8)
	root_vb.add_child(tab_row)
	for tid: String in TAB_ORDER:
		var tb := NeonStyle.make_button("", TAB_ACCENTS[tid], Vector2(0, 30), 12)
		tb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var cap_t := tid
		tb.pressed.connect(func():
			SfxManager.play("hover")
			select_tab(cap_t)
		)
		tab_row.add_child(tb)
		_tab_buttons[tid] = tb

	# Subtle divider under tabs
	var div := ColorRect.new()
	div.custom_minimum_size = Vector2(0, 2)
	div.color = Color("#1e3150")
	root_vb.add_child(div)

	# Page host container (fills vertical space cleanly)
	var page_host := Control.new()
	page_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	page_host.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vb.add_child(page_host)

	_build_page_general(page_host)
	_build_page_audio(page_host)
	_build_page_appearance(page_host)
	_build_page_gameplay(page_host)
	_build_page_patrols(page_host)

	# Footer bar
	var foot := HBoxContainer.new()
	foot.alignment = BoxContainer.ALIGNMENT_CENTER
	foot.add_theme_constant_override("separation", 12)
	root_vb.add_child(foot)

	if in_match_mode:
		_exit_match_btn = NeonStyle.make_button("", NeonStyle.NEON_CRIMSON, Vector2(0, 32), 12)
		_exit_match_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_exit_match_btn.pressed.connect(func():
			SfxManager.play("clack")
			visible = false
			exit_match_requested.emit()
		)
		foot.add_child(_exit_match_btn)

	_close_btn = NeonStyle.make_button("", NeonStyle.NEON_CYAN, Vector2(180 if not in_match_mode else 0, 32), 12)
	if in_match_mode:
		_close_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_close_btn.pressed.connect(func():
		SfxManager.play("hover")
		close_modal()
	)
	foot.add_child(_close_btn)

	_sync_tab_visibility()

func _make_page(host: Control, tid: String, sep: int = 12) -> VBoxContainer:
	var vb := VBoxContainer.new()
	vb.set_anchors_preset(Control.PRESET_FULL_RECT)
	vb.add_theme_constant_override("separation", sep)
	vb.visible = (tid == _active_tab)
	host.add_child(vb)
	_pages[tid] = vb
	return vb

func _build_page_general(host: Control) -> void:
	var vb := _make_page(host, "general", 12)

	_lang_lbl = Label.new()
	NeonStyle.apply_label(_lang_lbl, 12, NeonStyle.NEON_GREEN)
	vb.add_child(_lang_lbl)

	_lang_ctrl = NeonStyle.make_language_row(false, 34, func():
		refresh()
		settings_updated.emit()
	)
	_lang_buttons = _lang_ctrl["buttons"]
	vb.add_child(_lang_ctrl["row"])

	var gap := Control.new()
	gap.custom_minimum_size = Vector2(0, 4)
	vb.add_child(gap)

	_display_sec_lbl = Label.new()
	NeonStyle.apply_label(_display_sec_lbl, 12, NeonStyle.NEON_CYAN)
	vb.add_child(_display_sec_lbl)

	var disp_row := HBoxContainer.new()
	disp_row.add_theme_constant_override("separation", 10)
	disp_row.visible = not MobileProfile.is_mobile()
	_display_sec_lbl.visible = not MobileProfile.is_mobile()
	vb.add_child(disp_row)

	_win_btn = NeonStyle.make_button("", NeonStyle.NEON_CYAN, Vector2(0, 34), 12)
	_win_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_win_btn.pressed.connect(func():
		SfxManager.play("hover")
		Settings.set_fullscreen(false)
		refresh()
		settings_updated.emit()
	)
	disp_row.add_child(_win_btn)

	_fs_btn = NeonStyle.make_button("", NeonStyle.NEON_CYAN, Vector2(0, 34), 12)
	_fs_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_fs_btn.pressed.connect(func():
		SfxManager.play("hover")
		Settings.set_fullscreen(true)
		refresh()
		settings_updated.emit()
	)
	disp_row.add_child(_fs_btn)

	_shake_btn = NeonStyle.make_button("", NeonStyle.NEON_GREEN, Vector2(0, 34), 12)
	_shake_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_shake_btn.pressed.connect(func():
		SfxManager.play("hover")
		Settings.discard_shake_enabled = not Settings.discard_shake_enabled
		Settings.save_settings()
		refresh()
		settings_updated.emit()
	)
	vb.add_child(_shake_btn)

func _build_page_audio(host: Control) -> void:
	var vb := _make_page(host, "audio", 16)

	_audio_lbl = Label.new()
	NeonStyle.apply_label(_audio_lbl, 12, NeonStyle.NEON_MAGENTA)
	vb.add_child(_audio_lbl)

	_bgm_ctrl = NeonStyle.make_setting_audio_row("bgm", func(): settings_updated.emit())
	_bgm_btn = _bgm_ctrl["mute_btn"]
	vb.add_child(_bgm_ctrl["row"])

	_voice_ctrl = NeonStyle.make_setting_audio_row("voice", func(): settings_updated.emit())
	_voice_btn = _voice_ctrl["mute_btn"]
	vb.add_child(_voice_ctrl["row"])

	_sound_ctrl = NeonStyle.make_setting_audio_row("sound", func(): settings_updated.emit())
	_sound_btn = _sound_ctrl["mute_btn"]
	vb.add_child(_sound_ctrl["row"])

func _build_page_appearance(host: Control) -> void:
	var vb := _make_page(host, "appearance", 6)

	_style_lbl = Label.new()
	NeonStyle.apply_label(_style_lbl, 12, NeonStyle.NEON_CYAN)
	vb.add_child(_style_lbl)

	var style_row := HBoxContainer.new()
	style_row.add_theme_constant_override("separation", 10)
	vb.add_child(style_row)
	for sid: String in Settings.TABLE_STYLES:
		var acc := NeonStyle.NEON_CYAN if sid == "hd" else NeonStyle.NEON_AMBER
		var b := NeonStyle.make_button("", acc, Vector2(0, 30), 12)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var cap_s := sid
		b.pressed.connect(func():
			SfxManager.play("hover")
			Settings.set_table_style(cap_s)
			refresh()
			settings_updated.emit()
		)
		style_row.add_child(b)
		_table_style_buttons[sid] = b

	_style_desc_lbl = Label.new()
	_style_desc_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	NeonStyle.apply_label(_style_desc_lbl, 12, Color("#9bb0cc"))
	vb.add_child(_style_desc_lbl)

	_tile_color_lbl = Label.new()
	NeonStyle.apply_label(_tile_color_lbl, 12, NeonStyle.NEON_AMBER)
	vb.add_child(_tile_color_lbl)

	_tc_ctrl = NeonStyle.make_tile_color_row(26, func():
		settings_updated.emit()
	)
	_tile_color_buttons = _tc_ctrl["buttons"]
	vb.add_child(_tc_ctrl["row"])

	_contrast_lbl = Label.new()
	NeonStyle.apply_label(_contrast_lbl, 12, NeonStyle.NEON_GREEN)
	vb.add_child(_contrast_lbl)

	var c_row := HBoxContainer.new()
	c_row.add_theme_constant_override("separation", 10)
	vb.add_child(c_row)

	_contrast_min_lbl = Label.new()
	_contrast_min_lbl.custom_minimum_size = Vector2(44, 0)
	NeonStyle.apply_label(_contrast_min_lbl, 12, NeonStyle.TEXT_DIM)
	c_row.add_child(_contrast_min_lbl)

	_contrast_slider = HSlider.new()
	_contrast_slider.min_value = 0.0
	_contrast_slider.max_value = 1.0
	_contrast_slider.step = 0.02
	_contrast_slider.value = Settings.color_contrast
	_contrast_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_contrast_slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_contrast_slider.custom_minimum_size = Vector2(180, 20)
	_contrast_slider.focus_mode = Control.FOCUS_NONE
	_contrast_slider.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

	var track_sb := StyleBoxFlat.new()
	track_sb.bg_color = Color("#0c1424")
	track_sb.border_color = Color("#2a3d61")
	track_sb.set_border_width_all(1)
	track_sb.set_corner_radius_all(2)
	track_sb.content_margin_top = 4
	track_sb.content_margin_bottom = 4
	_contrast_slider.add_theme_stylebox_override("slider", track_sb)

	var fill_sb := StyleBoxFlat.new()
	fill_sb.bg_color = NeonStyle.NEON_GREEN
	fill_sb.set_corner_radius_all(2)
	fill_sb.content_margin_top = 4
	fill_sb.content_margin_bottom = 4
	_contrast_slider.add_theme_stylebox_override("grabber_area", fill_sb)
	_contrast_slider.add_theme_stylebox_override("grabber_area_highlight", fill_sb)
	_contrast_slider.add_theme_icon_override("grabber", NeonStyle._get_slider_grabber(NeonStyle.NEON_GREEN))
	_contrast_slider.add_theme_icon_override("grabber_highlight", NeonStyle._get_slider_grabber(NeonStyle.NEON_GREEN.lightened(0.20)))
	_contrast_slider.value_changed.connect(func(v: float):
		Settings.set_color_contrast(v, false)
		_sync_contrast_label()
	)
	_contrast_slider.drag_ended.connect(func(_changed: bool):
		Settings.set_color_contrast(_contrast_slider.value, true)
		settings_updated.emit()
	)
	c_row.add_child(_contrast_slider)

	_contrast_val_lbl = Label.new()
	_contrast_val_lbl.custom_minimum_size = Vector2(56, 0)
	_contrast_val_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	NeonStyle.apply_label(_contrast_val_lbl, 12, NeonStyle.TEXT_MAIN)
	c_row.add_child(_contrast_val_lbl)

func _sync_contrast_label() -> void:
	if _contrast_val_lbl == null:
		return
	var pct := int(roundf(Settings.color_contrast * 100.0))
	if _contrast_lbl != null:
		_contrast_lbl.text = "%s (%d%%)" % [I18n.t("opt_contrast"), pct]
	_contrast_val_lbl.text = I18n.t("contrast_default")
	_contrast_val_lbl.add_theme_color_override("font_color", NeonStyle.NEON_GREEN if pct >= 99 else NeonStyle.TEXT_MAIN)

func _build_page_gameplay(host: Control) -> void:
	var vb := _make_page(host, "gameplay", 8)

	_assist_lbl = Label.new()
	NeonStyle.apply_label(_assist_lbl, 12, NeonStyle.NEON_CYAN)
	vb.add_child(_assist_lbl)

	var agrid := GridContainer.new()
	agrid.columns = 2
	agrid.add_theme_constant_override("h_separation", 8)
	agrid.add_theme_constant_override("v_separation", 6)
	vb.add_child(agrid)

	var btn_h := 34 if in_match_mode else 26
	var toggle_actions := {
		"auto_sort": func(): Settings.auto_sort_enabled = not Settings.auto_sort_enabled,
		"auto_win": func(): Settings.auto_win_enabled = not Settings.auto_win_enabled,
		"no_call": func(): Settings.no_call_enabled = not Settings.no_call_enabled,
		"auto_tsumogiri": func(): Settings.auto_tsumogiri_enabled = not Settings.auto_tsumogiri_enabled,
		"speed": func(): Settings.ai_speed_fast = not Settings.ai_speed_fast,
		"helper": func(): Settings.helper_enabled = not Settings.helper_enabled,
	}
	for aid: String in ["auto_sort", "auto_win", "no_call", "auto_tsumogiri", "speed", "helper"]:
		var b := NeonStyle.make_button("", NeonStyle.NEON_CYAN, Vector2(0, btn_h), 12)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var cap_a := aid
		b.pressed.connect(func():
			SfxManager.play("hover")
			(toggle_actions[cap_a] as Callable).call()
			Settings.save_settings()
			refresh()
			assist_option_changed.emit(cap_a)
			settings_updated.emit()
		)
		agrid.add_child(b)
		_assist_buttons[aid] = b

	# Solo Match Rules (Title Screen only)
	_rules_box = VBoxContainer.new()
	_rules_box.add_theme_constant_override("separation", 6)
	_rules_box.visible = not in_match_mode
	vb.add_child(_rules_box)

	var sp := Control.new()
	sp.custom_minimum_size = Vector2(0, 2)
	_rules_box.add_child(sp)

	_mode_lbl = Label.new()
	NeonStyle.apply_label(_mode_lbl, 12, NeonStyle.NEON_AMBER)
	_rules_box.add_child(_mode_lbl)

	var mode_row := HBoxContainer.new()
	mode_row.add_theme_constant_override("separation", 6)
	_rules_box.add_child(mode_row)
	for m_id: String in ["4p_single", "4p_east", "4p_south"]:
		var b := NeonStyle.make_button("", NeonStyle.NEON_CYAN, Vector2(0, 26), 12)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var cap_m := m_id
		b.pressed.connect(func():
			SfxManager.play("hover")
			Settings.match_mode = cap_m
			Settings.save_settings()
			refresh()
			settings_updated.emit()
		)
		mode_row.add_child(b)
		_mode_buttons[m_id] = b

	var diff_row := HBoxContainer.new()
	diff_row.add_theme_constant_override("separation", 5)
	_rules_box.add_child(diff_row)
	for d_id: String in ["easy", "normal", "hard", "master"]:
		var b := NeonStyle.make_button("", NeonStyle.NEON_MAGENTA if d_id == "master" else NeonStyle.NEON_AMBER, Vector2(0, 26), 11)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var cap_d := d_id
		b.pressed.connect(func():
			SfxManager.play("hover")
			Settings.ai_difficulty = cap_d
			Settings.save_settings()
			refresh()
			settings_updated.emit()
		)
		diff_row.add_child(b)
		_diff_buttons[d_id] = b

	var rule_row := HBoxContainer.new()
	rule_row.add_theme_constant_override("separation", 6)
	_rules_box.add_child(rule_row)

	_aka_btn = NeonStyle.make_button("", NeonStyle.NEON_CRIMSON, Vector2(0, 26), 12)
	_aka_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_aka_btn.pressed.connect(func():
		SfxManager.play("hover")
		Settings.aka_dora_enabled = not Settings.aka_dora_enabled
		Settings.save_settings()
		refresh()
		settings_updated.emit()
	)
	rule_row.add_child(_aka_btn)

	_kuitan_btn = NeonStyle.make_button("", NeonStyle.NEON_GREEN, Vector2(0, 26), 12)
	_kuitan_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_kuitan_btn.pressed.connect(func():
		SfxManager.play("hover")
		Settings.kuitan_allowed = not Settings.kuitan_allowed
		Settings.save_settings()
		refresh()
		settings_updated.emit()
	)
	rule_row.add_child(_kuitan_btn)
	# 山西扣点固定规则：无赤宝牌、无食断，隐藏这两项开关
	rule_row.visible = false

func _build_page_patrols(host: Control) -> void:
	var vb := _make_page(host, "patrols", 10)

	_patrol_stats_lbl = Label.new()
	NeonStyle.apply_label(_patrol_stats_lbl, 12, NeonStyle.NEON_CYAN)
	vb.add_child(_patrol_stats_lbl)

	_patrol_hint_lbl = Label.new()
	_patrol_hint_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	NeonStyle.apply_label(_patrol_hint_lbl, 12, Color("#9bb0cc"))
	vb.add_child(_patrol_hint_lbl)

	var row1 := HBoxContainer.new()
	row1.add_theme_constant_override("separation", 8)
	vb.add_child(row1)

	# 移动端：直接调系统“另存为”，由用户选保存位置；桌面端：导出到默认文档目录
	_patrol_export_btn = NeonStyle.make_button("", NeonStyle.NEON_AMBER, Vector2(0, 34), 12)
	_patrol_export_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_patrol_export_btn.pressed.connect(_on_export_patrols_pressed)
	row1.add_child(_patrol_export_btn)

	_patrol_saveas_btn = NeonStyle.make_button("", NeonStyle.NEON_CYAN, Vector2(0, 34), 12)
	_patrol_saveas_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_patrol_saveas_btn.pressed.connect(_on_saveas_patrols_pressed)
	row1.add_child(_patrol_saveas_btn)

	var row2 := HBoxContainer.new()
	row2.add_theme_constant_override("separation", 8)
	vb.add_child(row2)

	_patrol_open_btn = NeonStyle.make_button("", NeonStyle.NEON_CYAN, Vector2(0, 34), 12)
	_patrol_open_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_patrol_open_btn.pressed.connect(_on_open_patrol_folder_pressed)
	row2.add_child(_patrol_open_btn)

	_patrol_copy_btn = NeonStyle.make_button("", NeonStyle.NEON_GREEN, Vector2(0, 34), 12)
	_patrol_copy_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_patrol_copy_btn.pressed.connect(_on_copy_patrol_path_pressed)
	row2.add_child(_patrol_copy_btn)

	_patrol_path_lbl = Label.new()
	_patrol_path_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_patrol_path_lbl.size_flags_vertical = Control.SIZE_EXPAND_FILL
	NeonStyle.apply_label(_patrol_path_lbl, 12, NeonStyle.TEXT_MAIN)
	vb.add_child(_patrol_path_lbl)

func _current_patrol_export_dir() -> String:
	if _patrol_last_export_path != "" and not PatrolExporter.is_uri_path(_patrol_last_export_path) and FileAccess.file_exists(_patrol_last_export_path):
		return _patrol_last_export_path.get_base_dir()
	return PatrolExporter.source_dir_abs()

## UI 里显示目标位置：本机路径原样显示，系统 URI 只显示文件名/相对路径，避免一长串 content:// 刷屏
func _patrol_display_path(p: String) -> String:
	if p == "":
		return ""
	if not PatrolExporter.is_uri_path(p):
		return p
	# 鸿蒙 DocumentViewPicker 返回 file://docs/storage/Users/currentUser/Downloads/xxx.jsonl 这类 URI
	if p.begins_with("file://docs/"):
		var rel := p.substr("file://docs/".length()).uri_decode()
		return I18n.t("patrol_uri_target") + " / " + rel
	var tail := p.get_file()
	if tail == "":
		var cut := p.rfind("#")
		tail = p.substr(cut + 1) if cut >= 0 else p
	tail = tail.uri_decode()
	# SAF 返回的 URI 末段常常只是文档 ID（如 1、raw%3Axxx.jsonl），没有扩展名时用建议文件名兜底
	if not tail.contains(".") and _patrol_last_export_name != "":
		tail = _patrol_last_export_name
	if tail == "":
		return I18n.t("patrol_uri_target")
	return I18n.t("patrol_uri_target") + " / " + tail

func _refresh_patrols_page() -> void:
	if _patrol_stats_lbl == null:
		return
	var st := PatrolExporter.collect_stats()
	var kb := float(int(st.get("bytes", 0))) / 1024.0
	_patrol_stats_lbl.text = I18n.t("patrol_stats_fmt", {
		"hands": int(st.get("hands", 0)),
		"files": int(st.get("files", 0)),
		"kb": "%.1f" % kb,
	})
	var mobile := MobileProfile.is_mobile()
	var picker := PatrolExporter.supports_save_picker() or PatrolExporter.supports_host_export_bridge()
	_patrol_hint_lbl.text = I18n.t("patrol_export_hint")
	# 移动端主按钮直接走系统“另存为”；桌面端主按钮仍导出到默认文档目录
	_patrol_export_btn.text = I18n.t("patrol_export_pick_btn") if (mobile and picker) else I18n.t("patrol_export_btn")
	_patrol_saveas_btn.visible = picker and not mobile
	_patrol_saveas_btn.text = I18n.t("patrol_saveas_btn")
	_patrol_open_btn.visible = not mobile
	_patrol_open_btn.text = I18n.t("patrol_open_btn")
	_patrol_copy_btn.text = I18n.t("patrol_copy_btn")
	if _patrol_last_export_path != "" and (PatrolExporter.is_uri_path(_patrol_last_export_path) or FileAccess.file_exists(_patrol_last_export_path)):
		_patrol_path_lbl.text = I18n.t("patrol_last_export_fmt", {"path": _patrol_display_path(_patrol_last_export_path)})
		_patrol_path_lbl.add_theme_color_override("font_color", NeonStyle.NEON_GREEN)
	else:
		_patrol_path_lbl.text = I18n.t("patrol_source_fmt", {"path": PatrolExporter.source_dir_abs()})
		_patrol_path_lbl.add_theme_color_override("font_color", NeonStyle.TEXT_MAIN)

func _patrol_error_text(code: String) -> String:
	if code == "no_patrols" or code == "no_records":
		return I18n.t("patrol_no_records")
	if code == "cannot_create_dir":
		return I18n.t("patrol_err_dir")
	if code == "cannot_write" or code == "write_failed":
		return I18n.t("patrol_err_write")
	if code == "no_target":
		return I18n.t("patrol_pick_cancel")
	return code

## 打开系统“另存为”（Android 为 SAF，鸿蒙为宿主桥接的系统文件选择器，桌面为原生对话框）
func _open_patrol_save_picker() -> bool:
	if not _patrol_bridge.is_empty():
		return true
	var st := PatrolExporter.collect_stats()
	if int(st.get("hands", 0)) <= 0:
		_patrol_path_lbl.text = I18n.t("patrol_no_records")
		_patrol_path_lbl.add_theme_color_override("font_color", NeonStyle.NEON_CRIMSON)
		return false
	if PatrolExporter.supports_host_export_bridge():
		return _open_patrol_host_bridge()
	var filters := PackedStringArray(["*.jsonl;JSONL;application/jsonl", "*.*;All Files;*/*"])
	var suggested := PatrolExporter.timestamp_name()
	_patrol_last_export_name = suggested
	var ok := DisplayServer.file_dialog_show(
		I18n.t("patrol_pick_title"),
		"",
		suggested,
		false,
		DisplayServer.FILE_DIALOG_MODE_SAVE_FILE,
		filters,
		Callable(self, "_on_patrol_save_picked")
	)
	if not ok:
		# 系统对话框不可用：退回沙盒导出，至少不会丢数据
		_finish_patrol_export(PatrolExporter.export_to_sandbox())
		return false
	_patrol_path_lbl.text = I18n.t("patrol_pick_waiting")
	_patrol_path_lbl.add_theme_color_override("font_color", NeonStyle.NEON_CYAN)
	return true

func _on_patrol_save_picked(status: bool, paths: PackedStringArray, _filter_index: int) -> void:
	if not status or paths.is_empty():
		_patrol_path_lbl.text = I18n.t("patrol_pick_cancel")
		_patrol_path_lbl.add_theme_color_override("font_color", NeonStyle.NEON_AMBER)
		return
	_finish_patrol_export(PatrolExporter.write_to(paths[0]))

func _finish_patrol_export(res: Dictionary) -> void:
	if bool(res.get("ok", false)):
		_patrol_last_export_path = str(res.get("path", ""))
		if not PatrolExporter.is_uri_path(_patrol_last_export_path):
			_patrol_last_export_name = _patrol_last_export_path.get_file()
		_refresh_patrols_page()
		_patrol_path_lbl.text = I18n.t("patrol_export_ok_fmt", {
			"hands": int(res.get("hands", 0)),
			"path": _patrol_display_path(_patrol_last_export_path),
		})
		_patrol_path_lbl.add_theme_color_override("font_color", NeonStyle.NEON_GREEN)
	else:
		_patrol_path_lbl.text = I18n.t("patrol_export_fail_fmt", {"reason": _patrol_error_text(str(res.get("error", "")))})
		_patrol_path_lbl.add_theme_color_override("font_color", NeonStyle.NEON_CRIMSON)

## 鸿蒙：把合并后的牌谱交给 ArkTS 宿主（PatrolExportBridge.ets），由系统文件选择器选文件夹保存
func _open_patrol_host_bridge() -> bool:
	var suggested := PatrolExporter.timestamp_name()
	var prep := PatrolExporter.bridge_prepare(suggested)
	if not bool(prep.get("ok", false)):
		_patrol_path_lbl.text = I18n.t("patrol_no_records")
		_patrol_path_lbl.add_theme_color_override("font_color", NeonStyle.NEON_CRIMSON)
		return false
	_patrol_last_export_name = suggested
	prep["start_msec"] = Time.get_ticks_msec()
	prep["accepted"] = false
	_patrol_bridge = prep
	_patrol_path_lbl.text = I18n.t("patrol_pick_waiting")
	_patrol_path_lbl.add_theme_color_override("font_color", NeonStyle.NEON_CYAN)
	return true

func _process(_delta: float) -> void:
	if _patrol_bridge.is_empty():
		return
	var bdir := str(_patrol_bridge.get("dir", ""))
	if not PatrolExporter.bridge_request_pending(bdir):
		_patrol_bridge["accepted"] = true
	elif not bool(_patrol_bridge.get("accepted", false)) and Time.get_ticks_msec() - int(_patrol_bridge.get("start_msec", 0)) > PatrolExporter.BRIDGE_PICK_TIMEOUT_MSEC:
		# 宿主没有接管（旧版宿主 / 平台不匹配）：清掉请求，退回沙盒导出，至少不丢数据
		_patrol_bridge = {}
		PatrolExporter.bridge_cleanup(bdir)
		_finish_patrol_export(PatrolExporter.export_to_sandbox())
		return
	var res := PatrolExporter.bridge_poll(bdir, str(_patrol_bridge.get("id", "")))
	var state := str(res.get("state", "waiting"))
	if state == "waiting":
		return
	var pending := _patrol_bridge
	_patrol_bridge = {}
	PatrolExporter.bridge_cleanup(bdir)
	if state == "ok":
		_finish_patrol_export({
			"ok": true, "path": str(res.get("uri", "")),
			"hands": int(pending.get("hands", 0)), "files": int(pending.get("files", 0)),
			"bytes": int(pending.get("bytes", 0)), "skipped": int(pending.get("skipped", 0)),
			"uri": true,
		})
	elif state == "cancel":
		_patrol_path_lbl.text = I18n.t("patrol_pick_cancel")
		_patrol_path_lbl.add_theme_color_override("font_color", NeonStyle.NEON_AMBER)
	else:
		_finish_patrol_export({"ok": false, "error": "cannot_write"})

func _patrol_picker_available() -> bool:
	return PatrolExporter.supports_save_picker() or PatrolExporter.supports_host_export_bridge()

func _on_export_patrols_pressed() -> void:
	SfxManager.play("clack")
	# 移动端：让用户自己挑目录，不再默默写进应用私有目录
	if MobileProfile.is_mobile() and _patrol_picker_available():
		_open_patrol_save_picker()
		return
	_finish_patrol_export(PatrolExporter.export_all())

func _on_saveas_patrols_pressed() -> void:
	SfxManager.play("clack")
	if _patrol_picker_available():
		_open_patrol_save_picker()
		return
	_finish_patrol_export(PatrolExporter.export_to_sandbox())

func _on_open_patrol_folder_pressed() -> void:
	SfxManager.play("hover")
	var target := _current_patrol_export_dir()
	if PatrolExporter.reveal_path(target):
		return
	_patrol_path_lbl.text = I18n.t("patrol_open_fail") + "\n" + target
	_patrol_path_lbl.add_theme_color_override("font_color", NeonStyle.NEON_CRIMSON)

func _on_copy_patrol_path_pressed() -> void:
	SfxManager.play("hover")
	var target := _patrol_last_export_path if _patrol_last_export_path != "" else PatrolExporter.source_dir_abs()
	DisplayServer.clipboard_set(target)
	_patrol_path_lbl.text = I18n.t("patrol_copied") + "\n" + target
	_patrol_path_lbl.add_theme_color_override("font_color", NeonStyle.NEON_GREEN)

func _sync_tab_visibility() -> void:
	for tid: String in TAB_ORDER:
		if _pages.has(tid):
			(_pages[tid] as Control).visible = (tid == _active_tab)
		if _tab_buttons.has(tid):
			var b: Button = _tab_buttons[tid]
			var acc: Color = TAB_ACCENTS[tid] if tid == _active_tab else Color("#3a4966")
			NeonStyle.apply_button_style(b, acc, 12)

func refresh() -> void:
	theme = I18n.get_theme()
	_title_lbl.text = I18n.t("menu_settings")
	for tid: String in TAB_ORDER:
		(_tab_buttons[tid] as Button).text = I18n.t("tab_" + tid)
	_sync_tab_visibility()

	# Page 1: General
	_lang_lbl.text = I18n.t("menu_language")
	(_lang_ctrl["sync"] as Callable).call()
	_display_sec_lbl.text = I18n.t("sec_display")
	_win_btn.text = I18n.t("res_windowed")
	_fs_btn.text = I18n.t("res_fullscreen")
	NeonStyle.apply_button_style(_win_btn, NeonStyle.NEON_CYAN if not Settings.fullscreen else Color("#3a4966"), 12)
	NeonStyle.apply_button_style(_fs_btn, NeonStyle.NEON_CYAN if Settings.fullscreen else Color("#3a4966"), 12)
	_shake_btn.text = "%s: %s" % [I18n.t("opt_shake"), "ON" if Settings.discard_shake_enabled else "OFF"]
	NeonStyle.apply_button_style(_shake_btn, NeonStyle.NEON_GREEN if Settings.discard_shake_enabled else Color("#3a4966"), 12)

	# Page 2: Audio
	_audio_lbl.text = I18n.t("sec_audio")
	(_bgm_ctrl["name_lbl"] as Label).text = I18n.t("opt_bgm")
	_bgm_ctrl["sync"].call(Settings.bgm_enabled, Settings.bgm_volume)
	(_voice_ctrl["name_lbl"] as Label).text = I18n.t("opt_voice")
	_voice_ctrl["sync"].call(Settings.voice_enabled, Settings.voice_volume)
	(_sound_ctrl["name_lbl"] as Label).text = I18n.t("opt_sound")
	_sound_ctrl["sync"].call(Settings.sound_enabled, Settings.sound_volume)

	# Page 3: Appearance
	_style_lbl.text = I18n.t("opt_table_style")
	for sid: String in Settings.TABLE_STYLES:
		var b: Button = _table_style_buttons[sid]
		b.text = I18n.t("table_style_" + sid)
		var acc := (NeonStyle.NEON_CYAN if sid == "hd" else NeonStyle.NEON_AMBER) if sid == Settings.table_style else Color("#3a4966")
		NeonStyle.apply_button_style(b, acc, 12)
	_style_desc_lbl.text = I18n.t("table_style_%s_desc" % Settings.table_style)
	_tile_color_lbl.text = I18n.t("opt_tile_color")
	(_tc_ctrl["sync"] as Callable).call()
	_contrast_lbl.text = I18n.t("opt_contrast")
	_contrast_min_lbl.text = I18n.t("contrast_gray")
	_contrast_slider.set_value_no_signal(Settings.color_contrast)
	_sync_contrast_label()

	# Page 4: Gameplay
	_assist_lbl.text = I18n.t("sec_assist")
	var assist_entries := [
		["auto_sort", "%s: %s" % [I18n.t("opt_auto_sort"), "ON" if Settings.auto_sort_enabled else "OFF"], NeonStyle.NEON_GREEN, Settings.auto_sort_enabled],
		["auto_win", "%s: %s" % [I18n.t("opt_auto_win"), "ON" if Settings.auto_win_enabled else "OFF"], NeonStyle.NEON_CRIMSON, Settings.auto_win_enabled],
		["no_call", "%s: %s" % [I18n.t("opt_no_call"), "ON" if Settings.no_call_enabled else "OFF"], NeonStyle.NEON_MAGENTA, Settings.no_call_enabled],
		["auto_tsumogiri", "%s: %s" % [I18n.t("opt_auto_tsumogiri"), "ON" if Settings.auto_tsumogiri_enabled else "OFF"], NeonStyle.NEON_AMBER, Settings.auto_tsumogiri_enabled],
		["speed", "%s: %s" % [I18n.t("opt_speed_short"), "2x" if Settings.ai_speed_fast else "1x"], NeonStyle.NEON_AMBER, Settings.ai_speed_fast],
		["helper", "%s: %s" % [I18n.t("opt_helper"), "ON" if Settings.helper_enabled else "OFF"], NeonStyle.NEON_CYAN, Settings.helper_enabled],
	]
	for e in assist_entries:
		var b: Button = _assist_buttons[e[0]]
		b.text = e[1]
		NeonStyle.apply_button_style(b, e[2] if e[3] else Color("#3a4966"), 12)

	_rules_box.visible = not in_match_mode
	_mode_lbl.text = "%s · %s" % [I18n.t("rule_match_type"), I18n.t("menu_difficulty")]
	var cur_mode := Settings.normalize_match_mode(Settings.match_mode)
	for m_id in _mode_buttons.keys():
		var b: Button = _mode_buttons[m_id]
		b.text = I18n.t("mode_" + m_id)
		NeonStyle.apply_button_style(b, NeonStyle.NEON_CYAN if m_id == cur_mode else Color("#3a4966"), 12)

	for d_id in _diff_buttons.keys():
		var b: Button = _diff_buttons[d_id]
		b.text = I18n.t("diff_" + d_id)
		var d_acc := NeonStyle.NEON_MAGENTA if d_id == "master" else NeonStyle.NEON_AMBER
		NeonStyle.apply_button_style(b, d_acc if d_id == Settings.ai_difficulty else Color("#3a4966"), 11)

	_aka_btn.text = "%s: %s" % [I18n.t("rule_aka_dora"), "ON" if Settings.aka_dora_enabled else "OFF"]
	NeonStyle.apply_button_style(_aka_btn, NeonStyle.NEON_CRIMSON if Settings.aka_dora_enabled else Color("#3a4966"), 12)

	_kuitan_btn.text = "%s: %s" % [I18n.t("rule_kuitan"), "ON" if Settings.kuitan_allowed else "OFF"]
	NeonStyle.apply_button_style(_kuitan_btn, NeonStyle.NEON_GREEN if Settings.kuitan_allowed else Color("#3a4966"), 12)

	# Footer
	if _exit_match_btn != null:
		_exit_match_btn.text = I18n.t("menu_exit_match")
	_close_btn.text = I18n.t("menu_close")
	_refresh_patrols_page()
