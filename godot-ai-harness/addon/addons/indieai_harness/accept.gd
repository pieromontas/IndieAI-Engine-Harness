@tool
extends RefCounted
class_name HarnessAccept

## Evaluate scenario accept[] checks against probe snapshots.
## Assert grammar: "<metric> <op> <number>"
## Metrics: aabb.height_m, aabb.width_m, aabb.depth_m, aabb.aspect,
##          screen.coverage_y, screen.coverage_x, screen.height, screen.width,
##          distance_m, min_y, floor_y


static func evaluate(accept_list: Array, labeled_actors: Dictionary, all_actors: Array = []) -> Dictionary:
	var checks: Array = []
	var all_pass := true
	if accept_list.is_empty():
		return {"passed": true, "checks": [], "verdict": "No accept checks — ran-only verdict"}

	for item in accept_list:
		if typeof(item) != TYPE_DICTIONARY:
			continue
		var check: Dictionary = item
		var probe_name := str(check.get("probe", check.get("node", "")))
		var assert_s := str(check.get("assert", "")).strip_edges()
		var on_beat := str(check.get("onBeat", check.get("on_beat", "")))
		var actors: Array = all_actors
		if on_beat != "" and labeled_actors.has(on_beat):
			actors = labeled_actors[on_beat]
		var actor := _find_probe(actors, probe_name)
		var result := {
			"id": str(check.get("id", "%s:%s" % [probe_name, assert_s])),
			"probe": probe_name,
			"assert": assert_s,
			"onBeat": on_beat,
			"pass": false,
			"got": null,
			"want": null,
			"message": "",
		}
		if actor.is_empty():
			result["message"] = "probe_not_found: %s" % probe_name
			all_pass = false
			checks.append(result)
			continue
		var parsed := _parse_assert(assert_s)
		if not bool(parsed.get("ok", false)):
			result["message"] = str(parsed.get("error", "bad_assert"))
			all_pass = false
			checks.append(result)
			continue
		var got := _metric_value(actor, str(parsed.get("metric", "")))
		var want := float(parsed.get("value", 0))
		var op := str(parsed.get("op", ">="))
		var passed := _compare(got, op, want)
		result["got"] = got
		result["want"] = want
		result["op"] = op
		result["pass"] = passed
		result["message"] = "%s %s %s (got %s)" % [parsed.get("metric"), op, str(want), str(got)]
		if not passed:
			all_pass = false
		checks.append(result)

	var verdict := "PASS — all accept checks ok" if all_pass else _fail_verdict(checks)
	return {"passed": all_pass, "checks": checks, "verdict": verdict}


static func _fail_verdict(checks: Array) -> String:
	for c in checks:
		if typeof(c) == TYPE_DICTIONARY and not bool(c.get("pass", false)):
			return "FAIL — %s" % str(c.get("message", c.get("id", "accept")))
	return "FAIL — accept checks"


static func _find_probe(actors: Array, name: String) -> Dictionary:
	if name == "":
		return {}
	var want := name.to_lower()
	for a in actors:
		if typeof(a) != TYPE_DICTIONARY:
			continue
		var d: Dictionary = a
		var n := str(d.get("name", "")).to_lower()
		var p := str(d.get("path", "")).to_lower()
		if n == want or p.ends_with("/" + want) or p.ends_with(want):
			return d
	return {}


static func _parse_assert(assert_s: String) -> Dictionary:
	var parts := assert_s.split(" ", false)
	if parts.size() < 3:
		return {"ok": false, "error": "assert needs '<metric> <op> <number>'"}
	var metric := str(parts[0]).to_lower()
	var op := str(parts[1])
	var value := float(parts[2])
	if op not in [">=", "<=", ">", "<", "==", "!="]:
		return {"ok": false, "error": "unsupported op: %s" % op}
	return {"ok": true, "metric": metric, "op": op, "value": value}


static func _metric_value(actor: Dictionary, metric: String) -> float:
	var m := metric.to_lower()
	var aabb: Dictionary = {}
	if typeof(actor.get("aabb", {})) == TYPE_DICTIONARY:
		aabb = actor.get("aabb")
	var rect: Dictionary = {}
	if typeof(actor.get("screenRect", {})) == TYPE_DICTIONARY:
		rect = actor.get("screenRect")
	var size: Dictionary = {}
	if typeof(aabb.get("size", {})) == TYPE_DICTIONARY:
		size = aabb.get("size")
	match m:
		"aabb.height_m", "height_m", "heightm":
			if actor.has("heightM"):
				return float(actor.get("heightM"))
			if aabb.has("heightM"):
				return float(aabb.get("heightM"))
			return float(size.get("y", 0))
		"aabb.width_m", "width_m", "widthm":
			if actor.has("widthM"):
				return float(actor.get("widthM"))
			if aabb.has("widthM"):
				return float(aabb.get("widthM"))
			return float(size.get("x", 0))
		"aabb.depth_m", "depth_m", "depthm":
			if actor.has("depthM"):
				return float(actor.get("depthM"))
			if aabb.has("depthM"):
				return float(aabb.get("depthM"))
			return float(size.get("z", 0))
		"aabb.aspect", "aspect":
			if actor.has("aspect"):
				return float(actor.get("aspect"))
			return float(aabb.get("aspect", 0))
		"screen.coverage_y", "coverage_y", "coveragey":
			return float(rect.get("coverageY", 0))
		"screen.coverage_x", "coverage_x", "coveragex":
			return float(rect.get("coverageX", 0))
		"screen.height":
			return float(rect.get("height", 0))
		"screen.width":
			return float(rect.get("width", 0))
		"distance_m", "distancem":
			return float(actor.get("distanceM", -1))
		"min_y", "miny":
			return float(actor.get("minY", 0))
		"floor_y", "floory":
			return float(actor.get("floorY", 0))
		_:
			return NAN


static func _compare(got: float, op: String, want: float) -> bool:
	if is_nan(got):
		return false
	match op:
		">=":
			return got >= want
		"<=":
			return got <= want
		">":
			return got > want
		"<":
			return got < want
		"==":
			return is_equal_approx(got, want)
		"!=":
			return not is_equal_approx(got, want)
		_:
			return false
