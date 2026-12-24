@tool
extends RefCounted
## Log of the running game, shared between processes as AIHarness/runs/game_log.jsonl.
##
## The game appends, the editor reads. A file (rather than the 8790 socket) keeps the
## log readable after Play stops, after a crash, and when the runtime never came up.

const MAX_PRINT_LINES := 2000
const MAX_LINES := 4000
const MAX_PENDING := 500

var _mutex := Mutex.new()
var _pending: PackedStringArray = []
var _lines := 0


static func path() -> String:
	return HarnessPaths.runs_dir().path_join("game_log.jsonl")


static func clear() -> void:
	if FileAccess.file_exists(path()):
		DirAccess.remove_absolute(path())


## Entries at or above `severity`, logged at or after `since` (unix seconds).
static func read(severity: String = "Warning", since: float = 0.0) -> Array:
	var out: Array = []
	if not FileAccess.file_exists(path()):
		return out
	# The editor opens files exclusively, so this can collide with a write by the game.
	var f: FileAccess = null
	for attempt in 10:
		f = FileAccess.open(path(), FileAccess.READ)
		if f != null:
			break
		OS.delay_msec(5)
	if f == null:
		return out
	var min_rank := HarnessConsoleBuffer.rank(severity)
	while not f.eof_reached():
		var line := f.get_line()
		if line == "":
			continue
		var entry = JSON.parse_string(line)
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		if float(entry.get("timestamp", 0)) < since:
			continue
		if HarnessConsoleBuffer.rank(str(entry.get("type", "Log"))) >= min_rank:
			out.append(entry)
	return out


## Sink for log_capture.gd. Problems are written at once; prints wait for flush().
func add(entry: Dictionary) -> void:
	var is_print := str(entry.get("type", "Log")) == "Log"
	_mutex.lock()
	if _lines < (MAX_PRINT_LINES if is_print else MAX_LINES) and _pending.size() < MAX_PENDING:
		_lines += 1
		_pending.append(JSON.stringify(entry))
	if not is_print:
		_write_pending()
	_mutex.unlock()


func flush() -> void:
	_mutex.lock()
	_write_pending()
	_mutex.unlock()


func _write_pending() -> void:
	if _pending.is_empty():
		return
	var p := path()
	var mode := FileAccess.READ_WRITE if FileAccess.file_exists(p) else FileAccess.WRITE
	var f := FileAccess.open(p, mode)
	if f == null:
		return # Busy: kept in _pending for the next write.
	f.seek_end()
	for line in _pending:
		f.store_line(line)
	f.close()
	_pending.clear()
