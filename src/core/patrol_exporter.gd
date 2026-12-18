class_name PatrolExporter
extends RefCounted
## 牌谱导出工具：把 user://patrols 下按天分散的 JSONL 合并成一个可备份 / 可训练的单文件 JSONL。
## 跨平台：桌面优先存到“文档/ShanxiMahjongPatrols”，安卓/鸿蒙优先尝试“下载”目录，
## 若系统限制写入则自动回退到应用沙盒 user://exports，并在返回结果里给出真实绝对路径。

const EXPORT_DIR_NAME := "ShanxiMahjongPatrols"
const SOURCE_DIR := "user://patrols"

static func source_dir_abs() -> String:
	return ProjectSettings.globalize_path(SOURCE_DIR)

static func _list_jsonl(dir_abs: String) -> Array[String]:
	var out: Array[String] = []
	if not DirAccess.dir_exists_absolute(dir_abs):
		return out
	var d := DirAccess.open(dir_abs)
	if d == null:
		return out
	for fn in d.get_files():
		if fn.ends_with(".jsonl"):
			out.append(dir_abs.path_join(fn))
	out.sort()
	return out

static func collect_stats(dir_path: String = "") -> Dictionary:
	var src := dir_path
	if src == "":
		src = source_dir_abs()
	elif src.begins_with("user://") or src.begins_with("res://"):
		src = ProjectSettings.globalize_path(src)
	var files := _list_jsonl(src)
	var hands := 0
	var bytes := 0
	for fp in files:
		var f := FileAccess.open(fp, FileAccess.READ)
		if f == null:
			continue
		bytes += f.get_length()
		while not f.eof_reached():
			var line := f.get_line().strip_edges()
			if line != "":
				hands += 1
		f.close()
	return {"dir": src, "files": files.size(), "hands": hands, "bytes": bytes}

static func timestamp_name() -> String:
	var d := Time.get_datetime_dict_from_system()
	return "koudian_patrols_%04d%02d%02d_%02d%02d%02d.jsonl" % [
		int(d.get("year", 0)), int(d.get("month", 0)), int(d.get("day", 0)),
		int(d.get("hour", 0)), int(d.get("minute", 0)), int(d.get("second", 0)),
	]

static func _is_mobile_platform() -> bool:
	var osn := OS.get_name().to_lower()
	if osn in ["android", "ios", "openharmony", "harmonyos", "ohos"]:
		return true
	return OS.has_feature("android") or OS.has_feature("ios") or OS.has_feature("openharmony") or OS.has_feature("ohos") or OS.has_feature("mobile")

## 默认导出目录候选（按优先级）：每个候选是“目录”，真正的文件名由调用方拼接。
static func default_export_dirs() -> Array[String]:
	var out: Array[String] = []
	if _is_mobile_platform():
		var dl := OS.get_system_dir(OS.SYSTEM_DIR_DOWNLOADS)
		if dl != "":
			out.append(dl.path_join(EXPORT_DIR_NAME))
	else:
		var docs := OS.get_system_dir(OS.SYSTEM_DIR_DOCUMENTS)
		if docs != "":
			out.append(docs.path_join(EXPORT_DIR_NAME))
		var dl2 := OS.get_system_dir(OS.SYSTEM_DIR_DOWNLOADS)
		if dl2 != "":
			out.append(dl2.path_join(EXPORT_DIR_NAME))
	# 最终兜底：应用沙盒内的 exports 目录（任何平台都可写）
	out.append(ProjectSettings.globalize_path("user://exports"))
	# 去重并保持顺序
	var uniq: Array[String] = []
	for p in out:
		if p != "" and not (p in uniq):
			uniq.append(p)
	return uniq

## 导出全部牌谱。
## target_path 为空：自动选默认目录（桌面文档目录 / 移动端下载目录 / user://exports 兜底）。
## target_path 非空：导出到指定文件路径（不存在会自动创建父目录）。
static func export_all(target_path: String = "", dir_path: String = "") -> Dictionary:
	var src := dir_path
	if src == "":
		src = source_dir_abs()
	elif src.begins_with("user://") or src.begins_with("res://"):
		src = ProjectSettings.globalize_path(src)
	var files := _list_jsonl(src)
	if files.is_empty():
		return {"ok": false, "error": "no_patrols", "hands": 0, "files": 0, "bytes": 0, "skipped": 0, "path": ""}

	var lines: Array[String] = []
	var skipped := 0
	for fp in files:
		var f := FileAccess.open(fp, FileAccess.READ)
		if f == null:
			continue
		while not f.eof_reached():
			var line := f.get_line().strip_edges()
			if line == "":
				continue
			var parsed = JSON.parse_string(line)
			if typeof(parsed) != TYPE_DICTIONARY:
				skipped += 1
				continue
			lines.append(line)
		f.close()
	if lines.is_empty():
		return {"ok": false, "error": "no_records", "hands": 0, "files": files.size(), "bytes": 0, "skipped": skipped, "path": ""}

	var payload := "\n".join(lines) + "\n"
	var payload_bytes := payload.to_utf8_buffer().size()

	var candidates: Array[String] = []
	if target_path != "":
		var tp := target_path
		if tp.begins_with("user://") or tp.begins_with("res://"):
			tp = ProjectSettings.globalize_path(tp)
		candidates.append(tp)
	else:
		var fname := timestamp_name()
		for d in default_export_dirs():
			candidates.append(d.path_join(fname))

	var last_err := "export_failed"
	var chosen := ""
	for cand in candidates:
		var parent := cand.get_base_dir()
		if parent != "" and not DirAccess.dir_exists_absolute(parent):
			var mk := DirAccess.make_dir_recursive_absolute(parent)
			if mk != OK:
				last_err = "cannot_create_dir"
				continue
		var wf := FileAccess.open(cand, FileAccess.WRITE)
		if wf == null:
			last_err = "cannot_write"
			continue
		wf.store_string(payload)
		wf.flush()
		wf.close()
		if not FileAccess.file_exists(cand):
			last_err = "write_failed"
			continue
		chosen = cand
		break

	if chosen == "":
		return {"ok": false, "error": last_err, "hands": lines.size(), "files": files.size(), "bytes": payload_bytes, "skipped": skipped, "path": ""}
	var sandbox_root := ProjectSettings.globalize_path("user://")
	return {
		"ok": true,
		"path": chosen,
		"hands": lines.size(),
		"files": files.size(),
		"bytes": payload_bytes,
		"skipped": skipped,
		"fallback": chosen.begins_with(sandbox_root),
	}

## 尝试用系统文件管理器打开文件所在目录（桌面可用；移动端可能不可用，返回 false）。
static func reveal_path(path: String) -> bool:
	if path == "":
		return false
	var p := path
	if p.begins_with("user://") or p.begins_with("res://"):
		p = ProjectSettings.globalize_path(p)
	if not DirAccess.dir_exists_absolute(p):
		p = p.get_base_dir()
	if not DirAccess.dir_exists_absolute(p):
		return false
	return OS.shell_open(p) == OK