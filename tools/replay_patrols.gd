extends SceneTree
## 牌谱重放验证 CLI（headless）：
##   godot --headless --path . --script tools/replay_patrols.gd -- user://patrols
## 或指定单个 .jsonl / 目录：
##   godot --headless --path . --script tools/replay_patrols.gd -- C:\path\to\patrols_20261218.jsonl

func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var targets: Array[String] = []
	if args.is_empty():
		targets.append("user://patrols")
	else:
		for a in args:
			targets.append(str(a))
	var files: Array[String] = []
	for t in targets:
		var abs_p := ProjectSettings.globalize_path(t) if t.begins_with("user://") or t.begins_with("res://") else t
		if DirAccess.dir_exists_absolute(abs_p):
			var d := DirAccess.open(abs_p)
			if d != null:
				d.list_dir_begin()
				var fn := d.get_next()
				while fn != "":
					if not d.current_is_dir() and fn.ends_with(".jsonl"):
						files.append(abs_p.path_join(fn))
					fn = d.get_next()
		elif FileAccess.file_exists(abs_p):
			files.append(abs_p)
		else:
			print("[SKIP] not found: %s" % abs_p)
	files.sort()
	var total := 0
	var ok_cnt := 0
	var fail_cnt := 0
	for fp in files:
		var f := FileAccess.open(fp, FileAccess.READ)
		if f == null:
			continue
		var line_no := 0
		while not f.eof_reached():
			var line := f.get_line().strip_edges()
			line_no += 1
			if line == "":
				continue
			total += 1
			var rec = JSON.parse_string(line)
			if typeof(rec) != TYPE_DICTIONARY:
				fail_cnt += 1
				print("[FAIL] %s:%d invalid json" % [fp, line_no])
				continue
			var res := PatrolReplayer.replay(rec)
			if bool(res.get("ok", false)):
				ok_cnt += 1
			else:
				fail_cnt += 1
				print("[FAIL] %s:%d seed=%s err=%s" % [fp, line_no, str(rec.get("seed", "")), str(res.get("error", ""))])
		f.close()
	print("Patrol replay check: total=%d ok=%d fail=%d files=%d" % [total, ok_cnt, fail_cnt, files.size()])
	quit(0 if fail_cnt == 0 and total > 0 else 1)