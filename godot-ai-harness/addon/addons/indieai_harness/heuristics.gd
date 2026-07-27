@tool
extends RefCounted
class_name HarnessHeuristics


static func evaluate_actors(actors: Array, floor_y: float = -50.0) -> Array:
	var violations: Array = []
	for a in actors:
		if typeof(a) != TYPE_DICTIONARY:
			continue
		var d: Dictionary = a
		if bool(d.get("hasNaN", false)):
			violations.append({
				"code": "nan_transform",
				"severity": "error",
				"message": "NaN transform on %s" % str(d.get("path", d.get("name", "?"))),
				"implicatedAssets": [str(d.get("path", ""))],
			})
		var pos: Dictionary = d.get("position", {})
		var y := float(pos.get("y", 0))
		if y < floor_y:
			violations.append({
				"code": "below_floor",
				"severity": "error",
				"message": "%s below floor (y=%.2f)" % [str(d.get("name", "?")), y],
				"implicatedAssets": [str(d.get("path", ""))],
			})
		var rect: Dictionary = d.get("screenRect", {})
		var w := float(rect.get("width", 0))
		var h := float(rect.get("height", 0))
		if bool(d.get("visible", true)) and (w <= 0 or h <= 0):
			violations.append({
				"code": "offscreen",
				"severity": "warning",
				"message": "%s has empty screen rect" % str(d.get("name", "?")),
				"implicatedAssets": [str(d.get("path", ""))],
			})
	return violations


static func empty_metrics(probe_count: int = 0, visible: int = 0) -> Dictionary:
	return {
		"meanLuminance": -1.0,
		"magentaRatio": -1.0,
		"frameTimeMs": 1000.0 / maxf(Engine.get_frames_per_second(), 1.0),
		"drawCalls": -1,
		"triangles": -1,
		"probeCount": probe_count,
		"visibleProbes": visible,
	}
