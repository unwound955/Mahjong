class_name PatrolExporter
extends RefCounted
## 牌谱导出工具：把 user://patrols 下按天分散的 JSONL 合并成一个可备份 / 可训练的单文件 JSONL。
## - 移动端（Android）：调用系统文件选择器（SAF），由用户指定保存位置；返回的是 content:// URI，
##   可直接交给 FileAccess 写入，不需要 adb / 调试工具抓文件。
## - 移动端（HarmonyOS）：Godot OHOS 版没有原生文件对话框，交给随包 ArkTS 宿主桥接
##   （bridge_prepare / bridge_poll），由系统 DocumentViewPicker 选文件夹并写文件。
## - 桌面端：默认存到“文档/ShanxiMahjongPatrols”，也可通过“另存为”自行选路径。
## - 系统选择器不可用时，回退到应用沙盒 user://exports 并在结果里给出真实路径。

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
	var src := _resolve_source(dir_path)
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

## 当前平台是否支持系统“另存为”对话框（Android 走 SAF，桌面走原生对话框）。
static func supports_save_picker() -> bool:
	return DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE)

# ---------- 鸿蒙（OpenHarmony）宿主导出桥 ----------
# OHOS 版 Godot 的 DisplayServer 没有原生文件对话框，但随 HAP 一起打包的 ArkTS 宿主
# （port/harmonyos/.../runtime/PatrolExportBridge.ets）可以用系统 DocumentViewPicker
# 让用户自己选文件夹。GDScript 与 ArkTS 之间通过 user:// 下的几个小文件握手：
#   1. 游戏写 payload.jsonl，再原子写入 request.json（{id, name, payload}）
#   2. 宿主每 300ms 轮询，发现 request.json 后立即删掉它并拉起系统“保存到…”界面
#   3. 用户选好目录后宿主把 payload 写到所选 URI，写 result.json（{id, status, uri}）
#   4. 游戏在 _process 里轮询 result.json：ok / cancel / error
# 若 2.5 秒内 request.json 仍未被宿主取走（旧宿主或非鸿蒙平台），调用方退回沙盒导出。
const BRIDGE_DIR_NAME := "patrols_bridge"
const BRIDGE_REQUEST_FILE := "request.json"
const BRIDGE_RESULT_FILE := "result.json"
const BRIDGE_PAYLOAD_FILE := "payload.jsonl"
const BRIDGE_PICK_TIMEOUT_MSEC := 2500

static func is_ohos() -> bool:
	var osn := OS.get_name().to_lower()
	if osn in ["openharmony", "harmonyos", "ohos"]:
		return true
	return OS.has_feature("openharmony") or OS.has_feature("ohos") or OS.has_feature("harmonyos")

static func supports_host_export_bridge() -> bool:
	return is_ohos()

static func bridge_dir() -> String:
	return ProjectSettings.globalize_path("user://").path_join(BRIDGE_DIR_NAME)

static func bridge_request_pending(bridge_dir_abs: String) -> bool:
	return bridge_dir_abs != "" and FileAccess.file_exists(bridge_dir_abs.path_join(BRIDGE_REQUEST_FILE))

## 生成合并牌谱并写入桥接请求；返回 {ok, id, name, hands, files, bytes, skipped, dir}。
## bridge_dir_abs 仅测试时传入，运行时留空即 user://patrols_bridge。
static func bridge_prepare(suggested_name: String, dir_path: String = "", bridge_dir_abs: String = "") -> Dictionary:
	var built := build_payload(dir_path)
	if not bool(built.get("ok", false)):
		return {"ok": false, "error": str(built.get("error", "no_patrols"))}
	var bdir := bridge_dir_abs if bridge_dir_abs != "" else bridge_dir()
	if not DirAccess.dir_exists_absolute(bdir):
		DirAccess.make_dir_recursive_absolute(bdir)
		if not DirAccess.dir_exists_absolute(bdir):
			return {"ok": false, "error": "cannot_create_dir"}
	# 清掉可能残留的上一次请求 / 结果，避免旧结果被当成本次导出
	for fn in [BRIDGE_REQUEST_FILE, BRIDGE_REQUEST_FILE + ".tmp", BRIDGE_RESULT_FILE, BRIDGE_RESULT_FILE + ".tmp", BRIDGE_PAYLOAD_FILE]:
		var stale := bdir.path_join(fn)
		if FileAccess.file_exists(stale):
			DirAccess.remove_absolute(stale)
	var pf := FileAccess.open(bdir.path_join(BRIDGE_PAYLOAD_FILE), FileAccess.WRITE)
	if pf == null:
		return {"ok": false, "error": "cannot_write"}
	pf.store_string(str(built.get("payload", "")))
	pf.flush()
	pf.close()
	var req_id := "%d_%d" % [Time.get_ticks_msec(), randi() % 100000]
	var req := {"id": req_id, "name": suggested_name, "payload": BRIDGE_PAYLOAD_FILE}
	var tmp_req := bdir.path_join(BRIDGE_REQUEST_FILE + ".tmp")
	var rf := FileAccess.open(tmp_req, FileAccess.WRITE)
	if rf == null:
		return {"ok": false, "error": "cannot_write"}
	rf.store_string(JSON.stringify(req))
	rf.flush()
	rf.close()
	var rn := DirAccess.rename_absolute(tmp_req, bdir.path_join(BRIDGE_REQUEST_FILE))
	if rn != OK:
		return {"ok": false, "error": "cannot_write"}
	var lines: PackedStringArray = built.get("lines", PackedStringArray())
	return {
		"ok": true, "error": "", "id": req_id, "name": suggested_name,
		"hands": lines.size(), "files": int(built.get("files", 0)),
		"bytes": int(built.get("bytes", 0)), "skipped": int(built.get("skipped", 0)),
		"dir": bdir, "path": bdir.path_join(BRIDGE_PAYLOAD_FILE),
	}

## 轮询宿主结果：{"state": "waiting" | "ok" | "cancel" | "error", "uri": String, "message": String}
static func bridge_poll(bridge_dir_abs: String, expected_id: String) -> Dictionary:
	if bridge_dir_abs == "":
		return {"state": "waiting", "uri": "", "message": ""}
	var rp := bridge_dir_abs.path_join(BRIDGE_RESULT_FILE)
	if not FileAccess.file_exists(rp):
		return {"state": "waiting", "uri": "", "message": ""}
	var f := FileAccess.open(rp, FileAccess.READ)
	if f == null:
		return {"state": "waiting", "uri": "", "message": ""}
	var parsed = JSON.parse_string(f.get_as_text())
	f.close()
	if typeof(parsed) != TYPE_DICTIONARY:
		return {"state": "waiting", "uri": "", "message": ""}
	var res: Dictionary = parsed
	if str(res.get("id", "")) != expected_id:
		return {"state": "waiting", "uri": "", "message": ""}
	var st := str(res.get("status", ""))
	if st == "ok":
		var uri := str(res.get("uri", ""))
		if uri == "":
			return {"state": "error", "uri": "", "message": "empty_uri"}
		return {"state": "ok", "uri": uri, "message": str(res.get("message", ""))}
	if st == "cancel":
		return {"state": "cancel", "uri": "", "message": str(res.get("message", ""))}
	return {"state": "error", "uri": "", "message": str(res.get("message", st))}

static func bridge_cleanup(bridge_dir_abs: String) -> void:
	if bridge_dir_abs == "":
		return
	for fn in [BRIDGE_REQUEST_FILE, BRIDGE_REQUEST_FILE + ".tmp", BRIDGE_RESULT_FILE, BRIDGE_RESULT_FILE + ".tmp", BRIDGE_PAYLOAD_FILE]:
		var p := bridge_dir_abs.path_join(fn)
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(p)

## 目标是否已经是系统 URI（content:// 之类），这类路径不能再交给 ProjectSettings.globalize_path。
static func is_uri_path(p: String) -> bool:
	if p == "":
		return false
	return p.begins_with("content://") or p.begins_with("file://") or p.contains("#") or p.begins_with("datashare://")

static func _resolve_dir_abs(p: String) -> String:
	if p == "" or is_uri_path(p):
		return p
	if p.begins_with("user://") or p.begins_with("res://"):
		return ProjectSettings.globalize_path(p)
	return p

static func _resolve_source(dir_path: String) -> String:
	if dir_path == "":
		return source_dir_abs()
	return _resolve_dir_abs(dir_path)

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

## 读取并合并所有牌谱行；不落盘。
static func build_payload(dir_path: String = "") -> Dictionary:
	var src := _resolve_source(dir_path)
	var files := _list_jsonl(src)
	if files.is_empty():
		return {"ok": false, "error": "no_patrols", "lines": PackedStringArray(), "files": 0, "skipped": 0, "bytes": 0, "dir": src}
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
		return {"ok": false, "error": "no_records", "lines": PackedStringArray(), "files": files.size(), "skipped": skipped, "bytes": 0, "dir": src}
	var payload := "\n".join(lines) + "\n"
	return {
		"ok": true, "error": "",
		"lines": PackedStringArray(lines),
		"files": files.size(),
		"skipped": skipped,
		"bytes": payload.to_utf8_buffer().size(),
		"dir": src,
		"payload": payload,
	}

static func _write_payload(payload: String, target: String) -> Dictionary:
	var dest := target
	var is_uri := is_uri_path(dest)
	if not is_uri:
		dest = _resolve_dir_abs(dest)
		var parent := dest.get_base_dir()
		if parent != "" and not DirAccess.dir_exists_absolute(parent):
			var mk := DirAccess.make_dir_recursive_absolute(parent)
			if mk != OK:
				return {"ok": false, "error": "cannot_create_dir"}
	var wf := FileAccess.open(dest, FileAccess.WRITE)
	if wf == null:
		return {"ok": false, "error": "cannot_write"}
	wf.store_string(payload)
	wf.flush()
	wf.close()
	if not is_uri:
		if not FileAccess.file_exists(dest):
			return {"ok": false, "error": "write_failed"}
	return {"ok": true, "error": "", "path": dest, "uri": is_uri}

## 导出全部牌谱。
## target_path 为空：自动选默认目录（桌面文档目录 / 移动端下载目录 / user://exports 兜底）。
## target_path 非空：导出到指定文件路径（本机路径或 Android SAF 返回的 content:// URI）。
static func export_all(target_path: String = "", dir_path: String = "") -> Dictionary:
	var built := build_payload(dir_path)
	if not bool(built.get("ok", false)):
		return {
			"ok": false, "error": str(built.get("error", "no_patrols")),
			"hands": 0, "files": int(built.get("files", 0)), "bytes": 0,
			"skipped": int(built.get("skipped", 0)), "path": "",
		}
	var payload := str(built.get("payload", ""))
	var hands := (built.get("lines", PackedStringArray()) as PackedStringArray).size()

	if target_path != "":
		var res := _write_payload(payload, target_path)
		if not bool(res.get("ok", false)):
			return {
				"ok": false, "error": str(res.get("error", "export_failed")),
				"hands": hands, "files": int(built.get("files", 0)),
				"bytes": int(built.get("bytes", 0)), "skipped": int(built.get("skipped", 0)), "path": "",
			}
		var dest := str(res.get("path", ""))
		var sandbox_root := ProjectSettings.globalize_path("user://")
		return {
			"ok": true, "path": dest, "hands": hands,
			"files": int(built.get("files", 0)), "bytes": int(built.get("bytes", 0)),
			"skipped": int(built.get("skipped", 0)),
			"uri": bool(res.get("uri", false)),
			"fallback": (not bool(res.get("uri", false))) and dest.begins_with(sandbox_root),
		}

	# 未指定路径：按默认目录顺序尝试
	var fname := timestamp_name()
	var last_err := "export_failed"
	var chosen := ""
	for d in default_export_dirs():
		var res2 := _write_payload(payload, d.path_join(fname))
		if bool(res2.get("ok", false)):
			chosen = str(res2.get("path", ""))
			break
		last_err = str(res2.get("error", "export_failed"))
	if chosen == "":
		return {
			"ok": false, "error": last_err, "hands": hands,
			"files": int(built.get("files", 0)), "bytes": int(built.get("bytes", 0)),
			"skipped": int(built.get("skipped", 0)), "path": "",
		}
	var sandbox_root2 := ProjectSettings.globalize_path("user://")
	return {
		"ok": true, "path": chosen, "hands": hands,
		"files": int(built.get("files", 0)), "bytes": int(built.get("bytes", 0)),
		"skipped": int(built.get("skipped", 0)),
		"uri": false,
		"fallback": chosen.begins_with(sandbox_root2),
	}

## 直接写到用户选定的目标（支持本机路径与 SAF URI）。
static func write_to(target: String, dir_path: String = "") -> Dictionary:
	if target == "":
		return {"ok": false, "error": "no_target", "hands": 0, "files": 0, "bytes": 0, "skipped": 0, "path": ""}
	var res := export_all(target, dir_path)
	return res

## 把牌谱写到沙盒导出目录（系统选择器不可用时的兜底），返回文件路径。
static func export_to_sandbox(dir_path: String = "") -> Dictionary:
	var fname := timestamp_name()
	var target := ProjectSettings.globalize_path("user://exports").path_join(fname)
	return export_all(target, dir_path)

## 尝试用系统文件管理器打开文件所在目录（桌面可用；移动端可能不可用，返回 false）。
static func reveal_path(path: String) -> bool:
	if path == "" or is_uri_path(path):
		return false
	var p := path
	if p.begins_with("user://") or p.begins_with("res://"):
		p = ProjectSettings.globalize_path(p)
	if not DirAccess.dir_exists_absolute(p):
		p = p.get_base_dir()
	if not DirAccess.dir_exists_absolute(p):
		return false
	return OS.shell_open(p) == OK