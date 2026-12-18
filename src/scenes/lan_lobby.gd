extends Control
## Native Godot LAN Multiplayer Lobby (matching 2.png layout):
##   - Top bar: Back to Home | Title | Live LAN Status Pill
##   - Info Strip: Local LAN IP:port + [Copy] | Direct Connect IP:port + [Connect]
##   - Browse Mode: Left Active LAN Rooms + 4-digit Room Code Join | Right Create LAN Room panel
##   - Waiting Room Mode: Room Code & Rules Header, 3P/4P Seat Cards, Character Switcher, AI Controls, Start Match

var _bg_tex: Texture2D = null

var _back_btn: Button
var _title_lbl: Label
var _status_pill: PanelContainer
var _status_lbl: Label
var _err_lbl: Label

var _local_addr_lbl: Label
var _copy_btn: Button
var _copy_reset_timer: float = 0.0
var _ip_input: LineEdit
var _ip_connect_btn: Button

var _browse_root: HBoxContainer
var _rooms_count_lbl: Label
var _code_input: LineEdit
var _code_join_btn: Button
var _rooms_list_box: VBoxContainer

var _room_name_input: LineEdit
var _nick_input: LineEdit
var _create_mode: String = "4p_east"
var _create_diff: String = "normal"
var _create_aka: bool = false
var _create_kuitan: bool = false
var _create_prefill_ai: bool = true
var _mode_btns: Dictionary = {}
var _diff_btns: Dictionary = {}
var _aka_btn: Button
var _kuitan_btn: Button
var _prefill_btn: Button
var _create_room_btn: Button

var _waiting_root: PanelContainer
var _wait_title_lbl: Label
var _wait_code_lbl: Label
var _wait_rules_lbl: Label
var _wait_seats_box: HBoxContainer
var _wait_char_btns: Dictionary = {}
var _wait_skin_btn: Button
var _wait_add_ai_btn: Button
var _wait_start_btn: Button
var _wait_leave_btn: Button

func _ready() -> void:
	theme = I18n.get_theme()
	BgmManager.play_track("title", 0.4)
	_bg_tex = _load_tex("res://assets/ui/title_bg_elegant.png")

	_create_mode = Settings.normalize_match_mode(Settings.match_mode)
	_create_diff = Settings.ai_difficulty
	_create_aka = false
	_create_kuitan = false

	_build_ui()
	_connect_network_signals()

	if not LanNetwork.in_room:
		LanNetwork.start_discovery_listener()
	_refresh_view_mode()
	_refresh_discovered_rooms(LanNetwork.get_discovered_rooms())

func _exit_tree() -> void:
	if LanNetwork == null:
		return
	if LanNetwork.discovered_rooms_changed.is_connected(_refresh_discovered_rooms):
		LanNetwork.discovered_rooms_changed.disconnect(_refresh_discovered_rooms)
	if LanNetwork.room_state_changed.is_connected(_on_room_state_changed):
		LanNetwork.room_state_changed.disconnect(_on_room_state_changed)
	if LanNetwork.status_message.is_connected(_on_status_message):
		LanNetwork.status_message.disconnect(_on_status_message)
	if LanNetwork.joined_room_success.is_connected(_on_joined_room):
		LanNetwork.joined_room_success.disconnect(_on_joined_room)
	if LanNetwork.left_room.is_connected(_on_left_room):
		LanNetwork.left_room.disconnect(_on_left_room)
	if LanNetwork.match_starting_received.is_connected(_on_match_starting):
		LanNetwork.match_starting_received.disconnect(_on_match_starting)

func _process(delta: float) -> void:
	if _copy_reset_timer > 0.0:
		_copy_reset_timer -= delta
		if _copy_reset_timer <= 0.0 and _copy_btn != null:
			_copy_btn.text = I18n.t("lan_copy")

func _draw() -> void:
	if _bg_tex != null:
		draw_texture_rect(_bg_tex, Rect2(0, 0, 960, 540), false)
	draw_rect(Rect2(0, 0, 960, 540), Color(0.03, 0.05, 0.09, 0.72))

func _load_tex(path: String) -> Texture2D:
	if ResourceLoader.exists(path):
		var r = load(path)
		if r is Texture2D:
			return r
	var abs_p := ProjectSettings.globalize_path(path)
	if FileAccess.file_exists(abs_p):
		var img := Image.load_from_file(abs_p)
		if img != null:
			return ImageTexture.create_from_image(img)
	return null

func _connect_network_signals() -> void:
	LanNetwork.discovered_rooms_changed.connect(_refresh_discovered_rooms)
	LanNetwork.room_state_changed.connect(_on_room_state_changed)
	LanNetwork.status_message.connect(_on_status_message)
	LanNetwork.joined_room_success.connect(_on_joined_room)
	LanNetwork.left_room.connect(_on_left_room)
	LanNetwork.match_starting_received.connect(_on_match_starting)

func _style_line_edit(le: LineEdit, accent: Color) -> void:
	var sb := NeonStyle.panel(accent.darkened(0.25), Color("#0b1222", 0.96), 1, 5)
	var sb_f := NeonStyle.panel(accent, Color("#0f192d", 0.98), 2, 5)
	le.add_theme_stylebox_override("normal", sb)
	le.add_theme_stylebox_override("focus", sb_f)
	le.add_theme_font_size_override("font_size", 12)
	le.add_theme_color_override("font_color", Color.WHITE)
	le.add_theme_color_override("font_placeholder_color", Color("#6c7e9e"))

func _build_ui() -> void:
	var outer := VBoxContainer.new()
	outer.position = Vector2(20, 12)
	outer.size = Vector2(920, 516)
	outer.add_theme_constant_override("separation", 8)
	add_child(outer)

	# === 1. TOP HEADER BAR ===
	var top := HBoxContainer.new()
	top.custom_minimum_size = Vector2(0, 34)
	top.add_theme_constant_override("separation", 10)
	outer.add_child(top)

	_back_btn = NeonStyle.make_button(I18n.t("lan_back_home"), NeonStyle.NEON_CYAN, Vector2(126, 30), 12)
	_back_btn.pressed.connect(func():
		SfxManager.play("hover")
		LanNetwork.stop_discovery_listener()
		LanNetwork.leave_room()
		SceneTransition.transition_to("res://src/scenes/title_screen.tscn", NeonStyle.NEON_CYAN)
	)
	top.add_child(_back_btn)

	_title_lbl = Label.new()
	_title_lbl.text = I18n.t("lan_title")
	_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_title_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	NeonStyle.apply_label(_title_lbl, 24, NeonStyle.NEON_AMBER)
	top.add_child(_title_lbl)

	_status_pill = PanelContainer.new()
	_status_pill.custom_minimum_size = Vector2(138, 28)
	_status_pill.add_theme_stylebox_override("panel", NeonStyle.panel(NeonStyle.NEON_GREEN, Color("#0b241d", 0.94), 1, 5))
	top.add_child(_status_pill)
	_status_lbl = Label.new()
	_status_lbl.text = "● " + I18n.t("lan_status_ready")
	_status_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status_lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	NeonStyle.apply_label(_status_lbl, 12, NeonStyle.NEON_GREEN)
	_status_pill.add_child(_status_lbl)

	# === 2. UPPER LAN ADDRESS + DIRECT IP STRIP (2.png top dual card) ===
	var addr_row := HBoxContainer.new()
	addr_row.custom_minimum_size = Vector2(0, 74)
	addr_row.add_theme_constant_override("separation", 10)
	outer.add_child(addr_row)

	# Left card: Local LAN Access Address + Copy
	var local_card := PanelContainer.new()
	local_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	local_card.add_theme_stylebox_override("panel", NeonStyle.panel(NeonStyle.NEON_CYAN.darkened(0.2), Color("#0c1526", 0.94), 1, 8))
	addr_row.add_child(local_card)
	var lvb := VBoxContainer.new()
	lvb.add_theme_constant_override("separation", 4)
	local_card.add_child(lvb)
	var lt := Label.new()
	lt.text = I18n.t("lan_local_addr_title")
	NeonStyle.apply_label(lt, 12, NeonStyle.NEON_CYAN)
	lvb.add_child(lt)
	var lhb := HBoxContainer.new()
	lhb.add_theme_constant_override("separation", 6)
	lvb.add_child(lhb)
	var ip_box := PanelContainer.new()
	ip_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ip_box.add_theme_stylebox_override("panel", NeonStyle.panel(Color("#253957"), Color("#09101d", 0.95), 1, 4))
	lhb.add_child(ip_box)
	_local_addr_lbl = Label.new()
	_local_addr_lbl.text = LanNetwork.get_primary_lan_address()
	NeonStyle.apply_label(_local_addr_lbl, 12, Color("#9af4ff"))
	ip_box.add_child(_local_addr_lbl)
	_copy_btn = NeonStyle.make_button(I18n.t("lan_copy"), NeonStyle.NEON_CYAN, Vector2(64, 24), 12)
	_copy_btn.pressed.connect(func():
		SfxManager.play("hover")
		DisplayServer.clipboard_set(LanNetwork.get_primary_lan_address())
		_copy_btn.text = I18n.t("lan_copied")
		_copy_reset_timer = 1.6
	)
	lhb.add_child(_copy_btn)
	var lh := Label.new()
	lh.text = I18n.t("lan_local_addr_hint")
	NeonStyle.apply_label(lh, 12, NeonStyle.TEXT_DIM)
	lvb.add_child(lh)

	# Right card: Direct Connect IP
	var conn_card := PanelContainer.new()
	conn_card.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	conn_card.add_theme_stylebox_override("panel", NeonStyle.panel(NeonStyle.NEON_AMBER.darkened(0.25), Color("#0c1526", 0.94), 1, 8))
	addr_row.add_child(conn_card)
	var cvb := VBoxContainer.new()
	cvb.add_theme_constant_override("separation", 4)
	conn_card.add_child(cvb)
	var ct := Label.new()
	ct.text = I18n.t("lan_connect_ip_title")
	NeonStyle.apply_label(ct, 12, NeonStyle.NEON_AMBER)
	cvb.add_child(ct)
	var chb := HBoxContainer.new()
	chb.add_theme_constant_override("separation", 6)
	cvb.add_child(chb)
	_ip_input = LineEdit.new()
	_ip_input.placeholder_text = I18n.t("lan_connect_ip_placeholder")
	_ip_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ip_input.custom_minimum_size = Vector2(0, 24)
	_style_line_edit(_ip_input, NeonStyle.NEON_AMBER)
	chb.add_child(_ip_input)
	_ip_connect_btn = NeonStyle.make_button(I18n.t("lan_connect_btn"), NeonStyle.NEON_AMBER, Vector2(88, 24), 12)
	_ip_connect_btn.pressed.connect(_on_direct_connect_pressed)
	chb.add_child(_ip_connect_btn)
	_err_lbl = Label.new()
	_err_lbl.text = I18n.t("lan_connect_ip_hint")
	NeonStyle.apply_label(_err_lbl, 12, NeonStyle.TEXT_DIM)
	cvb.add_child(_err_lbl)

	# === 3A. BROWSE MODE SPLIT BODY (Left: Online Rooms | Right: Create LAN Room) ===
	_browse_root = HBoxContainer.new()
	_browse_root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_browse_root.add_theme_constant_override("separation", 10)
	outer.add_child(_browse_root)

	# Left Panel: Active LAN Rooms + Room Code Join
	var left_pnl := PanelContainer.new()
	left_pnl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_pnl.size_flags_stretch_ratio = 1.15
	left_pnl.add_theme_stylebox_override("panel", NeonStyle.panel(NeonStyle.NEON_CYAN.darkened(0.15), Color("#0c1526", 0.95), 2, 10))
	_browse_root.add_child(left_pnl)
	var left_vb := VBoxContainer.new()
	left_vb.add_theme_constant_override("separation", 8)
	left_pnl.add_child(left_vb)

	var lhead := HBoxContainer.new()
	lhead.add_theme_constant_override("separation", 6)
	left_vb.add_child(lhead)
	var rooms_t := Label.new()
	rooms_t.text = I18n.t("lan_rooms_title")
	rooms_t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	NeonStyle.apply_label(rooms_t, 12, NeonStyle.NEON_CYAN)
	lhead.add_child(rooms_t)
	_rooms_count_lbl = Label.new()
	NeonStyle.apply_label(_rooms_count_lbl, 12, NeonStyle.TEXT_DIM)
	lhead.add_child(_rooms_count_lbl)

	var code_row := HBoxContainer.new()
	code_row.add_theme_constant_override("separation", 6)
	left_vb.add_child(code_row)
	_code_input = LineEdit.new()
	_code_input.placeholder_text = I18n.t("lan_room_code_ph")
	_code_input.max_length = 4
	_code_input.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_code_input.custom_minimum_size = Vector2(0, 26)
	_style_line_edit(_code_input, NeonStyle.NEON_CYAN)
	code_row.add_child(_code_input)
	_code_join_btn = NeonStyle.make_button(I18n.t("lan_join_code_btn"), NeonStyle.NEON_CYAN, Vector2(96, 26), 12)
	_code_join_btn.pressed.connect(_on_join_by_code_pressed)
	code_row.add_child(_code_join_btn)

	var r_scroll := ScrollContainer.new()
	r_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left_vb.add_child(r_scroll)
	_rooms_list_box = VBoxContainer.new()
	_rooms_list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rooms_list_box.add_theme_constant_override("separation", 6)
	r_scroll.add_child(_rooms_list_box)

	# Right Panel: Create LAN Room (matching 2.png right panel!)
	var right_pnl := PanelContainer.new()
	right_pnl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_pnl.add_theme_stylebox_override("panel", NeonStyle.panel(NeonStyle.NEON_AMBER.darkened(0.15), Color("#0d1526", 0.96), 2, 10))
	_browse_root.add_child(right_pnl)
	var right_vb := VBoxContainer.new()
	right_vb.add_theme_constant_override("separation", 6)
	right_pnl.add_child(right_vb)

	var ctitle := Label.new()
	ctitle.text = I18n.t("lan_create_title")
	NeonStyle.apply_label(ctitle, 12, NeonStyle.NEON_AMBER)
	right_vb.add_child(ctitle)

	# Room Name + Player Nickname side by side
	var inputs_row := HBoxContainer.new()
	inputs_row.add_theme_constant_override("separation", 8)
	right_vb.add_child(inputs_row)

	var rn_vb := VBoxContainer.new()
	rn_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rn_vb.add_theme_constant_override("separation", 2)
	inputs_row.add_child(rn_vb)
	var rn_l := Label.new(); rn_l.text = I18n.t("lan_room_name_lbl"); NeonStyle.apply_label(rn_l, 12, NeonStyle.TEXT_DIM); rn_vb.add_child(rn_l)
	_room_name_input = LineEdit.new()
	_room_name_input.text = I18n.t("lan_room_name_default")
	_room_name_input.custom_minimum_size = Vector2(0, 24)
	_style_line_edit(_room_name_input, NeonStyle.NEON_AMBER)
	rn_vb.add_child(_room_name_input)

	var nk_vb := VBoxContainer.new()
	nk_vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	nk_vb.add_theme_constant_override("separation", 2)
	inputs_row.add_child(nk_vb)
	var nk_l := Label.new(); nk_l.text = I18n.t("lan_nick_lbl"); NeonStyle.apply_label(nk_l, 12, NeonStyle.TEXT_DIM); nk_vb.add_child(nk_l)
	_nick_input = LineEdit.new()
	_nick_input.text = Settings.player_nickname if Settings.player_nickname != "" else I18n.t("lan_nick_default")
	_nick_input.custom_minimum_size = Vector2(0, 24)
	_style_line_edit(_nick_input, NeonStyle.NEON_CYAN)
	nk_vb.add_child(_nick_input)

	# Match Type (4P East / 4P South / 3P East / 3P South)
	var ml := Label.new(); ml.text = I18n.t("rule_match_type"); NeonStyle.apply_label(ml, 12, NeonStyle.NEON_CYAN); right_vb.add_child(ml)
	var mrow := HBoxContainer.new()
	mrow.add_theme_constant_override("separation", 5)
	right_vb.add_child(mrow)
	for mid: String in ["4p_single", "4p_east", "4p_south"]:
		var b := NeonStyle.make_button(I18n.t("mode_" + mid), NeonStyle.NEON_CYAN, Vector2(0, 26), 12)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var cap_m := mid
		b.pressed.connect(func():
			SfxManager.play("hover")
			_create_mode = cap_m
			_refresh_create_controls()
		)
		mrow.add_child(b)
		_mode_btns[mid] = b

	# AI Difficulty
	var dl := Label.new(); dl.text = I18n.t("lan_ai_diff_lbl"); NeonStyle.apply_label(dl, 12, NeonStyle.NEON_AMBER); right_vb.add_child(dl)
	var drow := HBoxContainer.new()
	drow.add_theme_constant_override("separation", 5)
	right_vb.add_child(drow)
	for did: String in ["easy", "normal", "hard", "master"]:
		var b := NeonStyle.make_button(I18n.t("diff_" + did), NeonStyle.NEON_MAGENTA if did == "master" else NeonStyle.NEON_AMBER, Vector2(0, 26), 11)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var cap_d := did
		b.pressed.connect(func():
			SfxManager.play("hover")
			_create_diff = cap_d
			_refresh_create_controls()
		)
		drow.add_child(b)
		_diff_btns[did] = b

	# Rule Toggles (Aka + Kuitan) & Prefill AI
	var rrow := HBoxContainer.new()
	rrow.add_theme_constant_override("separation", 6)
	right_vb.add_child(rrow)
	_aka_btn = NeonStyle.make_button("", NeonStyle.NEON_CRIMSON, Vector2(0, 26), 12)
	_aka_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_aka_btn.pressed.connect(func():
		SfxManager.play("hover")
		_create_aka = not _create_aka
		_refresh_create_controls()
	)
	rrow.add_child(_aka_btn)

	_kuitan_btn = NeonStyle.make_button("", NeonStyle.NEON_GREEN, Vector2(0, 26), 12)
	_kuitan_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_kuitan_btn.pressed.connect(func():
		SfxManager.play("hover")
		_create_kuitan = not _create_kuitan
		_refresh_create_controls()
	)
	rrow.add_child(_kuitan_btn)
	rrow.visible = false  # 山西扣点无赤宝牌 / 食断开关

	_prefill_btn = NeonStyle.make_button("", NeonStyle.NEON_CYAN, Vector2(0, 26), 12)
	_prefill_btn.pressed.connect(func():
		SfxManager.play("hover")
		_create_prefill_ai = not _create_prefill_ai
		_refresh_create_controls()
	)
	right_vb.add_child(_prefill_btn)

	var sp := Control.new()
	sp.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right_vb.add_child(sp)

	_create_room_btn = NeonStyle.make_button(I18n.t("lan_create_btn"), NeonStyle.NEON_AMBER, Vector2(0, 36), 12)
	_create_room_btn.pressed.connect(_on_create_room_pressed)
	right_vb.add_child(_create_room_btn)

	_refresh_create_controls()

	# === 3B. WAITING ROOM PANEL (shown once hosting or joined!) ===
	_waiting_root = PanelContainer.new()
	_waiting_root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_waiting_root.visible = false
	_waiting_root.add_theme_stylebox_override("panel", NeonStyle.panel(NeonStyle.NEON_CYAN, Color("#0c1526", 0.96), 2, 12))
	outer.add_child(_waiting_root)

	var wvb := VBoxContainer.new()
	wvb.add_theme_constant_override("separation", 10)
	_waiting_root.add_child(wvb)

	var whead := HBoxContainer.new()
	whead.add_theme_constant_override("separation", 10)
	wvb.add_child(whead)
	_wait_title_lbl = Label.new()
	_wait_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	NeonStyle.apply_label(_wait_title_lbl, 24, NeonStyle.NEON_AMBER)
	whead.add_child(_wait_title_lbl)
	_wait_code_lbl = Label.new()
	NeonStyle.apply_label(_wait_code_lbl, 24, NeonStyle.NEON_CYAN)
	whead.add_child(_wait_code_lbl)

	_wait_rules_lbl = Label.new()
	NeonStyle.apply_label(_wait_rules_lbl, 12, NeonStyle.TEXT_DIM)
	wvb.add_child(_wait_rules_lbl)

	_wait_seats_box = HBoxContainer.new()
	_wait_seats_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_wait_seats_box.add_theme_constant_override("separation", 10)
	wvb.add_child(_wait_seats_box)

	# Character picker strip inside waiting room
	var char_row := HBoxContainer.new()
	char_row.alignment = BoxContainer.ALIGNMENT_CENTER
	char_row.add_theme_constant_override("separation", 6)
	wvb.add_child(char_row)
	var clbl := Label.new()
	clbl.text = I18n.t("home_char") + ":"
	NeonStyle.apply_label(clbl, 12, NeonStyle.NEON_MAGENTA)
	char_row.add_child(clbl)

	var char_scroll := ScrollContainer.new()
	char_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	char_scroll.custom_minimum_size = Vector2(0, 38)
	char_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	char_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	char_row.add_child(char_scroll)

	var char_strip := HBoxContainer.new()
	char_strip.add_theme_constant_override("separation", 4)
	char_strip.size_flags_vertical = Control.SIZE_SHRINK_BEGIN
	char_scroll.add_child(char_strip)

	for prof in CharacterRegistry.get_all_characters():
		var cb := NeonStyle.make_button(prof.get_display_name(), prof.accent_color, Vector2(72, 24), 12)
		var cap_cid := prof.id
		cb.pressed.connect(func():
			SfxManager.play("hover")
			Settings.player_character_id = cap_cid
			Settings.save_settings()
			LanNetwork.change_my_character(Settings.get_character_spec(cap_cid))
		)
		char_strip.add_child(cb)
		_wait_char_btns[prof.id] = cb

	_wait_skin_btn = NeonStyle.make_button(I18n.t("char_skin_lbl"), NeonStyle.NEON_AMBER, Vector2(126, 24), 12)
	_wait_skin_btn.visible = false
	_wait_skin_btn.pressed.connect(func():
		var p := CharacterRegistry.get_character(Settings.player_character_id)
		if p == null or not p.has_skins():
			return
		var ids := p.get_skin_ids()
		var cur_sid := Settings.get_character_skin(p.id)
		if cur_sid == "":
			cur_sid = p.get_default_skin_id()
		var cur_idx := ids.find(cur_sid)
		var next_sid := ids[0 if cur_idx < 0 else ((cur_idx + 1) % ids.size())]
		SfxManager.play("clack")
		Settings.set_character_skin(p.id, next_sid)
		LanNetwork.change_my_character(Settings.get_character_spec(p.id))
	)
	char_row.add_child(_wait_skin_btn)

	# Waiting room footer actions
	var wfoot := HBoxContainer.new()
	wfoot.alignment = BoxContainer.ALIGNMENT_CENTER
	wfoot.add_theme_constant_override("separation", 12)
	wvb.add_child(wfoot)

	_wait_leave_btn = NeonStyle.make_button(I18n.t("lan_leave_room"), NeonStyle.NEON_CRIMSON, Vector2(132, 34), 12)
	_wait_leave_btn.pressed.connect(func():
		SfxManager.play("hover")
		LanNetwork.leave_room()
	)
	wfoot.add_child(_wait_leave_btn)

	_wait_add_ai_btn = NeonStyle.make_button(I18n.t("lan_add_ai"), NeonStyle.NEON_CYAN, Vector2(124, 34), 12)
	_wait_add_ai_btn.pressed.connect(func():
		SfxManager.play("hover")
		LanNetwork.host_add_ai()
	)
	wfoot.add_child(_wait_add_ai_btn)

	_wait_start_btn = NeonStyle.make_button(I18n.t("lan_start_match"), NeonStyle.NEON_AMBER, Vector2(168, 34), 12)
	_wait_start_btn.pressed.connect(func():
		SfxManager.play("clack")
		LanNetwork.host_start_match()
	)
	wfoot.add_child(_wait_start_btn)

func _refresh_create_controls() -> void:
	for mid in _mode_btns.keys():
		NeonStyle.apply_button_style(_mode_btns[mid], NeonStyle.NEON_CYAN if mid == _create_mode else Color("#3a4966"), 12)
	for did in _diff_btns.keys():
		var d_acc := NeonStyle.NEON_MAGENTA if did == "master" else NeonStyle.NEON_AMBER
		NeonStyle.apply_button_style(_diff_btns[did], d_acc if did == _create_diff else Color("#3a4966"), 11)
	_aka_btn.text = "%s: %s" % [I18n.t("rule_aka_dora"), "ON" if _create_aka else "OFF"]
	NeonStyle.apply_button_style(_aka_btn, NeonStyle.NEON_CRIMSON if _create_aka else Color("#3a4966"), 12)
	_kuitan_btn.text = "%s: %s" % [I18n.t("rule_kuitan"), "ON" if _create_kuitan else "OFF"]
	NeonStyle.apply_button_style(_kuitan_btn, NeonStyle.NEON_GREEN if _create_kuitan else Color("#3a4966"), 12)
	_prefill_btn.text = "[%s] %s" % ["✓" if _create_prefill_ai else " ", I18n.t("lan_prefill_ai")]
	NeonStyle.apply_button_style(_prefill_btn, NeonStyle.NEON_CYAN if _create_prefill_ai else Color("#3a4966"), 12)

func _refresh_view_mode() -> void:
	var in_r := LanNetwork.in_room
	_browse_root.visible = not in_r
	_waiting_root.visible = in_r
	_local_addr_lbl.text = LanNetwork.get_primary_lan_address()

	if LanNetwork.is_hosting and in_r:
		_status_lbl.text = "● " + I18n.t("lan_status_hosting")
		NeonStyle.apply_label(_status_lbl, 12, NeonStyle.NEON_AMBER)
		_status_pill.add_theme_stylebox_override("panel", NeonStyle.panel(NeonStyle.NEON_AMBER, Color("#241b0b", 0.94), 1, 5))
	elif LanNetwork.is_client and in_r:
		_status_lbl.text = "● " + I18n.t("lan_status_connected")
		NeonStyle.apply_label(_status_lbl, 12, NeonStyle.NEON_CYAN)
		_status_pill.add_theme_stylebox_override("panel", NeonStyle.panel(NeonStyle.NEON_CYAN, Color("#0b1f29", 0.94), 1, 5))
	else:
		_status_lbl.text = "● " + I18n.t("lan_status_ready")
		NeonStyle.apply_label(_status_lbl, 12, NeonStyle.NEON_GREEN)
		_status_pill.add_theme_stylebox_override("panel", NeonStyle.panel(NeonStyle.NEON_GREEN, Color("#0b241d", 0.94), 1, 5))

	if in_r:
		_refresh_waiting_room(LanNetwork.room_state)

func _refresh_discovered_rooms(rooms: Array) -> void:
	_rooms_count_lbl.text = I18n.t("lan_rooms_count", {"n": rooms.size()})
	for c in _rooms_list_box.get_children():
		c.queue_free()

	if rooms.is_empty():
		var empty_card := PanelContainer.new()
		empty_card.custom_minimum_size = Vector2(0, 150)
		empty_card.add_theme_stylebox_override("panel", NeonStyle.panel(Color("#273957"), Color("#0a1220", 0.85), 1, 8))
		_rooms_list_box.add_child(empty_card)
		var evb := VBoxContainer.new()
		evb.alignment = BoxContainer.ALIGNMENT_CENTER
		evb.add_theme_constant_override("separation", 6)
		empty_card.add_child(evb)
		var et := Label.new()
		et.text = I18n.t("lan_no_rooms_title")
		et.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		NeonStyle.apply_label(et, 12, NeonStyle.TEXT_MAIN)
		evb.add_child(et)
		var eh := Label.new()
		eh.text = I18n.t("lan_no_rooms_hint")
		eh.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		eh.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		NeonStyle.apply_label(eh, 12, NeonStyle.TEXT_DIM)
		evb.add_child(eh)
		return

	for r in rooms:
		var card := PanelContainer.new()
		card.add_theme_stylebox_override("panel", NeonStyle.panel(NeonStyle.NEON_CYAN.darkened(0.25), Color("#101b30", 0.95), 1, 6))
		_rooms_list_box.add_child(card)
		var hb := HBoxContainer.new()
		hb.add_theme_constant_override("separation", 8)
		card.add_child(hb)

		var ivb := VBoxContainer.new()
		ivb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ivb.add_theme_constant_override("separation", 2)
		hb.add_child(ivb)

		var rname := Label.new()
		rname.text = "%s  [#%s]" % [str(r.get("name", "LAN")), str(r.get("code", "0000"))]
		NeonStyle.apply_label(rname, 12, Color.WHITE)
		ivb.add_child(rname)

		var meta := Label.new()
		var mode_str := I18n.t("mode_" + str(r.get("mode", "4p_east")))
		meta.text = "%s · %d+%d AI / %d · %s:%d" % [
			mode_str, int(r.get("humans", 1)), int(r.get("ai", 0)),
			int(r.get("max_players", 4)), str(r.get("ip", "127.0.0.1")), int(r.get("port", LanNetwork.DEFAULT_GAME_PORT)),
		]
		NeonStyle.apply_label(meta, 12, NeonStyle.TEXT_DIM)
		ivb.add_child(meta)

		var jbtn := NeonStyle.make_button(I18n.t("lan_join_btn"), NeonStyle.NEON_GREEN, Vector2(68, 28), 12)
		var cap_ip := str(r.get("ip", "127.0.0.1"))
		var cap_port := int(r.get("port", LanNetwork.DEFAULT_GAME_PORT))
		jbtn.pressed.connect(func():
			SfxManager.play("clack")
			_save_nickname()
			LanNetwork.join_room(cap_ip, cap_port, _nick_input.text, Settings.player_character_id)
		)
		hb.add_child(jbtn)

func _refresh_waiting_room(state: Dictionary) -> void:
	if state.is_empty():
		return
	_wait_title_lbl.text = str(state.get("name", I18n.t("lan_waiting_title")))
	_wait_code_lbl.text = I18n.t("lan_room_code_lbl", {"code": str(state.get("code", "0000"))})
	var m_str := I18n.t("mode_" + str(state.get("mode", "4p_east")))
	var d_str := I18n.t("diff_" + str(state.get("ai_difficulty", "normal")))
	_wait_rules_lbl.text = "%s  ·  %s  ·  %s:%s  ·  %s:%s" % [
		m_str, d_str,
		I18n.t("rule_aka_dora"), "ON" if bool(state.get("aka_dora", true)) else "OFF",
		I18n.t("rule_kuitan"), "ON" if bool(state.get("kuitan", true)) else "OFF",
	]

	for c in _wait_seats_box.get_children():
		c.queue_free()

	var seats: Array = state.get("seats", [])
	var wind_keys := ["wind_0", "wind_1", "wind_2", "wind_3"]
	for i in range(seats.size()):
		var sd: Dictionary = seats[i]
		var stype := str(sd.get("type", "empty"))
		var prof := CharacterRegistry.resolve_character(str(sd.get("char_id", "roxy")))
		if prof == null:
			prof = CharacterRegistry.get_default_character()
		var accent := prof.accent_color if stype != "empty" else Color("#354766")

		var scard := PanelContainer.new()
		scard.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		scard.add_theme_stylebox_override("panel", NeonStyle.panel(accent, Color("#101a2e", 0.94), 2 if stype == "human" else 1, 8))
		_wait_seats_box.add_child(scard)

		var svb := VBoxContainer.new()
		svb.alignment = BoxContainer.ALIGNMENT_CENTER
		svb.add_theme_constant_override("separation", 6)
		scard.add_child(svb)

		var wlbl := Label.new()
		wlbl.text = I18n.t(wind_keys[i % 4])
		wlbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		NeonStyle.apply_label(wlbl, 12, NeonStyle.NEON_AMBER if i == 0 else NeonStyle.NEON_CYAN)
		svb.add_child(wlbl)

		var av := TextureRect.new()
		av.custom_minimum_size = Vector2(72, 72)
		av.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		av.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		av.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		av.texture = prof.get_avatar("neutral")
		av.modulate = Color.WHITE if stype != "empty" else Color(0.35, 0.4, 0.5, 0.45)
		svb.add_child(av)

		var nlbl := Label.new()
		nlbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		if stype == "human":
			nlbl.text = str(sd.get("name", "Player"))
			NeonStyle.apply_label(nlbl, 12, Color.WHITE)
		elif stype == "ai":
			nlbl.text = "%s (%s)" % [prof.get_display_name(), I18n.t("lan_seat_ai")]
			NeonStyle.apply_label(nlbl, 12, NeonStyle.NEON_CYAN)
		else:
			nlbl.text = I18n.t("lan_seat_empty")
			NeonStyle.apply_label(nlbl, 12, NeonStyle.TEXT_DIM)
		svb.add_child(nlbl)

		var badge := Label.new()
		badge.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		if i == 0 and stype == "human":
			badge.text = "[" + I18n.t("lan_seat_host") + "]"
			NeonStyle.apply_label(badge, 12, NeonStyle.NEON_AMBER)
		elif stype == "human":
			badge.text = "[" + I18n.t("lan_seat_ready") + "]"
			NeonStyle.apply_label(badge, 12, NeonStyle.NEON_GREEN)
		elif stype == "ai":
			badge.text = "[AI]"
			NeonStyle.apply_label(badge, 12, NeonStyle.TEXT_DIM)
		svb.add_child(badge)

		if LanNetwork.is_hosting and stype == "ai" and i > 0:
			var rbtn := NeonStyle.make_button(I18n.t("lan_rem_ai"), NeonStyle.NEON_CRIMSON, Vector2(90, 22), 12)
			rbtn.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
			var cap_idx := i
			rbtn.pressed.connect(func():
				SfxManager.play("hover")
				LanNetwork.host_remove_ai(cap_idx)
			)
			svb.add_child(rbtn)

	var cur_base_id := CharacterRegistry.split_spec(Settings.player_character_id)[0]
	for cid in _wait_char_btns.keys():
		var p := CharacterRegistry.resolve_character(cid, Settings.get_character_skin(cid))
		var col := p.accent_color if (p != null and cid == cur_base_id) else Color("#3a4966")
		NeonStyle.apply_button_style(_wait_char_btns[cid], col, 12)
	var sel_prof := CharacterRegistry.resolve_character(cur_base_id, Settings.get_character_skin(cur_base_id))
	if _wait_skin_btn != null:
		if sel_prof != null and sel_prof.has_skins():
			_wait_skin_btn.visible = true
			_wait_skin_btn.text = "%s: %s" % [I18n.t("char_skin_lbl"), sel_prof.get_skin_display_name()]
			NeonStyle.apply_button_style(_wait_skin_btn, sel_prof.accent_color, 12)
		else:
			_wait_skin_btn.visible = false

	var has_empty := false
	for sd in seats:
		if str(sd.get("type", "")) == "empty":
			has_empty = true
			break
	_wait_add_ai_btn.visible = LanNetwork.is_hosting and has_empty
	_wait_start_btn.visible = LanNetwork.is_hosting

func _save_nickname() -> void:
	Settings.player_nickname = _nick_input.text.strip_edges()
	Settings.save_settings()

func _on_create_room_pressed() -> void:
	SfxManager.play("clack")
	_save_nickname()
	LanNetwork.host_room({
		"room_name": _room_name_input.text,
		"nick": _nick_input.text,
		"char_id": Settings.get_character_spec(),
		"mode": _create_mode,
		"ai_difficulty": _create_diff,
		"aka_dora": _create_aka,
		"kuitan": _create_kuitan,
		"prefill_ai": _create_prefill_ai,
	})

func _on_direct_connect_pressed() -> void:
	SfxManager.play("clack")
	_save_nickname()
	var target := _ip_input.text.strip_edges()
	if target == "":
		target = "127.0.0.1:%d" % LanNetwork.DEFAULT_GAME_PORT
	LanNetwork.join_room(target, LanNetwork.DEFAULT_GAME_PORT, _nick_input.text, Settings.get_character_spec())

func _on_join_by_code_pressed() -> void:
	SfxManager.play("clack")
	var code := _code_input.text.strip_edges()
	var found := LanNetwork.find_room_by_code(code)
	if found.is_empty():
		_on_status_message(I18n.t("lan_err_code"), true)
		return
	_save_nickname()
	LanNetwork.join_room(str(found.get("ip", "127.0.0.1")), int(found.get("port", LanNetwork.DEFAULT_GAME_PORT)), _nick_input.text, Settings.get_character_spec())

func _on_room_state_changed(state: Dictionary) -> void:
	if LanNetwork.in_room:
		_refresh_waiting_room(state)

func _on_joined_room() -> void:
	_err_lbl.text = I18n.t("lan_connect_ip_hint")
	NeonStyle.apply_label(_err_lbl, 12, NeonStyle.TEXT_DIM)
	_refresh_view_mode()

func _on_left_room() -> void:
	LanNetwork.start_discovery_listener()
	_refresh_view_mode()

func _on_status_message(msg: String, is_error: bool) -> void:
	_err_lbl.text = msg
	NeonStyle.apply_label(_err_lbl, 12, NeonStyle.NEON_CRIMSON if is_error else NeonStyle.NEON_GREEN)

func _on_match_starting() -> void:
	SceneTransition.transition_to("res://src/scenes/table_scene.tscn", NeonStyle.NEON_CYAN)
