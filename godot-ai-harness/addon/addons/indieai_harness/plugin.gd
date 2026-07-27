@tool
extends EditorPlugin

const AUTOLOAD_NAME := "IndieAIHarnessRuntime"
const AUTOLOAD_PATH := "res://addons/indieai_harness/harness_runtime.gd"
const PathsScript = preload("res://addons/indieai_harness/paths.gd")
const ConsoleScript = preload("res://addons/indieai_harness/console_buffer.gd")
const BridgeScript = preload("res://addons/indieai_harness/bridge.gd")

var _bridge: Node
var _console: RefCounted
var _log_hooked := false


func _enter_tree() -> void:
	print("[AIHarness] Plugin _enter_tree …")
	# Defer so class_name / filesystem finish settling after enable.
	call_deferred("_boot")


func _boot() -> void:
	if _bridge != null and is_instance_valid(_bridge):
		return
	var port: int = 8789
	if PathsScript:
		port = int(PathsScript.DEFAULT_PORT)
		PathsScript.ensure_dirs()

	_console = ConsoleScript.new()
	_hook_logger()

	# Autoload for Play-mode runtime (8790). Ignore if already present.
	if not ProjectSettings.has_setting("autoload/%s" % AUTOLOAD_NAME):
		add_autoload_singleton(AUTOLOAD_NAME, AUTOLOAD_PATH)
		print("[AIHarness] Registered autoload %s" % AUTOLOAD_NAME)

	_bridge = BridgeScript.new()
	_bridge.name = "IndieAIHarnessBridge"
	_bridge.setup(self, _console, port)
	add_child(_bridge)
	var ok: bool = _bridge.start()
	if not ok:
		push_error("[AIHarness] Bridge failed to listen: %s" % str(_bridge.get_last_error()))
	else:
		print("[AIHarness] Listening on 127.0.0.1:%d (Play runtime port %d)" % [
			port, int(PathsScript.RUNTIME_PORT) if PathsScript else 8790
		])

	if not _has_tool_menu():
		add_tool_menu_item("AI Harness Status", _on_status_menu)


func _has_tool_menu() -> bool:
	# Best-effort; Godot has no query API. Always try add once per enter.
	return false


func _exit_tree() -> void:
	remove_tool_menu_item("AI Harness Status")
	if _bridge and is_instance_valid(_bridge):
		_bridge.stop()
		_bridge.queue_free()
		_bridge = null


func _on_status_menu() -> void:
	var playing := get_editor_interface().is_playing_scene()
	var listening := false
	var port := 8789
	var clients := 0
	var last_run := ""
	if _bridge and is_instance_valid(_bridge):
		listening = _bridge.is_listening()
		port = _bridge.get_port()
		clients = _bridge.client_count()
		last_run = _bridge.get_last_run_id()
		if not listening:
			print("[AIHarness] Not listening — retrying start()…")
			_bridge.start()
			listening = _bridge.is_listening()
	var msg := "[AIHarness] Listening=%s port=%d clients=%d playing=%s lastRun=%s" % [
		str(listening), port, clients, str(playing), last_run,
	]
	print(msg)
	if _console and _console.has_method("push"):
		_console.push("Log", msg)


func _hook_logger() -> void:
	if _log_hooked or _console == null:
		return
	_log_hooked = true
	if _console.has_method("push"):
		_console.push("Log", "[AIHarness] Console buffer ready")
