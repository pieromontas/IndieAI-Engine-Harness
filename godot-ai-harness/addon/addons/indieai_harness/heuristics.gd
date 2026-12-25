@tool
extends RefCounted
class_name HarnessHeuristics

const SNAP_EPS := 0.05
const PLAYER_BURIED_SLACK := 0.6
const CATASTROPHIC_FLOOR := -50.0
const LANDMARK_MIN_ASPECT := 0.85
const LANDMARK_MIN_HEIGHT_M := 30.0
const LANDMARK_MIN_COVERAGE_Y := 0.05


static func evaluate_actors(actors: Array, floor_y: float = NAN) -> Array:
	var violations: Array = []
	var default_floor := floor_y
	if is_nan(default_floor):
		default_floor = HarnessMemory.floor_y()
	var player_slack := HarnessMemory.player_buried_slack()

	for a in actors:
		if typeof(a) != TYPE_DICTIONARY:
			continue
		var d: Dictionary = a
		var path := str(d.get("path", d.get("name", "?")))
		var name := str(d.get("name", "?"))
		var role := str(d.get("role", "prop")).to_lower()

		# Debug probes never fail the run.
		if role == "debug":
			continue

		if bool(d.get("hasNaN", false)):
			violations.append({
				"code": "nan_transform",
				"severity": "error",
				"message": "NaN transform on %s" % path,
				"implicatedAssets": [path],
				"role": role,
			})

		var actor_floor := default_floor
		if d.has("floorY"):
			actor_floor = float(d.get("floorY"))

		var pos: Dictionary = d.get("position", {})
		var y := float(pos.get("y", 0))
		if y < CATASTROPHIC_FLOOR:
			violations.append({
				"code": "below_floor",
				"severity": "error",
				"message": "%s below catastrophic floor (y=%.2f)" % [name, y],
				"implicatedAssets": [path],
				"role": role,
			})

		var min_y = d.get("minY", null)
		if min_y == null and d.has("aabb"):
			var aabb = d.get("aabb")
			if typeof(aabb) == TYPE_DICTIONARY and aabb.has("minY"):
				min_y = aabb.get("minY")
		if min_y != null and role != "landmark":
			var my := float(min_y)
			var slack := player_slack if role == "player" else SNAP_EPS
			if my > actor_floor + slack:
				violations.append({
					"code": "floating",
					"severity": "warning",
					"message": "%s floating (minY=%.3f floorY=%.3f)" % [name, my, actor_floor],
					"implicatedAssets": [path],
					"role": role,
				})
				HarnessMemory.record_lesson("floating_y_zero", "Use snapToGround or adjust Y so AABB minY ~= floorY")
			elif my < actor_floor - slack:
				# Player foot-offset noise (±0.5m) is common; only warn outside slack.
				violations.append({
					"code": "buried",
					"severity": "warning",
					"message": "%s buried (minY=%.3f floorY=%.3f)" % [name, my, actor_floor],
					"implicatedAssets": [path],
					"role": role,
				})
				HarnessMemory.record_lesson("buried_below_floor", "Raise Y or snapToGround so AABB minY ~= floorY")

		var rect: Dictionary = d.get("screenRect", {})
		var w := float(rect.get("width", 0))
		var h := float(rect.get("height", 0))
		var cov_y := float(rect.get("coverageY", 0))
		var projected := bool(rect.get("projected", false))

		# Offscreen: only for critical non-landmark actors that claim visibility.
		if role == "player" and bool(d.get("visible", true)) and projected and (w <= 0 or h <= 0):
			violations.append({
				"code": "offscreen",
				"severity": "warning",
				"message": "%s has empty screen rect" % name,
				"implicatedAssets": [path],
				"role": role,
			})

		if role == "landmark":
			violations.append_array(_evaluate_landmark(d))

		# Skinned critical probe with no clips
		var critical := bool(d.get("critical", true))
		var skinned := bool(d.get("skinned", false))
		var clips = d.get("clipList", [])
		var clip_empty := true
		if clips is Array and (clips as Array).size() > 0:
			clip_empty = false
		if critical and skinned and clip_empty and role == "player":
			violations.append({
				"code": "anim_missing",
				"severity": "warning",
				"message": "%s is skinned but has no AnimationPlayer clips" % name,
				"implicatedAssets": [path],
				"role": role,
			})

	return violations


static func _evaluate_landmark(d: Dictionary) -> Array:
	var violations: Array = []
	var path := str(d.get("path", d.get("name", "?")))
	var name := str(d.get("name", "?"))
	var height_m := float(d.get("heightM", 0))
	var aspect := float(d.get("aspect", 0))
	var rect: Dictionary = d.get("screenRect", {})
	var cov_y := float(rect.get("coverageY", 0))
	var projected := bool(rect.get("projected", false))
	var min_aspect := HarnessMemory.landmark_min_aspect()
	var min_height := HarnessMemory.landmark_min_height_m()

	if height_m > 0.01 and height_m < min_height:
		violations.append({
			"code": "landmark_too_short",
			"severity": "warning",
			"message": "%s height %.1fm < %.1fm — reads as prop, not landmark" % [name, height_m, min_height],
			"implicatedAssets": [path],
			"role": "landmark",
			"got": height_m,
			"want": min_height,
		})
		HarnessMemory.record_lesson(
			"landmark_too_short",
			"Landmark AABB height_m must be >= %.1f (wide pyramid, not rock stack)." % min_height
		)

	if height_m > 0.01 and aspect > 0.0 and aspect < min_aspect:
		violations.append({
			"code": "landmark_too_thin",
			"severity": "warning",
			"message": "%s aspect %.2f < %.2f — pillar/totem silhouette, not a mountain" % [name, aspect, min_aspect],
			"implicatedAssets": [path],
			"role": "landmark",
			"got": aspect,
			"want": min_aspect,
		})
		HarnessMemory.record_lesson(
			"landmark_too_thin",
			"Landmark footprint/height aspect must be >= %.2f (wide base)." % min_aspect
		)

	# Only when we successfully projected and it's supposed to be in view.
	if projected and cov_y < LANDMARK_MIN_COVERAGE_Y and bool(d.get("visible", true)):
		# Soft: may be behind camera during approach; accept[] should gate camp beats.
		if float(d.get("distanceM", -1)) > 0.0 and float(d.get("distanceM", -1)) < 200.0:
			violations.append({
				"code": "landmark_offscreen",
				"severity": "warning",
				"message": "%s screen coverageY %.3f < %.3f — not framing landmark" % [name, cov_y, LANDMARK_MIN_COVERAGE_Y],
				"implicatedAssets": [path],
				"role": "landmark",
				"got": cov_y,
				"want": LANDMARK_MIN_COVERAGE_Y,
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
