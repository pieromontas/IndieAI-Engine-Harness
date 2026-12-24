@tool
extends RefCounted
class_name HarnessMemory

## Project-local AIHarness/project.json — facts agents should not re-learn each session.


static func default_data() -> Dictionary:
	return {
		"version": 1,
		"world": {
			"mainScene": "",
			"floorY": 0.0,
			"snapToGround": true,
		},
		"tuning": {
			"playerTargetHeight": 1.85,
			"monsterScaleRange": [0.8, 1.2],
		},
		"probes": {
			"roles": {},
			"playerBuriedSlack": 0.6,
			"landmarkMinAspect": 0.85,
			"landmarkMinHeightM": 30.0,
		},
		"assets": {},
		"animation": {
			"playerNode": "Player",
			"clipMap": {
				"idle": "",
				"walk": "",
				"run": "",
				"attack": "",
				"dodge": "",
				"hit": "",
				"death": "",
			},
			"defaults": {
				"walkSpeedScale": 1.0,
				"xfade": 0.12,
				"attackHitNormalized": 0.35,
			},
		},
		"lessons": [],
	}


static func load_data() -> Dictionary:
	HarnessPaths.ensure_dirs()
	var path := HarnessPaths.memory_path()
	if not FileAccess.file_exists(path):
		var fresh := default_data()
		save(fresh)
		return fresh
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return default_data()
	var parsed = JSON.parse_string(f.get_as_text())
	if typeof(parsed) != TYPE_DICTIONARY:
		return default_data()
	return _merge_dicts(default_data(), parsed as Dictionary)


static func save(data: Dictionary) -> bool:
	HarnessPaths.ensure_dirs()
	var path := HarnessPaths.memory_path()
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_error("[AIHarness] Failed to write memory: %s" % path)
		return false
	f.store_string(JSON.stringify(data, "\t"))
	return true


static func get_summary() -> Dictionary:
	var data := load_data()
	var world: Dictionary = data.get("world", {})
	var tuning: Dictionary = data.get("tuning", {})
	var anim: Dictionary = data.get("animation", {})
	var assets: Dictionary = data.get("assets", {})
	var lessons: Array = data.get("lessons", [])
	var hot_lessons: Array = []
	for L in lessons:
		if typeof(L) != TYPE_DICTIONARY:
			continue
		if int(L.get("seenCount", 0)) >= 2:
			hot_lessons.append(L)
	return {
		"path": HarnessPaths.to_slash(HarnessPaths.memory_path()),
		"version": int(data.get("version", 1)),
		"world": world,
		"tuning": tuning,
		"animation": {
			"playerNode": anim.get("playerNode", "Player"),
			"clipMap": anim.get("clipMap", {}),
			"defaults": anim.get("defaults", {}),
		},
		"assetCount": assets.size(),
		"lessonCount": lessons.size(),
		"hotLessons": hot_lessons,
		"lessons": lessons,
	}


static func get_section(section: String) -> Dictionary:
	var data := load_data()
	var key := section.strip_edges().to_lower()
	if key == "" or key == "summary":
		return get_summary()
	if not data.has(key):
		return {"ok": false, "error": "unknown_section: %s" % section, "sections": ["world", "tuning", "probes", "assets", "animation", "lessons"]}
	return {"ok": true, "section": key, "data": data[key]}


static func merge(patch: Dictionary) -> Dictionary:
	var data := load_data()
	data = _merge_dicts(data, patch)
	data["version"] = int(data.get("version", 1))
	save(data)
	return {"ok": true, "path": HarnessPaths.to_slash(HarnessPaths.memory_path()), "data": get_summary()}


static func record_lesson(code: String, message: String) -> Dictionary:
	var data := load_data()
	var lessons: Array = data.get("lessons", [])
	var found := false
	for i in lessons.size():
		var L = lessons[i]
		if typeof(L) != TYPE_DICTIONARY:
			continue
		if str(L.get("code", "")) == code:
			L["seenCount"] = int(L.get("seenCount", 0)) + 1
			if message != "":
				L["message"] = message
			lessons[i] = L
			found = true
			break
	if not found:
		lessons.append({"code": code, "message": message, "seenCount": 1})
	data["lessons"] = lessons
	save(data)
	return {"ok": true, "code": code, "lessons": lessons}


static func record_asset_ok(res_path: String, info: Dictionary) -> Dictionary:
	var data := load_data()
	var assets: Dictionary = data.get("assets", {})
	var prev: Dictionary = assets.get(res_path, {}) if assets.has(res_path) else {}
	var merged := _merge_dicts(prev, info)
	assets[res_path] = merged
	data["assets"] = assets
	save(data)
	return {"ok": true, "resPath": res_path, "data": merged}


static func floor_y() -> float:
	var world: Dictionary = load_data().get("world", {})
	return float(world.get("floorY", 0.0))


static func clip_map() -> Dictionary:
	var anim: Dictionary = load_data().get("animation", {})
	var raw: Variant = anim.get("clipMap", {})
	if typeof(raw) != TYPE_DICTIONARY:
		return {}
	var out: Dictionary = {}
	for k in (raw as Dictionary).keys():
		out[str(k).to_lower()] = str((raw as Dictionary)[k])
	return out


static func snap_to_ground_default() -> bool:
	var world: Dictionary = load_data().get("world", {})
	return bool(world.get("snapToGround", true))


static func probe_role(node_name: String) -> String:
	var probes: Dictionary = load_data().get("probes", {})
	var roles: Dictionary = probes.get("roles", {}) if typeof(probes.get("roles", {})) == TYPE_DICTIONARY else {}
	if roles.has(node_name):
		return str(roles.get(node_name)).to_lower()
	return ""


static func player_buried_slack() -> float:
	var probes: Dictionary = load_data().get("probes", {})
	return float(probes.get("playerBuriedSlack", 0.6))


static func landmark_min_aspect() -> float:
	var probes: Dictionary = load_data().get("probes", {})
	return float(probes.get("landmarkMinAspect", 0.85))


static func landmark_min_height_m() -> float:
	var probes: Dictionary = load_data().get("probes", {})
	return float(probes.get("landmarkMinHeightM", 30.0))


static func _merge_dicts(base: Dictionary, patch: Dictionary) -> Dictionary:
	var out := base.duplicate(true)
	for k in patch.keys():
		var pk = patch[k]
		if out.has(k) and typeof(out[k]) == TYPE_DICTIONARY and typeof(pk) == TYPE_DICTIONARY:
			out[k] = _merge_dicts(out[k] as Dictionary, pk as Dictionary)
		else:
			out[k] = pk
	return out
