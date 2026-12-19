extends Node

func _ready() -> void:
	await get_tree().process_frame
	var sm := SettingsModal.new()
	add_child(sm)
	sm.open_modal("")
	for i in 6:
		await get_tree().process_frame
	sm.queue_free()
	await get_tree().process_frame
	for p in range(6):
		var gm := GuideModal.new()
		add_child(gm)
		gm.open_guide(p)
		for i in 4:
			await get_tree().process_frame
		gm.queue_free()
		await get_tree().process_frame
	# i18n key check
	var keys := ["game_title","game_subtitle","act_riichi","riichi_badge","res_draw","wait_tsumo_ron","wait_tsumo_only","shansi_hus_fmt","shansi_pts_fmt","shansi_tsumo_double","shansi_bao_pai","shansi_chankan","shansi_gang_bao","shansi_tile_point_fmt","shansi_base_hus_fmt","shansi_tsumo_double_fmt","shansi_row_pattern","shansi_row_point","shansi_row_hus","shansi_row_tsumo","shansi_row_bao","shansi_row_chankan","shansi_row_gangbao","shansi_row_ron","mode_4p_single","mode_4p_east","mode_4p_south","mode_4p_single_full","mode_4p_east_full","mode_4p_south_full","guide_title","patrol_export_pick_btn","patrol_saveas_btn","patrol_pick_title","patrol_pick_waiting","patrol_pick_cancel","patrol_uri_target"]
	var missing := []
	for lang in ["zh_CN", "en", "zh_TW", "ja"]:
		I18n.set_locale(lang)
		for k in keys:
			var v := I18n.t(k)
			if v == k or v == "":
				missing.append(lang + ":" + k)
	print("UI SMOKE OK missing=", missing)
	get_tree().quit(0 if missing.is_empty() else 1)