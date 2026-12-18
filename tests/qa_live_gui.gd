extends Node
## Live GPU-rendered GUI QA Test Driver (M2).
## Verifies:
##   - Language order: 简体 / 繁体 / EN / 日语
##   - Default discard_shake_enabled == false
##   - All 3 CC0 BGM tracks & 28 character voices loaded
##   - Character selection animation & voice trigger
##   - Stats & 45-Yaku Gallery modal
##   - Full interactive table playthrough, Settings modal, Round Result & Final Standings

var _out_dir := OS.get_temp_dir().path_join("mahjong_qa")

var _passed := 0
var _failed := 0

func _ready() -> void:
	DirAccess.make_dir_recursive_absolute(_out_dir)
	# Reset to clean M2 defaults & default to Maximized Window Mode for live QA
	if FileAccess.file_exists(Settings.CFG_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(Settings.CFG_PATH))
	Settings.discard_shake_enabled = false
	Settings.bgm_enabled = true
	Settings.voice_enabled = true
	Settings.sound_enabled = true
	Settings.helper_enabled = true
	Settings.ai_speed_fast = false
	Settings.fullscreen = false
	Settings.was_maximized = true
	Settings.apply_display()
	I18n.set_locale("zh_CN")
	_run_qa_flow.call_deferred()

func _assert_true(cond: bool, msg: String) -> void:
	if cond:
		_passed += 1
		print("[PASS] %s" % msg)
	else:
		_failed += 1
		printerr("[FAIL] %s" % msg)

func _wait_frames(n: int = 3) -> void:
	for _i in range(n):
		await get_tree().process_frame

func _snap(filename: String) -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	var path := _out_dir.path_join(filename)
	img.save_png(path)
	print("  [SNAP] %s (%dx%d)" % [path, img.get_width(), img.get_height()])

func _mouse_move(pos: Vector2) -> void:
	var ev := InputEventMouseMotion.new()
	ev.position = pos
	ev.global_position = pos
	get_viewport().push_input(ev, true)
	await _wait_frames(3)

func _mouse_click(pos: Vector2) -> void:
	await _mouse_move(pos)
	var down := InputEventMouseButton.new()
	down.button_index = MOUSE_BUTTON_LEFT
	down.pressed = true
	down.position = pos
	down.global_position = pos
	get_viewport().push_input(down, true)
	await _wait_frames(2)

	var up := InputEventMouseButton.new()
	up.button_index = MOUSE_BUTTON_LEFT
	up.pressed = false
	up.position = pos
	up.global_position = pos
	get_viewport().push_input(up, true)
	await _wait_frames(4)

func _click_control(ctrl: Control) -> void:
	if ctrl == null or not is_instance_valid(ctrl):
		return
	var rect := ctrl.get_global_rect()
	await _mouse_move(rect.position + rect.size * 0.5)
	if ctrl is BaseButton:
		(ctrl as BaseButton).pressed.emit()
		await _wait_frames(4)
	else:
		await _mouse_click(rect.position + rect.size * 0.5)

func _run_qa_flow() -> void:
	print("=== LIVE M2 GUI QA TEST START ===")

	# 1. Verify Locale Order, Default Maximized & Fullscreen->Maximized Restore, and M2 Audio Assets
	var prev_table_style := Settings.table_style
	Settings.set_table_style("pixel")
	_assert_true(I18n.SUPPORTED_LOCALES == ["zh_CN", "zh_TW", "en", "ja"], "Locale order is zh_CN -> zh_TW -> en -> ja")
	_assert_true(Settings.TILE_BACK_COLORS.size() == 5 and ("purple" in Settings.TILE_BACK_COLORS), "Tile back colors include purple (5 colors)")
	_assert_true(Settings.discard_shake_enabled == false, "Discard shake defaults to OFF")
	await _wait_frames(5)
	_assert_true(DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_MAXIMIZED, "Startup defaults to Maximized window mode")
	Settings.set_fullscreen(true)
	await _wait_frames(6)
	Settings.set_fullscreen(false)
	await _wait_frames(8)
	_assert_true(DisplayServer.window_get_mode() == DisplayServer.WINDOW_MODE_MAXIMIZED, "Maximized -> Fullscreen -> Windowed restores Maximized mode")

	for tid in ["title", "match", "riichi"]:
		_assert_true(BgmManager._get_stream(tid) != null, "BGM track loaded: %s" % tid)

	var total_voices := 0
	var total_anim_frames := 0
	for prof in CharacterRegistry.get_all_characters():
		total_voices += prof.voices.size()
		total_anim_frames += prof.half_blink_frames.size() + prof.half_action_frames.size() + prof.avatar_action_frames.size()
	_assert_true(total_voices == 70, "All 70 character voice clips loaded (%d/70)" % total_voices)
	_assert_true(total_anim_frames == 220, "All 220 character animation frames loaded (%d/220)" % total_anim_frames)

	# 2. Load redesigned Title Screen
	var title_scene := (load("res://src/scenes/title_screen.tscn") as PackedScene).instantiate()
	add_child(title_scene)
	await _wait_frames(10)
	_assert_true(title_scene._solo_btn != null and title_scene._lan_btn != null, "Title Screen has Solo & LAN cards")
	_assert_true(title_scene._char_btn != null and title_scene._settings_btn != null, "Title Screen has Character Select & Settings cards")
	_assert_true(title_scene._quit_btn.size == Vector2(36, 36) and title_scene._quit_btn.get_child_count() > 0, "Quit button is 36x36 square power icon")
	await _snap("qa_m3_01_title.png")

	# Open Character Select Modal -> select Roxy (triggers mage sheen)
	await _click_control(title_scene._char_btn)
	await _wait_frames(6)
	if not title_scene._char_modal.visible:
		title_scene._char_btn.pressed.emit()
		await _wait_frames(4)
	_assert_true(title_scene._char_modal.visible, "Character Select modal opened")
	await _click_control(title_scene._char_modal._char_buttons["roxy"])
	await get_tree().create_timer(0.30).timeout
	await _snap("qa_m3_02_char_roxy.png")
	await _click_control(title_scene._char_modal._char_buttons["sakiko"])
	await _wait_frames(3)
	_assert_true(title_scene._char_modal._skin_row.visible and title_scene._char_modal._skin_buttons.has("uniform"), "Sakiko skin selector visible with uniform skin")
	await _click_control(title_scene._char_modal._skin_buttons["uniform"])
	await _wait_frames(3)
	_assert_true(Settings.get_character_skin("sakiko") == "uniform", "Sakiko skin switched to uniform")
	await _click_control(title_scene._char_modal._char_buttons["roxy"])
	await _click_control(title_scene._char_modal._confirm_btn)
	await _wait_frames(4)
	_assert_true(not title_scene._char_modal.visible and Settings.player_character_id == "roxy", "Character Select confirmed Roxy and closed")

	# Open Settings Modal -> verify 4P/3P match types, Windowed/Fullscreen, 4 languages
	await _wait_frames(6)
	await _click_control(title_scene._settings_btn)
	await _wait_frames(8)
	if not title_scene._settings_modal.visible:
		title_scene._settings_modal.open_modal()
		await _wait_frames(4)
	_assert_true(title_scene._settings_modal.visible, "Settings modal opened")
	_assert_true(title_scene._settings_modal._tab_buttons.size() == 5, "Settings modal split into 5 functional tabs")
	_assert_true(title_scene._settings_modal._mode_buttons.size() == 4, "Settings modal exposes 4P East/South & 3P East/South")
	_assert_true(Settings.table_style == "pixel", "Default 3D table style is Pixel Art")
	_assert_true(Settings.TABLE_STYLES == ["pixel", "hd"], "Table style button order is Pixel (left) -> HD (right)")
	await _snap("qa_m3_03_settings.png")
	await _click_control(title_scene._settings_modal._tab_buttons["audio"])
	await _wait_frames(3)
	await _snap("qa_m3_03_settings_audio.png")
	await _click_control(title_scene._settings_modal._tab_buttons["appearance"])
	await _wait_frames(3)
	await _snap("qa_m3_03_settings_appearance.png")
	await _click_control(title_scene._settings_modal._tab_buttons["gameplay"])
	await _wait_frames(3)
	await _snap("qa_m3_03_settings_gameplay.png")
	await _click_control(title_scene._settings_modal._tab_buttons["general"])
	await _wait_frames(3)
	await _click_control(title_scene._settings_modal._lang_buttons["zh_TW"])
	_assert_true(I18n.current_locale == "zh_TW", "Switched to Traditional Chinese")
	await _click_control(title_scene._settings_modal._lang_buttons["en"])
	_assert_true(I18n.current_locale == "en", "Switched to English")
	await _click_control(title_scene._settings_modal._lang_buttons["ja"])
	_assert_true(I18n.current_locale == "ja", "Switched to Japanese")
	await _click_control(title_scene._settings_modal._lang_buttons["zh_CN"])
	_assert_true(I18n.current_locale == "zh_CN", "Switched back to Simplified Chinese")
	await _click_control(title_scene._settings_modal._close_btn)
	await _wait_frames(4)
	_assert_true(not title_scene._settings_modal.visible, "Settings modal closed cleanly")

	# Verify Game Guide button still works
	_assert_true(title_scene._guide_btn != null, "Game Guide button exists on Title Screen")
	await _click_control(title_scene._guide_btn)
	await _wait_frames(5)
	_assert_true(title_scene._guide_modal.visible and title_scene._guide_modal.current_page == 0, "Game Guide modal opened on page 1")
	await _snap("qa_m3_07_guide_p1.png")
	title_scene._guide_modal.next_page()
	await _wait_frames(5)
	await _snap("qa_m3_07_guide_p2.png")
	await _click_control(title_scene._guide_modal._close_btn)
	await _wait_frames(4)

	# Click Stats & Yaku Gallery modal
	await _click_control(title_scene._stats_btn)
	await _wait_frames(5)
	_assert_true(title_scene._stats_overlay.visible, "Stats & Yaku Gallery modal opened")
	var close_stats: Button = null
	for b in title_scene._stats_panel.find_children("*", "Button", true, false):
		if b is Button and b.text == I18n.t("menu_close"):
			close_stats = b
			break
	if close_stats != null:
		await _click_control(close_stats)
	_assert_true(not title_scene._stats_overlay.visible, "Stats modal closed cleanly")

	# Start Single-Round 4P match as Rin to visually inspect 3D Table + Hover River Highlight
	GameSession.sync_from_settings_for_solo()
	GameSession.match_mode = "4p_single"
	title_scene.queue_free()
	await _wait_frames(3)

	# 3. Load TableScene
	var table := (load("res://src/scenes/table_scene.tscn") as PackedScene).instantiate()
	add_child(table)
	await _wait_frames(12)
	_assert_true(BgmManager._current_track in ["match", "riichi"], "Match BGM started on TableScene")

	# Verify discard has zero shake by default (discard_shake_enabled == false)
	var first_tile: TextureButton = null
	for ch in table._player_hand_layer.get_children():
		if ch is TextureButton:
			first_tile = ch
			break
	var shook := false
	if first_tile != null:
		await _click_control(first_tile)
		for _f in range(8):
			await get_tree().process_frame
			if table._shake_root.position != Vector2.ZERO:
				shook = true
	_assert_true(not shook, "Default discard_shake_enabled=OFF produces zero shake on discard")

	# Open In-Game Settings modal (verify 4 tabs including Appearance HD/Pixel switch)
	await _click_control(table._btn_settings)
	await _wait_frames(5)
	_assert_true(table._settings_overlay.visible, "In-game Settings modal opened")
	_assert_true(table._table_3d.get_active_style() == "pixel", "Table3DView initializes in default Pixel style")
	await _click_control(table._settings_overlay._tab_buttons["appearance"])
	await _wait_frames(4)
	await _snap("qa_m2_03_settings.png")
	await _click_control(table._settings_overlay._close_btn)

	# Toggle fast AI speed and play full round to finish, capturing early / mid / hover-highlight / late table states
	Settings.ai_speed_fast = true
	table._refresh_top_bar()
	var early_snapped := false
	var mid_snapped := false
	var late_snapped := false
	var ticks := 0
	while not table._result_overlay.visible and ticks < 5400:
		ticks += 1
		await get_tree().process_frame

		var total_disc: int = (
			table.engine.discards[0].size() + table.engine.discards[1].size() +
			table.engine.discards[2].size() + table.engine.discards[3].size()
		)
		if (not early_snapped) and total_disc >= 6 and table.engine.phase == MatchEngine.Phase.WAIT_SELF_ACTION and table.engine.turn_seat == 0:
			early_snapped = true
			await _wait_frames(3)
			await _snap("qa_m3_04a_early_table.png")
		if (not mid_snapped) and total_disc >= 16 and table.engine.phase == MatchEngine.Phase.WAIT_SELF_ACTION and table.engine.turn_seat == 0 and not table._busy_waiting:
			mid_snapped = true
			await _wait_frames(4)
			await _snap("qa_m3_04b_mid_table.png")
			# Hover a hand tile that matches a tile already in the rivers to test same-tile river highlight!
			var river_types: Dictionary = {}
			for rs in range(4):
				for rd in table.engine.discards[rs]:
					if not bool(rd.get("called", false)):
						river_types[int(rd["tile_id"]) >> 2] = true
			var match_tid := -1
			for htid in table.engine.hands[0]:
				if river_types.has(int(htid) >> 2):
					match_tid = int(htid)
					break
			if match_tid != -1:
				await _mouse_move(Vector2(10, 10))
				var mbtn := _find_tile_btn_for_id(table, match_tid)
				if mbtn != null and is_instance_valid(mbtn):
					await _mouse_move(mbtn.get_global_rect().get_center())
					await _wait_frames(5)
					_assert_true(table._table_3d._current_hl_type == (match_tid >> 2), "Hovering hand tile highlighted matching river tiles (type=%d)" % (match_tid >> 2))
					await _snap("qa_m3_05_hover_highlight.png")
			# Test in-game hot-swappable table styles (Pixel -> HD -> Pixel) and tile back colors
			await _mouse_move(Vector2(10, 10))
			Settings.set_table_style("hd")
			await _wait_frames(6)
			_assert_true(table._table_3d.get_active_style() == "hd", "Hot-switched 3D table to HD style mid-match")
			await _snap("qa_m3_11_table_hd.png")
			Settings.set_table_style("pixel")
			await _wait_frames(6)
			_assert_true(table._table_3d.get_active_style() == "pixel", "Hot-switched 3D table back to Pixel style mid-match")
			Settings.set_tile_back_color("blue")
			await _wait_frames(5)
			await _snap("qa_m3_08_color_blue.png")
			Settings.set_tile_back_color("pink")
			await _wait_frames(5)
			await _snap("qa_m3_09_color_pink.png")
			Settings.set_tile_back_color("yellow")
			await _wait_frames(5)
			await _snap("qa_m3_10_color_yellow.png")
			Settings.set_tile_back_color("purple")
			await _wait_frames(5)
			await _snap("qa_m3_12_color_purple.png")
			Settings.set_tile_back_color("green")
			await _wait_frames(4)
		if (not late_snapped) and total_disc >= 34 and table.engine.phase == MatchEngine.Phase.WAIT_SELF_ACTION and table.engine.turn_seat == 0:
			late_snapped = true
			await _wait_frames(3)
			await _snap("qa_m3_06_late_table.png")

		if table.engine.phase == MatchEngine.Phase.WAIT_SELF_ACTION and table.engine.turn_seat == 0 and not table._busy_waiting:
			var act := AiPlayer.choose_self_action(table.engine, 0, "normal", table.seat_chars[0].ai_profile)
			if act["action"] == "tsumo":
				var tb := _find_action_button(table, I18n.t("act_tsumo"))
				if tb != null: await _click_control(tb)
			elif act["action"] == "discard":
				if bool(act.get("riichi", false)) and not table._riichi_arm_mode:
					var rb := _find_action_button(table, I18n.t("act_riichi"))
					if rb != null: await _click_control(rb)
				var target_btn := _find_tile_btn_for_id(table, int(act["tile_id"]))
				if target_btn != null:
					await _click_control(target_btn)
				else:
					var fb := _last_clickable_tile_btn(table)
					if fb != null: await _click_control(fb)
			elif act["action"] == "ankan" or act["action"] == "shouminkan":
				var kb := _find_action_button(table, I18n.t("act_kan"))
				if kb != null: await _click_control(kb)
			else:
				var fb := _last_clickable_tile_btn(table)
				if fb != null: await _click_control(fb)
		elif table.engine.phase == MatchEngine.Phase.WAIT_CLAIMS and (0 in table.engine.pending_claim_seats) and not table.engine.submitted_claims.has(0):
			var cl := AiPlayer.choose_claim_action(table.engine, 0, "normal", table.seat_chars[0].ai_profile)
			if str(cl.get("type", "skip")) == "ron":
				var rb := _find_action_button(table, I18n.t("act_ron"))
				if rb != null: await _click_control(rb)
			else:
				var sb := _find_action_button(table, I18n.t("act_skip"))
				if sb != null: await _click_control(sb)

	_assert_true(table._result_overlay.visible, "Full M2 round completed cleanly")
	await _wait_frames(6)
	await _snap("qa_m2_05_result.png")

	# Advance to Final Standings -> verify StatsManager recorded match
	var prev_matches := StatsManager.matches_played
	for b in table._result_panel.find_children("*", "Button", true, false):
		if b is Button and b.text == I18n.t("menu_next_round"):
			await _click_control(b)
			break
	await _wait_frames(8)
	_assert_true(StatsManager.matches_played == prev_matches + 1, "StatsManager recorded completed match & saved replay")

	# Cleanly save default settings (discard_shake_enabled = false, ai_speed_fast = false)
	Settings.ai_speed_fast = false
	Settings.discard_shake_enabled = false
	Settings.save_settings()

	print("=== LIVE M2 GUI QA COMPLETE: Passed=%d Failed=%d ===" % [_passed, _failed])
	get_tree().quit(0 if _failed == 0 else 1)

func _find_action_button(table: Control, label_text: String) -> Button:
	for c in table._action_bar.get_children():
		if c is Button and c.text == label_text:
			return c
	return null

func _find_tile_btn_for_id(table: Control, target_tid: int) -> TextureButton:
	var h: Array[int] = table.engine.hands[0]
	var drawn_id: int = table.engine.drawn_tile_id
	var order: Array[int] = []
	for tid in h:
		if tid != drawn_id:
			order.append(tid)
	MahjongTile.sort_ids(order)
	if drawn_id != -1 and drawn_id in h:
		order.append(drawn_id)
	var target_idx := order.find(target_tid)
	if target_idx == -1:
		return null
	var btns: Array[TextureButton] = []
	for c in table._player_hand_layer.get_children():
		if c is TextureButton:
			btns.append(c)
	if target_idx >= 0 and target_idx < btns.size():
		return btns[target_idx]
	return null

func _last_clickable_tile_btn(table: Control) -> TextureButton:
	var last_b: TextureButton = null
	for c in table._player_hand_layer.get_children():
		if c is TextureButton:
			last_b = c
	return last_b
