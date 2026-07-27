extends Node
## Autoload: runs inside the *game* process during Play. Listens on 8790 for capture/input.

const HEADER_SIZE := 4

var _server: TCPServer = TCPServer.new()
var _clients: Array = []
var _input: HarnessInputQueue
var _listening := false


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


func _process(_delta: float) -> void:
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
			c["buffer"] = PackedByteArray()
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
			if _input:
				_input.queue_action(action, duration, value)
			_respond(peer, {
				"id": req_id,
				"ok": true,
				"error": "",
				"resultJson": JSON.stringify({"queued": true, "action": action, "duration": duration}),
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
