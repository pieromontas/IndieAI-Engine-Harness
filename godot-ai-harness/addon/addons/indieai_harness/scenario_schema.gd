@tool
extends RefCounted
## Checks scenario JSON before Play, so a misspelled key fails instead of being ignored.
## Keys starting with "_" are treated as comments.

const ROOT_KEYS := [
	"id", "name", "displayName", "description", "notes", "evidence", "scene",
	"defaultSeed", "seed", "waitFor", "failOnScriptErrors", "beats", "accept",
]
const WAIT_FOR_KEYS := ["node", "property", "equals", "timeout"]
const ACCEPT_KEYS := ["id", "probe", "node", "assert", "onBeat", "on_beat"]
const BEAT_COMMON_KEYS := ["type", "label", "detail"]
const ASSERT_ANIM_KEYS := [
	"node", "path", "clip", "clips", "clipAny", "clip_any",
	"minTime", "min_time", "maxTime", "max_time",
]
const INPUT_KEYS := [
	"action", "command", "actions", "also", "chord", "duration", "value", "pressed",
	"assertAnim", "assertAt", "assert_at", "assertClip", "assert_clip", "assertNode", "assert_node",
]
const POSE_KEYS := ["node", "path", "position", "yaw", "rotationY", "rotationDegrees"]
const LOOK_KEYS := ["node", "path", "target", "lookAt", "position", "pitch"]
const BEAT_KEYS := {
	"wait": ["duration"],
	"wait_frames": ["frames"],
	"input": INPUT_KEYS,
	"action": INPUT_KEYS,
	"anim_play": ["node", "path", "clip", "animation", "seek", "speedScale", "speed_scale"],
	"assert_anim": ASSERT_ANIM_KEYS,
	"capture": [],
	"look_at": LOOK_KEYS,
	"lookat": LOOK_KEYS,
	"set_pose": POSE_KEYS,
	"setpose": POSE_KEYS,
	"teleport": POSE_KEYS,
	"assert_probe": ["id", "probe", "node", "assert", "onBeat", "on_beat"],
}


## Problems found in the scenario, as messages. Empty when it is valid.
static func problems(data: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	_check_keys(out, "scenario", data, ROOT_KEYS)

	var scene := str(data.get("scene", ""))
	if scene != "" and not ResourceLoader.exists(scene):
		out.append("scenario: scene not found: %s" % scene)

	if data.has("waitFor"):
		var wait_for = data["waitFor"]
		if typeof(wait_for) != TYPE_DICTIONARY:
			out.append("waitFor: must be an object")
		else:
			_check_keys(out, "waitFor", wait_for, WAIT_FOR_KEYS)
			if str(wait_for.get("node", "")) == "":
				out.append("waitFor: needs 'node'")

	var labels: Array = []
	var beats = data.get("beats", [])
	if typeof(beats) != TYPE_ARRAY:
		out.append("beats: must be an array")
		beats = []
	for i in beats.size():
		var where := "beat %d" % i
		if typeof(beats[i]) != TYPE_DICTIONARY:
			out.append("%s: must be an object" % where)
			continue
		var beat: Dictionary = beats[i]
		var type := str(beat.get("type", "")).to_lower()
		if not BEAT_KEYS.has(type):
			out.append("%s: unknown type '%s' (use %s)" % [where, type, ", ".join(BEAT_KEYS.keys())])
			continue
		where += " (%s)" % type
		_check_keys(out, where, beat, BEAT_COMMON_KEYS + BEAT_KEYS[type])
		if type == "capture":
			labels.append(beat_label(beat, type))
		elif type in ["input", "action"]:
			_check_input(out, where, beat)

	var accept = data.get("accept", [])
	if typeof(accept) != TYPE_ARRAY:
		out.append("accept: must be an array")
		accept = []
	for i in accept.size():
		var where := "accept %d" % i
		if typeof(accept[i]) != TYPE_DICTIONARY:
			out.append("%s: must be an object" % where)
			continue
		_check_keys(out, where, accept[i], ACCEPT_KEYS)
		var on_beat := str(accept[i].get("onBeat", accept[i].get("on_beat", "")))
		if on_beat != "" and not labels.has(on_beat):
			out.append("%s: onBeat '%s' is not the label of a capture beat" % [where, on_beat])
	return out


static func beat_label(beat: Dictionary, type: String) -> String:
	return str(beat.get("label", beat.get("detail", type)))


## Every action the beat presses: `action`, `actions` and chord keys in `also`.
static func input_actions(beat: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var single := str(beat.get("action", beat.get("command", "")))
	if single != "":
		out.append(single)
	for key in ["actions", "also", "chord"]:
		var extra = beat.get(key, [])
		if extra is Array:
			for a in extra:
				if str(a) != "" and not out.has(str(a)):
					out.append(str(a))
	return out


static func input_duration(beat: Dictionary) -> float:
	return float(beat.get("duration", 0.0 if beat.has("pressed") else 0.2))


## Animation check to run while the input is held, or {} when the beat has none.
static func input_assert(beat: Dictionary) -> Dictionary:
	var spec := {}
	if typeof(beat.get("assertAnim")) == TYPE_DICTIONARY:
		spec = (beat["assertAnim"] as Dictionary).duplicate()
	else:
		var clip := str(beat.get("assertClip", beat.get("assert_clip", "")))
		if clip == "":
			return {}
		spec = {"clip": clip, "node": str(beat.get("assertNode", beat.get("assert_node", "Player")))}
	if not spec.has("node") and not spec.has("path"):
		spec["node"] = "Player"
	# The controller returns to idle once the input ends, so default to mid-hold.
	spec["at"] = float(spec.get("at", beat.get("assertAt", beat.get("assert_at", input_duration(beat) * 0.5))))
	return spec


static func _check_input(out: PackedStringArray, where: String, beat: Dictionary) -> void:
	for key in ["actions", "also", "chord"]:
		if beat.has(key) and not beat[key] is Array:
			out.append("%s: '%s' must be an array" % [where, key])
	if input_actions(beat).is_empty():
		out.append("%s: needs 'action' or 'actions'" % where)
	if beat.has("assertAnim"):
		if typeof(beat["assertAnim"]) != TYPE_DICTIONARY:
			out.append("%s: assertAnim must be an object" % where)
			return
		_check_keys(out, where + " assertAnim", beat["assertAnim"], ASSERT_ANIM_KEYS + ["at"])
	var spec := input_assert(beat)
	if not spec.is_empty() and float(spec["at"]) > input_duration(beat):
		out.append("%s: the animation check is after the input ends" % where)


static func _check_keys(out: PackedStringArray, where: String, dict: Dictionary, allowed: Array) -> void:
	for key in dict:
		if not allowed.has(key) and not str(key).begins_with("_"):
			out.append("%s: unknown key '%s' (allowed: %s)" % [where, key, ", ".join(allowed)])
