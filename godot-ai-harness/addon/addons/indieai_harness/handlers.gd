@tool
extends RefCounted
class_name HarnessHandlers

## Main-thread method dispatch. Returning null means deferred completion via callback.

const GameLogScript = preload("res://addons/indieai_harness/game_log.gd")


static func _ok(req_id: String, result: Variant) -> Dictionary:
	return {
		"id": req_id,
		"ok": true,
		"error": "",
		"resultJson": JSON.stringify(result if result != null else {}),
	}


static func _err(req_id: String, message: String) -> Dictionary:
	return {
		"id": req_id,
		"ok": false,
		"error": message,
		"resultJson": "{}",
	}


static func _params(request: Dictionary) -> Dictionary:
	var raw = request.get("paramsJson", "{}")
	if typeof(raw) != TYPE_STRING:
		return {}
	var parsed = JSON.parse_string(raw)
	return parsed if typeof(parsed) == TYPE_DICTIONARY else {}


static func dispatch(
	request: Dictionary,
	bridge: Node,
	plugin: EditorPlugin,
	console: HarnessConsoleBuffer,
	_complete_deferred: Callable = Callable(),
) -> Variant:
	var req_id := str(request.get("id", ""))
	var method := str(request.get("method", "")).strip_edges()
	var params := _params(request)

	match method:
		"status":
			return _ok(req_id, status(bridge, plugin))
		"console", "log", "console_log":
			var sev := str(params.get("severity", "Warning"))
			var since := float(params.get("since", 0))
			return _ok(req_id, {"entries": log_entries(console, sev, since)})
		"refresh":
			return _ok(req_id, refresh(plugin, console))
		"scene_dump":
			return _ok(req_id, await scene_dump(plugin))
		"list_scenarios":
			return _ok(req_id, list_scenarios())
		"input":
			return _ok(req_id, await queue_input(plugin, params))
		"compare_baseline":
			return _ok(req_id, compare_baseline(params))
		"capture", "run_scenario":
			# Handled asynchronously by bridge._run_deferred (needs Node await context).
			return _err(req_id, "Deferred method must be handled by bridge")
		"stop_play":
			var was_playing := false
			if plugin:
				was_playing = plugin.get_editor_interface().is_playing_scene()
				if was_playing:
					plugin.get_editor_interface().stop_playing_scene()
			return _ok(req_id, {"stopped": was_playing, "wasPlaying": was_playing})
		"list_assets":
			return _ok(req_id, HarnessAssets.list_project_assets(params))
		"place_asset":
			return _ok(req_id, HarnessAssets.place_asset(plugin, params))
		"set_node_props":
			return _ok(req_id, HarnessAssets.set_node_props(plugin, params))
		"measure":
			return _ok(req_id, await measure(plugin, params))
		"look_at":
			return _ok(req_id, await look_at(plugin, params))
		"set_pose":
			return _ok(req_id, await set_pose(plugin, params))
		"memory_get":
			return _ok(req_id, memory_get(params))
		"memory_set":
			return _ok(req_id, memory_set(params))
		"anim_dump":
			if plugin and plugin.get_editor_interface().is_playing_scene():
				var proxied_dump : Dictionary = await _proxy_runtime("anim_dump", params)
				if proxied_dump.get("ok", false):
					return _ok(req_id, proxied_dump.get("result", {}))
			return _ok(req_id, HarnessAnim.dump(plugin, params))
		"anim_play":
			if plugin and plugin.get_editor_interface().is_playing_scene():
				var proxied_play : Dictionary = await _proxy_runtime("anim_play", params)
				if proxied_play.get("ok", false):
					return _ok(req_id, proxied_play.get("result", {}))
			return _ok(req_id, HarnessAnim.play(plugin, params))
		_:
			return _err(req_id, "Unknown method '%s'" % method)


## Editor and game log entries, oldest first.
static func log_entries(console: HarnessConsoleBuffer, severity: String, since: float) -> Array:
	var entries: Array = console.snapshot(severity, since) if console else []
	entries.append_array(GameLogScript.read(severity, since))
	entries.sort_custom(func(a, b): return float(a.get("timestamp", 0)) < float(b.get("timestamp", 0)))
	return entries


static func status(bridge: Node, plugin: EditorPlugin) -> Dictionary:
	var playing := false
	var scene := ""
	var version := Engine.get_version_info()
	var ver_str := "%s.%s.%s" % [version.get("major", 4), version.get("minor", 0), version.get("patch", 0)]
	if plugin:
		var ei := plugin.get_editor_interface()
		playing = ei.is_playing_scene()
		var edited := ei.get_edited_scene_root()
		if edited:
			scene = str(edited.scene_file_path)
		elif playing:
			scene = ei.get_playing_scene()
	return {
		"connected": bridge.is_listening() if bridge else false,
		"engine": "godot",
		"unityVersion": ver_str,
		"engineVersion": ver_str,
		"godotVersion": ver_str,
		"isPlaying": playing,
		"isPaused": false,
		"isCompiling": false,
		"currentScene": scene,
		"port": bridge.get_port() if bridge else HarnessPaths.DEFAULT_PORT,
		"clientCount": bridge.client_count() if bridge else 0,
		"lastRunId": bridge.get_last_run_id() if bridge else "",
	}


static func refresh(plugin: EditorPlugin, console: HarnessConsoleBuffer) -> Dictionary:
	var errors: Array = []
	var started := Time.get_unix_time_from_system()
	if plugin:
		var fs := plugin.get_editor_interface().get_resource_filesystem()
		if fs:
			fs.scan()
	if console:
		for e in console.snapshot("Error", started):
			errors.append(str(e.get("message", "")))
	return {
		"compiled": true,
		"hasErrors": errors.size() > 0,
		"errors": errors,
		"reloaded": ["filesystem_scan"],
		"waitSeconds": 0.2,
		"note": "The scan continues in the background; script errors show up in the console.",
	}


static func scene_dump(plugin: EditorPlugin) -> Dictionary:
	if plugin and plugin.get_editor_interface().is_playing_scene():
		var proxied : Dictionary = await _proxy_runtime("scene_dump", {})
		if proxied.get("ok", false):
			return proxied.get("result", {})
	var root: Node = null
	var scene_name := ""
	if plugin:
		var ei := plugin.get_editor_interface()
		root = ei.get_edited_scene_root()
		if root:
			scene_name = root.scene_file_path if root.scene_file_path else root.name
	var camera = HarnessProbes.find_camera(root) if root else null
	var actors := HarnessProbes.collect_from_tree(root, camera) if root else []
	var roots: Array = []
	if root:
		for c in root.get_children():
			roots.append(c.name)
	return {
		"sceneName": scene_name,
		"actors": actors,
		"rootNames": roots,
	}


static func measure(plugin: EditorPlugin, params: Dictionary) -> Dictionary:
	var node_path := str(params.get("node", params.get("path", "")))
	if plugin and plugin.get_editor_interface().is_playing_scene():
		var proxied : Dictionary = await _proxy_runtime("measure", params)
		if proxied.get("ok", false):
			return proxied.get("result", {})
	var root: Node = plugin.get_editor_interface().get_edited_scene_root() if plugin else null
	var camera = HarnessProbes.find_camera(root)
	return HarnessProbes.measure_node(root, node_path, camera)


static func look_at(plugin: EditorPlugin, params: Dictionary) -> Dictionary:
	if plugin and plugin.get_editor_interface().is_playing_scene():
		var proxied : Dictionary = await _proxy_runtime("look_at", params)
		if proxied.get("ok", false):
			return proxied.get("result", {})
	var root: Node = plugin.get_editor_interface().get_edited_scene_root() if plugin else null
	return HarnessProbes.look_at_target(root, params)


static func set_pose(plugin: EditorPlugin, params: Dictionary) -> Dictionary:
	if plugin and plugin.get_editor_interface().is_playing_scene():
		var proxied : Dictionary = await _proxy_runtime("set_pose", params)
		if proxied.get("ok", false):
			return proxied.get("result", {})
	var root: Node = plugin.get_editor_interface().get_edited_scene_root() if plugin else null
	return HarnessProbes.set_pose(root, params)


static func list_scenarios() -> Dictionary:
	HarnessPaths.ensure_dirs()
	var scenarios: Array = []
	var dir := DirAccess.open(HarnessPaths.scenarios_dir())
	if dir:
		dir.list_dir_begin()
		var fname := dir.get_next()
		while fname != "":
			if not dir.current_is_dir() and fname.ends_with(".json"):
				var path := HarnessPaths.scenarios_dir().path_join(fname)
				var data := _load_json(path)
				scenarios.append({
					"id": str(data.get("id", fname.get_basename())),
					"name": str(data.get("displayName", data.get("id", fname.get_basename()))),
					"scene": str(data.get("scene", "")),
					"beatCount": (data.get("beats", []) as Array).size() if data.has("beats") else 0,
					"assetPath": HarnessPaths.to_slash(path),
				})
			fname = dir.get_next()
		dir.list_dir_end()
	return {"scenarios": scenarios}


static func queue_input(plugin: EditorPlugin, params: Dictionary) -> Dictionary:
	var action := str(params.get("action", params.get("command", "")))
	var duration := float(params.get("duration", 0.2))
	var value := float(params.get("value", 1.0))
	# Prefer runtime autoload when playing
	if plugin and plugin.get_editor_interface().is_playing_scene():
		var forwarded := {"action": action, "duration": duration, "value": value}
		if params.has("pressed"):
			forwarded["pressed"] = bool(params.get("pressed"))
		var proxied : Dictionary = await _proxy_runtime("input", forwarded)
		if proxied.get("ok", false):
			return proxied.get("result", {"queued": true, "action": action, "duration": duration})
		return {"queued": false, "action": action, "error": str(proxied.get("error", "input_failed"))}
	return {"queued": false, "action": action, "error": "not_playing"}


static func compare_baseline(params: Dictionary) -> Dictionary:
	HarnessPaths.ensure_dirs()
	var baseline_name := str(params.get("baseline", "default"))
	var candidate := str(params.get("candidate", ""))
	var baseline_path := HarnessPaths.baseline_path(baseline_name)
	var save := str(params.get("save", "false")) == "true" or bool(params.get("save", false))
	if save and candidate != "" and FileAccess.file_exists(candidate):
		DirAccess.make_dir_recursive_absolute(baseline_path.get_base_dir())
		DirAccess.copy_absolute(candidate, baseline_path)
	return {
		"baselinePath": HarnessPaths.to_slash(baseline_path),
		"candidatePath": HarnessPaths.to_slash(candidate),
		"ssim": -1,
		"phashDistance": -1,
		"passed": false,
		"ssimThreshold": float(params.get("ssimThreshold", 0.95)),
		"diffImagePath": "",
	}


static func memory_get(params: Dictionary) -> Dictionary:
	var section := str(params.get("section", ""))
	if section == "":
		return HarnessMemory.get_summary()
	return HarnessMemory.get_section(section)


static func memory_set(params: Dictionary) -> Dictionary:
	var patch = params.get("patch", params.get("data", {}))
	if typeof(patch) != TYPE_DICTIONARY:
		return {"ok": false, "error": "patch must be an object"}
	# Allow top-level lesson shorthand
	if params.has("lesson") and typeof(params.get("lesson")) == TYPE_DICTIONARY:
		var L: Dictionary = params.get("lesson")
		HarnessMemory.record_lesson(str(L.get("code", "note")), str(L.get("message", "")))
	return HarnessMemory.merge(patch as Dictionary)


static func _do_capture(
	params: Dictionary,
	bridge: Node,
	plugin: EditorPlugin,
	_console: HarnessConsoleBuffer,
) -> Dictionary:
	HarnessPaths.ensure_dirs()
	var run_id := HarnessPaths.new_run_id()
	if bridge:
		bridge.set_last_run_id(run_id)
	var dir := HarnessPaths.run_dir(run_id)
	DirAccess.make_dir_recursive_absolute(dir)
	var image_path := dir.path_join("capture.png")

	# Prefer runtime proxy while playing
	if plugin and plugin.get_editor_interface().is_playing_scene():
		var proxied : Dictionary = await _proxy_runtime("capture", {
			"runId": run_id,
			"imagePath": image_path,
			"width": int(params.get("width", 1280)),
			"height": int(params.get("height", 720)),
		})
		if proxied.get("ok", false):
			return proxied.get("result", {})

	var cam_name := str(params.get("camera", ""))
	var capture_result: Dictionary
	if plugin:
		capture_result = await HarnessCapture.capture_editor_3d(plugin, image_path)
	else:
		capture_result = {"ok": false, "error": "no_plugin"}

	var root: Node = plugin.get_editor_interface().get_edited_scene_root() if plugin else null
	var camera = HarnessProbes.find_camera(root)
	if cam_name != "" and root:
		var found = root.find_child(cam_name, true, false)
		if found:
			camera = found
	var actors := HarnessProbes.collect_from_tree(root, camera)
	var violations: Array = []
	if not bool(capture_result.get("ok", false)):
		violations.append({
			"code": "no_camera" if capture_result.get("error", "") == "no_viewport" else "capture_failed",
			"severity": "error",
			"message": str(capture_result.get("error", "capture_failed")),
			"implicatedAssets": [],
		})
	violations.append_array(HarnessHeuristics.evaluate_actors(actors))
	var visible := 0
	for a in actors:
		if bool(a.get("visible", false)):
			visible += 1
	var payload := {
		"runId": run_id,
		"imagePath": HarnessPaths.to_slash(image_path) if bool(capture_result.get("ok", false)) else "",
		"cameraName": cam_name if cam_name else (camera.name if camera else ""),
		"width": int(capture_result.get("width", 0)),
		"height": int(capture_result.get("height", 0)),
		"actors": actors,
		"metrics": HarnessHeuristics.empty_metrics(actors.size(), visible),
		"violations": violations,
		"console": [],
	}
	if bool(capture_result.get("ok", false)):
		payload["error"] = ""
	else:
		payload["error"] = str(capture_result.get("error", ""))
	HarnessReport.write_capture_sidecar(dir, payload)
	return payload


static func _load_json(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	var parsed = JSON.parse_string(f.get_as_text())
	return parsed if typeof(parsed) == TYPE_DICTIONARY else {}


## TCP request to the runtime autoload on 8790 (game process). Yields while it waits: an
## embedded game cannot answer while the editor's main thread is blocked.
static func _proxy_runtime(method: String, params: Dictionary, timeout_sec: float = 10.0) -> Dictionary:
	var peer := StreamPeerTCP.new()
	var err := peer.connect_to_host("127.0.0.1", HarnessPaths.RUNTIME_PORT)
	if err != OK:
		return {"ok": false, "error": "runtime_connect_failed"}
	var start := Time.get_ticks_msec()
	while peer.get_status() == StreamPeerTCP.STATUS_CONNECTING:
		await _next_frame()
		peer.poll()
		if Time.get_ticks_msec() - start > 2000:
			return {"ok": false, "error": "runtime_connect_timeout"}
	if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		return {"ok": false, "error": "runtime_not_connected"}

	var req := {
		"id": "proxy-%d" % Time.get_ticks_msec(),
		"method": method,
		"paramsJson": JSON.stringify(params),
	}
	var body := JSON.stringify(req).to_utf8_buffer()
	var header := PackedByteArray()
	header.resize(4)
	header[0] = (body.size() >> 24) & 0xFF
	header[1] = (body.size() >> 16) & 0xFF
	header[2] = (body.size() >> 8) & 0xFF
	header[3] = body.size() & 0xFF
	peer.put_data(header)
	peer.put_data(body)

	var buf := PackedByteArray()
	start = Time.get_ticks_msec()
	while Time.get_ticks_msec() - start < int(timeout_sec * 1000):
		peer.poll()
		var avail := peer.get_available_bytes()
		if avail > 0:
			buf.append_array(peer.get_data(avail)[1])
			if buf.size() >= 4:
				var length := (buf[0] << 24) | (buf[1] << 16) | (buf[2] << 8) | buf[3]
				if buf.size() >= 4 + length:
					var resp_body := buf.slice(4, 4 + length).get_string_from_utf8()
					var resp = JSON.parse_string(resp_body)
					peer.disconnect_from_host()
					if typeof(resp) != TYPE_DICTIONARY:
						return {"ok": false, "error": "bad_runtime_json"}
					if not bool(resp.get("ok", false)):
						return {"ok": false, "error": str(resp.get("error", "runtime_error"))}
					var result = JSON.parse_string(str(resp.get("resultJson", "{}")))
					return {"ok": true, "result": result if typeof(result) == TYPE_DICTIONARY else {}}
		await _next_frame()
	peer.disconnect_from_host()
	return {"ok": false, "error": "runtime_timeout"}


## Every wait must hand control back to the editor: an embedded game window (the default
## since Godot 4.4) cannot start or draw while the editor's main thread is blocked.
## Do not use RenderingServer.frame_post_draw for this: it never fires while the editor
## window is minimized or covered. process_frame does.
static func _next_frame() -> void:
	await (Engine.get_main_loop() as SceneTree).process_frame
