@tool
extends RefCounted
class_name HarnessPaths

## Project-relative artifact roots under res://../AIHarness or user project folder.

const ROOT_DIR_NAME := "AIHarness"
const PROBE_GROUP := "HarnessProbe"
const DEFAULT_PORT := 8789
const RUNTIME_PORT := 8790
## Set by the editor around a harness launch; the game inherits it and seeds itself.
const SEED_ENV := "INDIEAI_HARNESS_SEED"


static func project_root() -> String:
	return ProjectSettings.globalize_path("res://").trim_suffix("/").trim_suffix("\\")


static func harness_root() -> String:
	return project_root().path_join(ROOT_DIR_NAME)


static func scenarios_dir() -> String:
	return harness_root().path_join("scenarios")


static func runs_dir() -> String:
	return harness_root().path_join("runs")


static func baselines_dir() -> String:
	return harness_root().path_join("baselines")


static func memory_path() -> String:
	return harness_root().path_join("project.json")


static func ensure_dirs() -> void:
	for d in [harness_root(), scenarios_dir(), runs_dir(), baselines_dir()]:
		DirAccess.make_dir_recursive_absolute(d)


static func new_run_id() -> String:
	return "run-%s-%d" % [Time.get_datetime_string_from_system().replace(":", ""), Time.get_ticks_usec() % 10000]


static func run_dir(run_id: String) -> String:
	return runs_dir().path_join(run_id)


static func baseline_path(name: String) -> String:
	var n := name
	if not n.ends_with(".png"):
		n += ".png"
	return baselines_dir().path_join(n)


static func to_slash(p: String) -> String:
	return p.replace("\\", "/")
