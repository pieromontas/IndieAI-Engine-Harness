@tool
extends Node
## TCP length-prefixed JSON bridge for the Godot AI Harness (port 8789).

signal listening_changed(active: bool)

const HEADER_SIZE := 4
const HandlersScript = preload("res://addons/indieai_harness/handlers.gd")
const ScenarioScript = preload("res://addons/indieai_harness/scenario.gd")

var port: int = 8789
var console: RefCounted
var plugin: EditorPlugin = null

var _server: TCPServer = TCPServer.new()
var _clients: Array = [] # Array of {peer: StreamPeerTCP, buffer: PackedByteArray}
var _queue: Array = [] # pending requests
var _listening := false
var _last_run_id := ""
var _last_error := ""
var _deferred_busy := false
var _deferred_start_ms := 0
var _deferred_peer: StreamPeerTCP = null
var _deferred_request: Dictionary = {}
const DEFERRED_TIMEOUT_MS := 300_000 # hard cap: hung scenario/capture must not wedge the whole bridge


func setup(p: EditorPlugin, cons: RefCounted, listen_port: int = 8789) -> void:
	plugin = p
	console = cons
	port = listen_port


func get_port() -> int:
	return port


func is_listening() -> bool:
	return _listening


func client_count() -> int:
	return _clients.size()


func get_last_run_id() -> String:
	return _last_run_id


func set_last_run_id(id: String) -> void:
	_last_run_id = id


func get_last_error() -> String:
	return _last_error


func start() -> bool:
	stop()
	# Localhost only: the bridge has no authentication, so never fall back to "*".
	var err := _server.listen(port, "127.0.0.1")
	if err != OK:
		_last_error = "listen_failed_%d" % err
		_listening = false
		push_error("[AIHarness] Failed to listen on 127.0.0.1:%d (%s). Is another editor or program using the port?" % [port, error_string(err)])
		return false
	_listening = true
	_last_error = ""
	print("[AIHarness] Listening on 127.0.0.1:%d" % port)
	listening_changed.emit(true)
	set_process(true)
	return true


func stop() -> void:
	for c in _clients:
		var peer: StreamPeerTCP = c.get("peer")
		if peer:
			peer.disconnect_from_host()
	_clients.clear()
	if _server.is_listening():
		_server.stop()
	_listening = false
	listening_changed.emit(false)


func _process(_delta: float) -> void:
	if not _listening:
		return
	# Watchdog: if a deferred call (scenario/capture) has been running past the
	# hard cap, release the bridge so status/console/scene_dump keep working.
	# The stale coroutine is abandoned (its result is dropped on the floor).
	if _deferred_busy and _deferred_start_ms > 0 and Time.get_ticks_msec() - _deferred_start_ms > DEFERRED_TIMEOUT_MS:
		print("[AIHarness] Deferred '%s' exceeded %dms - releasing bridge watchdog" % [str(_deferred_request.get("method", "")), DEFERRED_TIMEOUT_MS])
		_deferred_busy = false
		_deferred_start_ms = 0
		_deferred_peer = null
		_deferred_request = {}
	_accept_new()
	_poll_clients()
	_drain_queue()


func _accept_new() -> void:
	while _server.is_connection_available():
		var peer := _server.take_connection()
		if peer:
			peer.set_no_delay(true)
			_clients.append({"peer": peer, "buffer": PackedByteArray()})
			print("[AIHarness] Client connected (%d)" % _clients.size())


func _poll_clients() -> void:
	var alive: Array = []
	for c in _clients:
		var peer: StreamPeerTCP = c["peer"]
		peer.poll()
		var st := peer.get_status()
		if st != StreamPeerTCP.STATUS_CONNECTED:
			continue
		var avail := peer.get_available_bytes()
		if avail > 0:
			var chunk: PackedByteArray = peer.get_data(avail)[1]
			var buf: PackedByteArray = c["buffer"]
			buf.append_array(chunk)
			c["buffer"] = buf
			_extract_frames(c)
		alive.append(c)
	_clients = alive


func _extract_frames(c: Dictionary) -> void:
	var buf: PackedByteArray = c["buffer"]
	while buf.size() >= HEADER_SIZE:
		var len := _read_u32be(buf, 0)
		if len <= 0 or len > 16 * 1024 * 1024:
			# Not a harness client (a web page can send HTTP here): drop the connection.
			c["buffer"] = PackedByteArray()
			c["peer"].disconnect_from_host()
			return
		if buf.size() < HEADER_SIZE + len:
			break
		var body := buf.slice(HEADER_SIZE, HEADER_SIZE + len)
		buf = buf.slice(HEADER_SIZE + len)
		c["buffer"] = buf
		var text := body.get_string_from_utf8()
		var parsed = JSON.parse_string(text)
		if typeof(parsed) != TYPE_DICTIONARY:
			_write_response(c["peer"], {"id": "", "ok": false, "error": "Invalid JSON", "resultJson": "{}"})
			continue
		_queue.append({"peer": c["peer"], "request": parsed})


## One request at a time: anything that talks to the game yields until it answers.
func _drain_queue() -> void:
	while not _deferred_busy and not _queue.is_empty():
		var item: Dictionary = _queue.pop_front()
		_deferred_busy = true
		_run_deferred(item["peer"], item["request"])


func _run_deferred(peer: StreamPeerTCP, request: Dictionary) -> void:
	var req_id := str(request.get("id", ""))
	var method := str(request.get("method", "")).strip_edges()
	var params := HandlersScript._params(request)
	var response: Dictionary
	if method == "capture":
		response = HandlersScript._ok(req_id, await HandlersScript._do_capture(params, self, plugin, console))
	elif method == "run_scenario":
		response = HandlersScript._ok(req_id, await ScenarioScript.run(params, self, plugin, console))
	else:
		response = await HandlersScript.dispatch(request, self, plugin, console)
	_deferred_busy = false
	_write_response(peer, response)


func complete_deferred(peer: StreamPeerTCP, response: Dictionary) -> void:
	_deferred_busy = false
	_write_response(peer, response)


func _write_response(peer: StreamPeerTCP, response: Dictionary) -> void:
	if peer == null or peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		return
	var body := JSON.stringify(response).to_utf8_buffer()
	var header := PackedByteArray()
	header.resize(4)
	_write_u32be(header, 0, body.size())
	peer.put_data(header)
	peer.put_data(body)


static func _read_u32be(buf: PackedByteArray, offset: int) -> int:
	return (buf[offset] << 24) | (buf[offset + 1] << 16) | (buf[offset + 2] << 8) | buf[offset + 3]


static func _write_u32be(buf: PackedByteArray, offset: int, value: int) -> void:
	buf[offset] = (value >> 24) & 0xFF
	buf[offset + 1] = (value >> 16) & 0xFF
	buf[offset + 2] = (value >> 8) & 0xFF
	buf[offset + 3] = value & 0xFF
