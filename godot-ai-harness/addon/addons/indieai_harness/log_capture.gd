@tool
extends Logger
## Forwards engine errors, warnings and prints to a sink as console entries.
##
## Needs Godot 4.5+ (Logger). Load it behind OS.has_method("add_logger") and never
## preload it: older versions cannot parse this file.

const REPEAT_KEYS_MAX := 1000

## Called with one entry Dictionary. May run on any thread.
var sink: Callable
var source := "game"
## False keeps plain print() output out of the sink.
var capture_messages := true

var _mutex := Mutex.new()
var _busy := false
var _repeats: Dictionary = {}


func _log_error(
	function: String,
	file: String,
	line: int,
	code: String,
	rationale: String,
	_editor_notify: bool,
	error_type: int,
	script_backtraces: Array[ScriptBacktrace],
) -> void:
	var type := "Error"
	var kind := "engine"
	match error_type:
		ERROR_TYPE_WARNING:
			type = "Warning"
		ERROR_TYPE_SCRIPT:
			kind = "script"
		ERROR_TYPE_SHADER:
			kind = "shader"
	var stack := ""
	for bt in script_backtraces:
		if bt != null and not bt.is_empty():
			stack = bt.format()
			break
	var text := rationale if rationale != "" else code
	# push_error()/push_warning() report an engine .cpp location; the stack has the useful one.
	if file.begins_with("res://"):
		text = "%s (%s:%d in %s)" % [text, file, line, function]
	_emit(type, kind, text, stack)


func _log_message(message: String, error: bool) -> void:
	if not error and not capture_messages:
		return
	var text := message.strip_edges()
	if text != "":
		_emit("Error" if error else "Log", "stderr" if error else "print", text, "")


func _emit(type: String, kind: String, message: String, stack: String) -> void:
	_mutex.lock()
	# The mutex is recursive, so _busy stops a sink that logs from looping back in here.
	if not _busy and sink.is_valid():
		_busy = true
		var key := "%s|%s|%s" % [type, message, stack]
		if _repeats.size() >= REPEAT_KEYS_MAX:
			_repeats.clear()
		var count := int(_repeats.get(key, 0)) + 1
		_repeats[key] = count
		# An error raised every frame is reported at 1, 10, 100, ... occurrences.
		if type == "Log" or _is_power_of_ten(count):
			sink.call({
				"type": type,
				"kind": kind,
				"source": source,
				"message": message if count == 1 or type == "Log" else "%s [x%d]" % [message, count],
				"stackTrace": stack,
				"count": count if type != "Log" else 1,
				"timestamp": Time.get_unix_time_from_system(),
			})
		_busy = false
	_mutex.unlock()


static func _is_power_of_ten(n: int) -> bool:
	while n >= 10 and n % 10 == 0:
		n /= 10
	return n == 1
