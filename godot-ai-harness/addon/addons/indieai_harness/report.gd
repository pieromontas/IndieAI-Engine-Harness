@tool
extends RefCounted
class_name HarnessReport


static func write_json(path: String, data: Dictionary) -> void:
	var dir := path.get_base_dir()
	DirAccess.make_dir_recursive_absolute(dir)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_error("[AIHarness] Failed to write report: %s" % path)
		return
	f.store_string(JSON.stringify(data, "\t"))
	f.close()


static func write_capture_sidecar(run_dir: String, payload: Dictionary) -> void:
	write_json(run_dir.path_join("capture.json"), payload)
