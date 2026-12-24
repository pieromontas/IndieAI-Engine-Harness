@tool
extends RefCounted
class_name HarnessScenario

const GameLogScript = preload("res://addons/indieai_harness/game_log.gd")
const SchemaScript = preload("res://addons/indieai_harness/scenario_schema.gd")
const MAX_LOGGED_ERRORS := 10


static func run(
	params: Dictionary,
	bridge: Node,
	plugin: EditorPlugin,
	console: HarnessConsoleBuffer,
) -> Dictionary:
	HarnessPaths.ensure_dirs()
	var scenario_id := str(params.get("scenario", "smoke"))
	# Default: stop Play after the run if we started it. Pass keepPlaying=true to inspect live.
	var keep_playing := bool(params.get("keepPlaying", params.get("keep_playing", false)))
	var path := _resolve_scenario_path(scenario_id)
	if path == "":
		return {
			"runId": "",
			"scenarioId": scenario_id,
			"ran": false,
			"passed": false,
			"ok": false,
			"verdict": "FAIL — scenario not found",
			"checks": [],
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
			"ran": false,
			"passed": false,
			"ok": false,
			"verdict": "FAIL — invalid scenario JSON",
			"checks": [],
			"error": "Invalid scenario JSON: %s" % path,
			"beats": [],
			"imagePaths": [],
			"violations": [],
		}

	var problems := SchemaScript.problems(data)
	if not problems.is_empty():
		var invalid: Array = []
		for problem in problems:
			invalid.append(_violation("invalid_scenario", problem, path))
		return {
			"runId": "",
			"scenarioId": scenario_id,
			"ran": false,
			"passed": false,
			"ok": false,
			"verdict": "FAIL — invalid scenario: %s" % problems[0],
			"checks": [],
			"error": "Invalid scenario, not run: %s" % "; ".join(problems),
			"beats": [],
			"imagePaths": [],
			"violations": invalid,
		}

	var seed_i := int(params.get("seed", data.get("defaultSeed", data.get("seed", 42))))

	var run_id := HarnessPaths.new_run_id()
	if bridge:
		bridge.set_last_run_id(run_id)
	var dir := HarnessPaths.run_dir(run_id)
	DirAccess.make_dir_recursive_absolute(dir)

	var started_at := Time.get_datetime_string_from_system(true, true)
	var started_unix := Time.get_unix_time_from_system()
	var t0 := Time.get_ticks_msec()

	# Enter play if needed so runtime can capture
	var started_play := false
	var runtime_ready := true
	var seed_applied := "no"
	if plugin and not plugin.get_editor_interface().is_playing_scene():
		var scene_path := str(data.get("scene", ""))
		GameLogScript.clear()
		# The game is a separate process: it inherits the seed through the environment.
		OS.set_environment(HarnessPaths.SEED_ENV, str(seed_i))
		if scene_path != "":
			plugin.get_editor_interface().play_custom_scene(scene_path)
		else:
			plugin.get_editor_interface().play_main_scene()
		started_play = true
		# Cold starts (editor restart / first Play) need longer: mono boot + map build.
		runtime_ready = await _wait_runtime(plugin, 120.0)
		OS.unset_environment(HarnessPaths.SEED_ENV)
		if runtime_ready:
			var game_status : Dictionary = await HarnessHandlers._proxy_runtime("status", {}, 5.0)
			var game_seed = (game_status.get("result", {}) as Dictionary).get("harnessSeed")
			if game_seed != null and int(game_seed) == seed_i:
				seed_applied = "startup"
	elif plugin:
		# Too late for anything the game already randomized, so report it as such.
		var reseeded: Dictionary = await HarnessHandlers._proxy_runtime("set_seed", {"seed": seed_i}, 5.0)
		if reseeded.get("ok", false):
			seed_applied = "mid_run"

	var beats_out: Array = []
	var image_paths: Array = []
	var violations: Array = []
	var labeled_actors: Dictionary = {}
	var last_actors: Array = []
	var ran := true
	var ok := true
	var error := ""
	if seed_applied != "startup":
		violations.append(_violation(
			"seed_not_applied",
			"Seed %d was %s; this run is not reproducible" % [
				seed_i,
				"set after the game had started" if seed_applied == "mid_run" else "not applied",
			],
			scenario_id,
			"warning",
		))
	if not runtime_ready:
		ran = false
		ok = false
		error = "runtime_not_ready"
	elif plugin:
		var not_ready: String = await _wait_ready(data.get("waitFor", {}))
		if not_ready != "":
			ran = false
			ok = false
			error = not_ready
	var beat_index := 0
	var beats: Array = data.get("beats", [])
	var beats_ready := runtime_ready and not (ran == false and ok == false and error != "")

	for beat in beats:
		if typeof(beat) != TYPE_DICTIONARY:
			continue
		var b: Dictionary = beat
		if not beats_ready:
			# Skip beats when the game runtime never came up: captures would just
			# fail with runtime_connect_timeout and mask the real "runtime_not_ready".
			var skip_type := str(b.get("type", "")).to_lower()
			beats_out.append({
				"index": beat_index,
				"type": skip_type,
				"label": str(b.get("label", b.get("detail", skip_type))),
				"detail": "skipped (runtime not ready)",
				"elapsedSeconds": (Time.get_ticks_msec() - t0) / 1000.0,
				"imagePath": "",
				"violations": [],
			})
			beat_index += 1
			continue
		var btype := str(b.get("type", "")).to_lower()
		var label := str(b.get("label", b.get("detail", btype)))
		var detail := label
		var image_path := ""
		var beat_violations: Array = []
		var beat_actors: Array = []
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
				var duration := SchemaScript.input_duration(b)
				var actions := SchemaScript.input_actions(b)
				for action in actions:
					var input_params := {"action": action, "duration": duration, "value": float(b.get("value", 1.0))}
					if b.has("pressed"):
						input_params["pressed"] = bool(b.get("pressed"))
					var queued: Dictionary = await HarnessHandlers.queue_input(plugin, input_params)
					if not bool(queued.get("queued", false)):
						beat_violations.append(_violation("input_failed", str(queued.get("error", "input_failed")), action))
				detail = "+".join(actions)
				var assert_spec := SchemaScript.input_assert(b)
				if assert_spec.is_empty():
					await _wait_sec(duration)
				else:
					var assert_at := float(assert_spec["at"])
					await _wait_sec(assert_at)
					beat_violations.append_array(await _assert_anim(plugin, assert_spec))
					await _wait_sec(duration - assert_at)
					detail = "%s→%s" % [detail, str(assert_spec.get("clip", assert_spec.get("clips", "")))]
				violations.append_array(beat_violations)
				if beat_violations.size() > 0:
					ok = false
					if error == "":
						error = str(beat_violations[0].get("message", "input_failed"))
			"anim_play":
				var anim_result: Dictionary
				if plugin and plugin.get_editor_interface().is_playing_scene():
					var proxied : Dictionary = await HarnessHandlers._proxy_runtime("anim_play", b, 10.0)
					if proxied.get("ok", false):
						anim_result = proxied.get("result", {})
					else:
						anim_result = {"ok": false, "error": str(proxied.get("error", "runtime_anim_play_failed"))}
				else:
					anim_result = HarnessAnim.play(plugin, b)
				detail = str(anim_result.get("clip", b.get("clip", "anim_play")))
				if not bool(anim_result.get("ok", false)):
					ok = false
					error = str(anim_result.get("error", "anim_play_failed"))
					beat_violations.append({
						"code": "anim_play_failed",
						"severity": "error",
						"message": error,
						"implicatedAssets": [str(b.get("node", ""))],
					})
					violations.append_array(beat_violations)
			"assert_anim":
				beat_violations = await _assert_anim(plugin, b)
				violations.append_array(beat_violations)
				if beat_violations.size() > 0:
					ok = false
					if error == "":
						error = str(beat_violations[0].get("message", "assert_anim_failed"))
				detail = "assert %s" % str(b.get("clip", ""))
			"capture":
				var cap_path := dir.path_join("beat_%02d.png" % beat_index)
				var cap: Dictionary
				if plugin and plugin.get_editor_interface().is_playing_scene():
					var proxied : Dictionary = await HarnessHandlers._proxy_runtime("capture", {
						"runId": run_id,
						"imagePath": cap_path,
					}, 15.0)
					if proxied.get("ok", false):
						cap = proxied.get("result", {})
						image_path = str(cap.get("imagePath", HarnessPaths.to_slash(cap_path)))
						beat_violations = cap.get("violations", [])
						if typeof(cap.get("actors", [])) == TYPE_ARRAY:
							beat_actors = cap.get("actors", [])
					else:
						ok = false
						ran = false
						error = str(proxied.get("error", "runtime_capture_failed"))
						cap = {}
				else:
					cap = await HarnessCapture.capture_editor_3d(plugin, cap_path)
					if bool(cap.get("ok", false)):
						image_path = HarnessPaths.to_slash(cap_path)
						var root = plugin.get_editor_interface().get_edited_scene_root()
						var camera = HarnessProbes.find_camera(root)
						beat_actors = HarnessProbes.collect_from_tree(root, camera)
						beat_violations = HarnessHeuristics.evaluate_actors(beat_actors)
					else:
						ok = false
						ran = false
						error = str(cap.get("error", "capture_failed"))
				if image_path != "":
					image_paths.append(image_path)
				if beat_actors.size() > 0:
					last_actors = beat_actors
					labeled_actors[label] = beat_actors
				violations.append_array(beat_violations)
			"look_at", "lookat":
				var look_result: Dictionary
				if plugin and plugin.get_editor_interface().is_playing_scene():
					var proxied_look : Dictionary = await HarnessHandlers._proxy_runtime("look_at", b, 5.0)
					if proxied_look.get("ok", false):
						look_result = proxied_look.get("result", {})
					else:
						look_result = {"ok": false, "error": str(proxied_look.get("error", "look_at_failed"))}
				else:
					var look_root = plugin.get_editor_interface().get_edited_scene_root() if plugin else null
					look_result = HarnessProbes.look_at_target(look_root, b)
				detail = "look_at %s" % str(b.get("target", b.get("lookAt", "")))
				if not bool(look_result.get("ok", false)):
					ok = false
					error = str(look_result.get("error", "look_at_failed"))
					beat_violations.append({
						"code": "look_at_failed",
						"severity": "error",
						"message": error,
						"implicatedAssets": [str(b.get("node", "Player"))],
					})
					violations.append_array(beat_violations)
			"set_pose", "setpose", "teleport":
				var pose_result: Dictionary
				if plugin and plugin.get_editor_interface().is_playing_scene():
					var proxied_pose : Dictionary = await HarnessHandlers._proxy_runtime("set_pose", b, 5.0)
					if proxied_pose.get("ok", false):
						pose_result = proxied_pose.get("result", {})
					else:
						pose_result = {"ok": false, "error": str(proxied_pose.get("error", "set_pose_failed"))}
				else:
					var pose_root = plugin.get_editor_interface().get_edited_scene_root() if plugin else null
					pose_result = HarnessProbes.set_pose(pose_root, b)
				detail = "set_pose %s" % str(b.get("node", "Player"))
				if not bool(pose_result.get("ok", false)):
					ok = false
					error = str(pose_result.get("error", "set_pose_failed"))
					beat_violations.append({
						"code": "set_pose_failed",
						"severity": "error",
						"message": error,
						"implicatedAssets": [str(b.get("node", "Player"))],
					})
					violations.append_array(beat_violations)
			"assert_probe":
				var assert_accept := [b]
				var assert_eval := HarnessAccept.evaluate(assert_accept, labeled_actors, last_actors)
				for c in assert_eval.get("checks", []):
					if typeof(c) == TYPE_DICTIONARY and not bool(c.get("pass", false)):
						beat_violations.append({
							"code": "accept_failed",
							"severity": "error",
							"message": str(c.get("message", "assert_probe_failed")),
							"implicatedAssets": [str(c.get("probe", ""))],
						})
				violations.append_array(beat_violations)
				if beat_violations.size() > 0:
					ok = false
					if error == "":
						error = str(beat_violations[0].get("message", "assert_probe_failed"))
				detail = "assert_probe %s" % str(b.get("assert", ""))
			_:
				detail = "unknown:%s" % btype

		beats_out.append({
			"index": beat_index,
			"type": btype,
			"label": label,
			"detail": detail,
			"elapsedSeconds": elapsed,
			"imagePath": image_path,
			"violations": beat_violations,
		})
		beat_index += 1

	var finished_at := Time.get_datetime_string_from_system(true, true)
	var duration_s := (Time.get_ticks_msec() - t0) / 1000.0
	var final_metrics := HarnessHeuristics.empty_metrics()
	if last_actors.size() > 0:
		var visible := 0
		for a in last_actors:
			if bool(a.get("visible", false)):
				visible += 1
		final_metrics = HarnessHeuristics.empty_metrics(last_actors.size(), visible)
	elif image_paths.size() > 0:
		var dump: Dictionary = await HarnessHandlers.scene_dump(plugin)
		var actors: Array = dump.get("actors", [])
		var visible2 := 0
		for a2 in actors:
			if bool(a2.get("visible", false)):
				visible2 += 1
		final_metrics = HarnessHeuristics.empty_metrics(actors.size(), visible2)
		last_actors = actors

	var game_log := GameLogScript.read("Warning", started_unix)
	var game_errors := 0
	for entry in game_log:
		if str(entry.get("type", "")) != "Error" or int(entry.get("count", 1)) > 1:
			continue
		game_errors += 1
		var is_script_error := str(entry.get("kind", "")) == "script"
		if is_script_error and bool(data.get("failOnScriptErrors", true)):
			ok = false
			if error == "":
				error = "Script error in the game: %s" % str(entry.get("message", ""))
		if game_errors <= MAX_LOGGED_ERRORS:
			violations.append(_violation(
				"game_script_error" if is_script_error else "game_error",
				str(entry.get("message", "")),
				"",
				"error" if is_script_error else "warning",
			))

	var accept_list: Array = data.get("accept", []) if typeof(data.get("accept", [])) == TYPE_ARRAY else []
	var accept_result := HarnessAccept.evaluate(accept_list, labeled_actors, last_actors)
	var accept_passed := bool(accept_result.get("passed", true))
	var checks: Array = accept_result.get("checks", [])
	var verdict := str(accept_result.get("verdict", ""))
	if not accept_passed:
		ok = false
		if error == "":
			error = verdict
		for c in checks:
			if typeof(c) == TYPE_DICTIONARY and not bool(c.get("pass", false)):
				violations.append({
					"code": "accept_failed",
					"severity": "error",
					"message": str(c.get("message", "accept_failed")),
					"implicatedAssets": [str(c.get("probe", ""))],
				})
	elif not ok:
		verdict = "FAIL — %s" % (error if error != "" else "scenario error")

	var report := {
		"runId": run_id,
		"scenarioId": str(data.get("id", scenario_id)),
		"scenarioName": str(data.get("displayName", data.get("name", scenario_id))),
		"seed": seed_i,
		"seedApplied": seed_applied,
		"gameErrors": game_errors,
		"ran": ran,
		"passed": ok and accept_passed,
		"ok": ok and accept_passed,
		"verdict": verdict,
		"checks": checks,
		"error": error,
		"startedAt": started_at,
		"finishedAt": finished_at,
		"durationSeconds": duration_s,
		"beats": beats_out,
		"finalMetrics": final_metrics,
		"violations": violations,
		"imagePaths": image_paths,
		"implicatedAssets": [],
		"console": HarnessHandlers.log_entries(console, "Warning", started_unix),
		"reportPath": HarnessPaths.to_slash(dir.path_join("report.json")),
	}
	var stopped_play := false
	var will_stop := false
	if not keep_playing and plugin and plugin.get_editor_interface().is_playing_scene():
		will_stop = true
	report["keepPlaying"] = keep_playing
	report["stoppedPlay"] = will_stop
	report["startedPlay"] = started_play
	if will_stop:
		plugin.get_editor_interface().stop_playing_scene()
		stopped_play = true
		var wait_start := Time.get_ticks_msec()
		while plugin.get_editor_interface().is_playing_scene() and Time.get_ticks_msec() - wait_start < 1500:
			await HarnessHandlers._next_frame()
	report["stoppedPlay"] = stopped_play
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
	var until := Time.get_ticks_msec() + int(seconds * 1000.0)
	while Time.get_ticks_msec() < until:
		await HarnessHandlers._next_frame()


static func _wait_runtime(plugin: EditorPlugin, timeout_sec: float) -> bool:
	var start := Time.get_ticks_msec()
	while Time.get_ticks_msec() - start < int(timeout_sec * 1000):
		var peer := StreamPeerTCP.new()
		if peer.connect_to_host("127.0.0.1", HarnessPaths.RUNTIME_PORT) == OK:
			var t0 := Time.get_ticks_msec()
			while peer.get_status() == StreamPeerTCP.STATUS_CONNECTING and Time.get_ticks_msec() - t0 < 500:
				await HarnessHandlers._next_frame()
				peer.poll()
			var connected := peer.get_status() == StreamPeerTCP.STATUS_CONNECTED
			peer.disconnect_from_host()
			if connected:
				return true
		if Time.get_ticks_msec() - start > 2000 and not plugin.get_editor_interface().is_playing_scene():
			return false # The game exited before its runtime came up.
		await HarnessHandlers._next_frame()
	return false


## Wait for the scene, then for scenario `waitFor` { node, property, equals, timeout }.
## Returns "" when ready, else the error.
static func _wait_ready(wait_for: Dictionary) -> String:
	var spec := wait_for
	var optional := wait_for.is_empty()
	if optional:
		# Kiyo's deferred map build predates `waitFor`: still honoured where that node exists.
		spec = {"node": "FieldMapBuilder", "property": "map_built"}
	var property := str(spec.get("property", ""))
	var expected = spec.get("equals", true)
	var last := {}
	var start := Time.get_ticks_msec()
	while Time.get_ticks_msec() - start < int(float(spec.get("timeout", 60.0)) * 1000.0):
		var proxied : Dictionary = await HarnessHandlers._proxy_runtime("ready_check", spec, 3.0)
		if proxied.get("ok", false):
			last = proxied.get("result", {})
			if bool(last.get("scene", false)):
				if optional and not bool(last.get("property", false)):
					return ""
				if bool(last.get("node", false)):
					var value = last.get("value")
					if property == "" or (typeof(value) == typeof(expected) and value == expected):
						return ""
		await _wait_sec(0.1)
	if last.is_empty():
		return "wait_failed: the game stopped responding"
	if not bool(last.get("scene", false)):
		return "wait_failed: no scene was loaded"
	if not bool(last.get("node", false)):
		return "wait_failed: node '%s' not found" % str(spec.get("node", ""))
	return "wait_failed: %s.%s is %s, expected %s" % [
		str(spec.get("node", "")), property, str(last.get("value")), str(expected),
	]


static func _assert_anim(plugin: EditorPlugin, params: Dictionary) -> Array:
	if not (plugin and plugin.get_editor_interface().is_playing_scene()):
		return HarnessAnim.assert_anim(plugin, params)
	var proxied : Dictionary = await HarnessHandlers._proxy_runtime("assert_anim", params, 3.0)
	if proxied.get("ok", false):
		return (proxied.get("result", {}) as Dictionary).get("violations", [])
	return [_violation(
		"assert_anim_runtime_failed",
		str(proxied.get("error", "assert_anim_failed")),
		str(params.get("node", "")),
	)]


static func _violation(code: String, message: String, asset: String, severity: String = "error") -> Dictionary:
	return {
		"code": code,
		"severity": severity,
		"message": message,
		"implicatedAssets": [asset] if asset != "" else [],
	}
