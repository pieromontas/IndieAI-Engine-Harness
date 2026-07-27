@tool
extends RefCounted
class_name HarnessScenario


static func run(
	params: Dictionary,
	bridge: Node,
	plugin: EditorPlugin,
	console: HarnessConsoleBuffer,
) -> Dictionary:
	HarnessPaths.ensure_dirs()
	var scenario_id := str(params.get("scenario", "smoke"))
	var seed_i := int(params.get("seed", 42))
	# Default: stop Play after the run if we started it. Pass keepPlaying=true to inspect live.
	var keep_playing := bool(params.get("keepPlaying", params.get("keep_playing", false)))
	var path := _resolve_scenario_path(scenario_id)
	if path == "":
		return {
			"runId": "",
			"scenarioId": scenario_id,
			"ok": false,
			"error": "Scenario not found: %s" % scenario_id,
			"beats": [],
			"imagePaths": [],
			"violations": [],
		}

	var data := _load_json(path)
	if data.is_empty():
		return {
			"runId": "",
			"scenarioId": scenario_id,
			"ok": false,
			"error": "Invalid scenario JSON: %s" % path,
			"beats": [],
			"imagePaths": [],
			"violations": [],
		}

	if int(data.get("defaultSeed", seed_i)) and not params.has("seed"):
		seed_i = int(data.get("defaultSeed", 42))

	var run_id := HarnessPaths.new_run_id()
	if bridge:
		bridge.set_last_run_id(run_id)
	var dir := HarnessPaths.run_dir(run_id)
	DirAccess.make_dir_recursive_absolute(dir)

	seed(seed_i)
	var started_at := Time.get_datetime_string_from_system(true, true)
	var t0 := Time.get_ticks_msec()

	# Enter play if needed so runtime can capture
	var started_play := false
	if plugin and not plugin.get_editor_interface().is_playing_scene():
		var scene_path := str(data.get("scene", ""))
		if scene_path != "" and ResourceLoader.exists(scene_path):
			plugin.get_editor_interface().play_custom_scene(scene_path)
		else:
			plugin.get_editor_interface().play_main_scene()
		started_play = true
		await _wait_runtime(8.0)

	var beats_out: Array = []
	var image_paths: Array = []
	var violations: Array = []
	var ok := true
	var error := ""
	var beat_index := 0
	var beats: Array = data.get("beats", [])

	for beat in beats:
		if typeof(beat) != TYPE_DICTIONARY:
			continue
		var b: Dictionary = beat
		var btype := str(b.get("type", "")).to_lower()
		var label := str(b.get("label", btype))
		var detail := label
		var image_path := ""
		var beat_violations: Array = []
		var elapsed := (Time.get_ticks_msec() - t0) / 1000.0

		match btype:
			"wait":
				var dur := float(b.get("duration", 0.5))
				await _wait_sec(dur)
				detail = "%s (%.2fs)" % [label, dur]
			"wait_frames":
				var frames := int(b.get("frames", 1))
				for i in frames:
					await RenderingServer.frame_post_draw
				detail = "%s (%d frames)" % [label, frames]
			"input", "action":
				var action := str(b.get("action", b.get("command", "")))
				var duration := float(b.get("duration", 0.2))
				HarnessHandlers.queue_input(plugin, {"action": action, "duration": duration})
				await _wait_sec(duration)
				detail = action
			"capture":
				var cap_path := dir.path_join("beat_%02d.png" % beat_index)
				var cap: Dictionary
				if plugin and plugin.get_editor_interface().is_playing_scene():
					var proxied := HarnessHandlers._proxy_runtime("capture", {
						"runId": run_id,
						"imagePath": cap_path,
					}, 15.0)
					if proxied.get("ok", false):
						cap = proxied.get("result", {})
						image_path = str(cap.get("imagePath", HarnessPaths.to_slash(cap_path)))
						beat_violations = cap.get("violations", [])
					else:
						ok = false
						error = str(proxied.get("error", "runtime_capture_failed"))
						cap = {}
				else:
					cap = await HarnessCapture.capture_editor_3d(plugin, cap_path)
					if bool(cap.get("ok", false)):
						image_path = HarnessPaths.to_slash(cap_path)
						var root = plugin.get_editor_interface().get_edited_scene_root()
						var camera = HarnessProbes.find_camera(root)
						var actors := HarnessProbes.collect_from_tree(root, camera)
						beat_violations = HarnessHeuristics.evaluate_actors(actors)
					else:
						ok = false
						error = str(cap.get("error", "capture_failed"))
				if image_path != "":
					image_paths.append(image_path)
				violations.append_array(beat_violations)
			_:
				detail = "unknown:%s" % btype

		beats_out.append({
			"index": beat_index,
			"type": btype,
			"detail": detail,
			"elapsedSeconds": elapsed,
			"imagePath": image_path,
			"violations": beat_violations,
		})
		beat_index += 1

	var finished_at := Time.get_datetime_string_from_system(true, true)
	var duration_s := (Time.get_ticks_msec() - t0) / 1000.0
	var final_metrics := HarnessHeuristics.empty_metrics()
	if image_paths.size() > 0:
		# Pull probe count from last capture if available via scene dump
		var dump := HarnessHandlers.scene_dump(plugin)
		var actors: Array = dump.get("actors", [])
		var visible := 0
		for a in actors:
			if bool(a.get("visible", false)):
				visible += 1
		final_metrics = HarnessHeuristics.empty_metrics(actors.size(), visible)

	var report := {
		"runId": run_id,
		"scenarioId": str(data.get("id", scenario_id)),
		"scenarioName": str(data.get("displayName", scenario_id)),
		"seed": seed_i,
		"ok": ok,
		"error": error,
		"startedAt": started_at,
		"finishedAt": finished_at,
		"durationSeconds": duration_s,
		"beats": beats_out,
		"finalMetrics": final_metrics,
		"violations": violations,
		"imagePaths": image_paths,
		"implicatedAssets": [],
		"console": console.snapshot("Warning", 0) if console else [],
		"reportPath": HarnessPaths.to_slash(dir.path_join("report.json")),
	}
	var stopped_play := false
	if not keep_playing and plugin and plugin.get_editor_interface().is_playing_scene():
		# Stop Play we started, or any Play left running from this scenario run.
		plugin.get_editor_interface().stop_playing_scene()
		stopped_play = true
		# Give the editor a frame to tear down the game process / runtime port.
		await RenderingServer.frame_post_draw

	report["keepPlaying"] = keep_playing
	report["stoppedPlay"] = stopped_play
	report["startedPlay"] = started_play
	HarnessReport.write_json(dir.path_join("report.json"), report)

	return report


static func _resolve_scenario_path(scenario_id: String) -> String:
	var direct := HarnessPaths.scenarios_dir().path_join("%s.json" % scenario_id)
	if FileAccess.file_exists(direct):
		return direct
	var dir := DirAccess.open(HarnessPaths.scenarios_dir())
	if dir == null:
		return ""
	dir.list_dir_begin()
	var fname := dir.get_next()
	while fname != "":
		if not dir.current_is_dir() and fname.ends_with(".json"):
			var path := HarnessPaths.scenarios_dir().path_join(fname)
			var data := _load_json(path)
			if str(data.get("id", "")) == scenario_id:
				dir.list_dir_end()
				return path
		fname = dir.get_next()
	dir.list_dir_end()
	return ""


static func _load_json(path: String) -> Dictionary:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return {}
	var parsed = JSON.parse_string(f.get_as_text())
	return parsed if typeof(parsed) == TYPE_DICTIONARY else {}


static func _wait_sec(seconds: float) -> void:
	var ms := int(seconds * 1000.0)
	var start := Time.get_ticks_msec()
	while Time.get_ticks_msec() - start < ms:
		await RenderingServer.frame_post_draw


static func _wait_runtime(timeout_sec: float) -> bool:
	var start := Time.get_ticks_msec()
	while Time.get_ticks_msec() - start < int(timeout_sec * 1000):
		var peer := StreamPeerTCP.new()
		if peer.connect_to_host("127.0.0.1", HarnessPaths.RUNTIME_PORT) == OK:
			var t0 := Time.get_ticks_msec()
			while peer.get_status() == StreamPeerTCP.STATUS_CONNECTING and Time.get_ticks_msec() - t0 < 500:
				peer.poll()
				OS.delay_msec(10)
			if peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
				peer.disconnect_from_host()
				return true
			peer.disconnect_from_host()
		await RenderingServer.frame_post_draw
	return false
