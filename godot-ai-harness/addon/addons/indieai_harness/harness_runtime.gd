extends Node
## Autoload: runs inside the *game* process during Play. Listens on 8790 for capture/input.

const HEADER_SIZE := 4
const GameLogScript = preload("res://addons/indieai_harness/game_log.gd")
const LOG_FLUSH_SEC := 0.25

var _server: TCPServer = TCPServer.new()
var _clients: Array = []
var _input: HarnessInputQueue
var _listening := false
var _seed: Variant = null
var _log: RefCounted
var _logger: RefCounted
var _log_flush_in := LOG_FLUSH_SEC


## Runs before any autoload's _ready and before the main scene loads.
func _init() -> void:
	if Engine.is_editor_hint() or not OS.has_feature("editor"):
		return
	var env_seed := OS.get_environment(HarnessPaths.SEED_ENV)
	if env_seed.is_valid_int():
		_apply_seed(env_seed.to_int())
	if OS.has_method("add_logger"):
		_log = GameLogScript.new()
		_logger = load("res://addons/indieai_harness/log_capture.gd").new()
		_logger.sink = _log.add
		OS.call("add_logger", _logger)


## seed() covers the global functions (randi, randf, shuffle, ...). A game that owns a
## RandomNumberGenerator has to seed it itself, from Engine.get_meta("harness_seed").
func _apply_seed(value: int) -> void:
	_seed = value
	seed(value)
	Engine.set_meta("harness_seed", value)


func _ready() -> void:
	# Only bind in a real game/runtime tree (Play), not as an editor-only orphan.
	if Engine.is_editor_hint():
		return
	_input = HarnessInputQueue.new()
	add_child(_input)
	HarnessPaths.ensure_dirs()
	var err := _server.listen(HarnessPaths.RUNTIME_PORT, "127.0.0.1")
	if err != OK:
		push_warning("[AIHarness] Runtime listen failed on %d: %s" % [HarnessPaths.RUNTIME_PORT, err])
		return
	_listening = true
	print("[AIHarness] Runtime listening on 127.0.0.1:%d" % HarnessPaths.RUNTIME_PORT)


func _exit_tree() -> void:
	_stop()
	if _logger != null:
		OS.call("remove_logger", _logger)
		_logger = null
	if _log != null:
		_log.flush()


func _process(delta: float) -> void:
	_log_flush_in -= delta
	if _log != null and _log_flush_in <= 0.0:
		_log_flush_in = LOG_FLUSH_SEC
		_log.flush()
	if not _listening:
		return
	while _server.is_connection_available():
		var peer := _server.take_connection()
		if peer:
			peer.set_no_delay(true)
			_clients.append({"peer": peer, "buffer": PackedByteArray()})
	var alive: Array = []
	for c in _clients:
		var peer: StreamPeerTCP = c["peer"]
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			continue
		var avail := peer.get_available_bytes()
		if avail > 0:
			var chunk: PackedByteArray = peer.get_data(avail)[1]
			var buf: PackedByteArray = c["buffer"]
			buf.append_array(chunk)
			c["buffer"] = buf
			_extract(c)
		alive.append(c)
	_clients = alive


func _stop() -> void:
	for c in _clients:
		var peer: StreamPeerTCP = c.get("peer")
		if peer:
			peer.disconnect_from_host()
	_clients.clear()
	if _server.is_listening():
		_server.stop()
	_listening = false


func _extract(c: Dictionary) -> void:
	var buf: PackedByteArray = c["buffer"]
	while buf.size() >= HEADER_SIZE:
		var length := (buf[0] << 24) | (buf[1] << 16) | (buf[2] << 8) | buf[3]
		if length <= 0 or length > 16 * 1024 * 1024:
			# Not a harness client (a web page can send HTTP here): drop the connection.
			c["buffer"] = PackedByteArray()
			c["peer"].disconnect_from_host()
			return
		if buf.size() < HEADER_SIZE + length:
			break
		var body := buf.slice(HEADER_SIZE, HEADER_SIZE + length)
		buf = buf.slice(HEADER_SIZE + length)
		c["buffer"] = buf
		var parsed = JSON.parse_string(body.get_string_from_utf8())
		if typeof(parsed) != TYPE_DICTIONARY:
			_respond(c["peer"], {"id": "", "ok": false, "error": "Invalid JSON", "resultJson": "{}"})
			continue
		_handle(c["peer"], parsed)


func _handle(peer: StreamPeerTCP, request: Dictionary) -> void:
	var req_id := str(request.get("id", ""))
	var method := str(request.get("method", ""))
	var params_raw = request.get("paramsJson", "{}")
	var params: Dictionary = {}
	var parsed = JSON.parse_string(str(params_raw))
	if typeof(parsed) == TYPE_DICTIONARY:
		params = parsed

	match method:
		"capture":
			_capture(peer, req_id, params)
		"input":
			var action := str(params.get("action", ""))
			var duration := float(params.get("duration", 0.2))
			var value := float(params.get("value", 1.0))
			if _input == null or not _input.can_press(action):
				_respond(peer, {
					"id": req_id,
					"ok": false,
					"error": "unknown_input: '%s' is not an InputMap action or a known key" % action,
					"resultJson": "{}",
				})
				return
			if params.has("pressed"):
				_input.set_pressed(action, bool(params.get("pressed")), value)
			else:
				_input.queue_action(action, duration, value)
			_respond(peer, {
				"id": req_id,
				"ok": true,
				"error": "",
				"resultJson": JSON.stringify({"queued": true, "action": action, "duration": duration}),
			})
		"anim_dump":
			var dump_root := get_tree().current_scene if get_tree() else null
			var dump_path := str(params.get("node", params.get("path", "")))
			var dump_node := HarnessAnim.resolve_from_root(dump_root, dump_path)
			_respond(peer, {
				"id": req_id,
				"ok": true,
				"error": "",
				"resultJson": JSON.stringify(HarnessAnim.dump_node(dump_node, dump_path)),
			})
		"anim_play":
			var play_root := get_tree().current_scene if get_tree() else null
			var play_path := str(params.get("node", params.get("path", "")))
			var play_node := HarnessAnim.resolve_from_root(play_root, play_path)
			_respond(peer, {
				"id": req_id,
				"ok": true,
				"error": "",
				"resultJson": JSON.stringify(HarnessAnim.play_node(play_node, params, play_path)),
			})
		"assert_anim":
			var assert_root := get_tree().current_scene if get_tree() else null
			var assert_path := str(params.get("node", params.get("path", "")))
			var assert_node := HarnessAnim.resolve_from_root(assert_root, assert_path)
			var viols := HarnessAnim.assert_anim_node(assert_node, params, assert_path)
			_respond(peer, {
				"id": req_id,
				"ok": true,
				"error": "",
				"resultJson": JSON.stringify({"violations": viols, "ok": viols.is_empty()}),
			})
		"look_at":
			var look_root := get_tree().current_scene if get_tree() else null
			_respond(peer, {
				"id": req_id,
				"ok": true,
				"error": "",
				"resultJson": JSON.stringify(HarnessProbes.look_at_target(look_root, params)),
			})
		"set_pose":
			var pose_root := get_tree().current_scene if get_tree() else null
			_respond(peer, {
				"id": req_id,
				"ok": true,
				"error": "",
				"resultJson": JSON.stringify(HarnessProbes.set_pose(pose_root, params)),
			})
		"measure":
			var measure_root := get_tree().current_scene if get_tree() else null
			var measure_cam = HarnessProbes.find_camera(measure_root)
			var measure_path := str(params.get("node", params.get("path", "")))
			_respond(peer, {
				"id": req_id,
				"ok": true,
				"error": "",
				"resultJson": JSON.stringify(HarnessProbes.measure_node(measure_root, measure_path, measure_cam)),
			})
		"scene_dump":
			var sd_root := get_tree().current_scene if get_tree() else null
			var sd_cam = HarnessProbes.find_camera(sd_root)
			var sd_actors := HarnessProbes.collect_from_tree(sd_root, sd_cam)
			var map_built := false
			var builder := sd_root.find_child("FieldMapBuilder", true, false) if sd_root else null
			if builder:
				map_built = bool(builder.get("map_built")) if "map_built" in builder else false
			# Nature visibility (harness blind spot fix): count trees/rocks/grass so
			# scenario reports can verify the map is NOT a flat grey plane.
			var tree_nodes := 0
			var rock_nodes := 0
			var grass_instances := 0
			var tile_nodes := 0
			var total_children := 0
			var name_hist := {}
			if builder:
				for child in builder.get_children():
					total_children += 1
					var cname := String(child.name)
					var prefix := cname.substr(0, mini(12, cname.length()))
					name_hist[prefix] = int(name_hist.get(prefix, 0)) + 1
					if cname.begins_with("Tree"):
						tree_nodes += 1
					elif cname.begins_with("Rock"):
						rock_nodes += 1
					elif cname == "GrassMultiMesh" and child is MultiMeshInstance3D:
						var mm: MultiMesh = (child as MultiMeshInstance3D).multimesh
						if mm:
							grass_instances = mm.instance_count
					elif cname.begins_with("F_") or cname.begins_with("W_") or cname.begins_with("P_") or cname.begins_with("S_") or cname.begins_with("C"):
						tile_nodes += 1
			_respond(peer, {
				"id": req_id,
				"ok": true,
				"error": "",
				"resultJson": JSON.stringify({
					"sceneName": sd_root.scene_file_path if sd_root and sd_root.scene_file_path else (sd_root.name if sd_root else ""),
					"actors": sd_actors,
					"mapBuilt": map_built,
					"nature": {
						"trees": tree_nodes,
						"rocks": rock_nodes,
						"grassInstances": grass_instances,
						"tileNodes": tile_nodes,
						"childCount": total_children,
						"nameHist": name_hist,
					},
				}),
			})
		"grass_debug":
			var gd_root := get_tree().current_scene if get_tree() else null
			var gd_builder := gd_root.find_child("FieldMapBuilder", true, false) if gd_root else null
			var gd_mmi := gd_builder.get_node_or_null("GrassMultiMesh") if gd_builder else null
			var gd_info := {"found": gd_mmi != null}
			if gd_mmi is MultiMeshInstance3D:
				var gd_mm: MultiMesh = (gd_mmi as MultiMeshInstance3D).multimesh
				if gd_mm:
					gd_info["instanceCount"] = gd_mm.instance_count
					gd_info["transformFormat"] = gd_mm.transform_format
					if gd_mm.mesh:
						var ga := gd_mm.mesh.get_aabb()
						gd_info["meshAabbPos"] = [ga.position.x, ga.position.y, ga.position.z]
						gd_info["meshAabbSize"] = [ga.size.x, ga.size.y, ga.size.z]
					else:
						gd_info["mesh"] = null
					var sample: Array = []
					for i in range(mini(5, gd_mm.instance_count)):
						var t := gd_mm.get_instance_transform(i)
						sample.append({"origin": [t.origin.x, t.origin.y, t.origin.z], "scale": [t.basis.get_scale().x, t.basis.get_scale().y, t.basis.get_scale().z]})
					gd_info["sampleTransforms"] = sample
				else:
					gd_info["multimesh"] = null
			_respond(peer, {
				"id": req_id,
				"ok": true,
				"error": "",
				"resultJson": JSON.stringify(gd_info),
			})
		"set_seed":
			_apply_seed(int(params.get("seed", 0)))
			_respond(peer, {
				"id": req_id,
				"ok": true,
				"error": "",
				"resultJson": JSON.stringify({"harnessSeed": _seed}),
			})
		"ready_check":
			_respond(peer, {
				"id": req_id,
				"ok": true,
				"error": "",
				"resultJson": JSON.stringify(_ready_check(params)),
			})
		"status":
			_respond(peer, {
				"id": req_id,
				"ok": true,
				"error": "",
				"resultJson": JSON.stringify({
					"connected": true,
					"engine": "godot-runtime",
					"isPlaying": true,
					"harnessSeed": _seed,
					"port": HarnessPaths.RUNTIME_PORT,
				}),
			})
		_:
			_respond(peer, {
				"id": req_id,
				"ok": false,
				"error": "Unknown runtime method '%s'" % method,
				"resultJson": "{}",
			})


## State of the node a scenario waits for: { scene, node, property, value }.
func _ready_check(params: Dictionary) -> Dictionary:
	var root := get_tree().current_scene
	var out := {"scene": root != null, "node": false, "property": false, "value": null}
	var node := HarnessAnim.resolve_from_root(root, str(params.get("node", "")))
	if node == null:
		return out
	out["node"] = true
	var property := str(params.get("property", ""))
	if property != "" and property in node:
		out["property"] = true
		out["value"] = node.get(property)
	return out


func _capture(peer: StreamPeerTCP, req_id: String, params: Dictionary) -> void:
	var run_id := str(params.get("runId", HarnessPaths.new_run_id()))
	var image_path := str(params.get("imagePath", ""))
	if image_path == "":
		var dir := HarnessPaths.run_dir(run_id)
		DirAccess.make_dir_recursive_absolute(dir)
		image_path = dir.path_join("capture.png")

	var vp := get_viewport()
	var cap: Dictionary = await HarnessCapture.capture_viewport(vp, image_path)
	var root := get_tree().current_scene if get_tree() else null
	var camera = HarnessProbes.find_camera(root)
	var actors := HarnessProbes.collect_from_tree(root, camera)
	var violations: Array = HarnessHeuristics.evaluate_actors(actors)
	if not bool(cap.get("ok", false)):
		violations.append({
			"code": "capture_failed",
			"severity": "error",
			"message": str(cap.get("error", "")),
			"implicatedAssets": [],
		})
	var visible := 0
	for a in actors:
		if bool(a.get("visible", false)):
			visible += 1
	var payload := {
		"runId": run_id,
		"imagePath": HarnessPaths.to_slash(image_path) if bool(cap.get("ok", false)) else "",
		"cameraName": camera.name if camera else "",
		"width": int(cap.get("width", 0)),
		"height": int(cap.get("height", 0)),
		"actors": actors,
		"metrics": HarnessHeuristics.empty_metrics(actors.size(), visible),
		"violations": violations,
		"console": [],
	}
	HarnessReport.write_capture_sidecar(image_path.get_base_dir(), payload)
	_respond(peer, {
		"id": req_id,
		"ok": true,
		"error": "",
		"resultJson": JSON.stringify(payload),
	})


func _respond(peer: StreamPeerTCP, response: Dictionary) -> void:
	if peer == null or peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		return
	var body := JSON.stringify(response).to_utf8_buffer()
	var header := PackedByteArray()
	header.resize(4)
	header[0] = (body.size() >> 24) & 0xFF
	header[1] = (body.size() >> 16) & 0xFF
	header[2] = (body.size() >> 8) & 0xFF
	header[3] = body.size() & 0xFF
	peer.put_data(header)
	peer.put_data(body)
