@tool
extends RefCounted
class_name HarnessConsoleBuffer

## Ring buffer of editor/runtime log lines for console MCP reads.

const MAX_ENTRIES := 500

var _entries: Array = []
var _mutex := Mutex.new()


func push(type: String, message: String, stack: String = "") -> void:
	push_entry({
		"type": type,
		"source": "editor",
		"message": message,
		"stackTrace": stack,
		"timestamp": Time.get_unix_time_from_system(),
	})


func push_entry(entry: Dictionary) -> void:
	_mutex.lock()
	_entries.append(entry)
	while _entries.size() > MAX_ENTRIES:
		_entries.pop_front()
	_mutex.unlock()


func snapshot(severity: String = "Warning", since: float = 0.0) -> Array:
	var min_rank := rank(severity)
	var out: Array = []
	_mutex.lock()
	for e in _entries:
		if float(e.get("timestamp", 0)) < since:
			continue
		if rank(str(e.get("type", "Log"))) < min_rank:
			continue
		out.append(e)
	_mutex.unlock()
	return out


static func rank(sev: String) -> int:
	match sev:
		"Log", "Print", "Info":
			return 0
		"Warning":
			return 1
		"Error":
			return 2
		"Fatal", "Critical":
			return 3
		_:
			return 0
