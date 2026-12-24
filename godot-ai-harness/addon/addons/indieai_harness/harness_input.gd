extends Node
class_name HarnessInputQueue

## Queues synthetic input for the playing scene.

var _pending: Array = []


func queue_action(action: String, duration: float = 0.2, value: float = 1.0) -> void:
	_pending.append({
		"action": action,
		"duration": duration,
		"value": value,
		"remaining": duration,
		"pressed": false,
	})


func can_press(action: String) -> bool:
	return InputMap.has_action(action) or _key_from_name(action) != KEY_NONE


## Press or release without a timer; the action stays held until it is released.
func set_pressed(action: String, pressed: bool, value: float = 1.0) -> void:
	if pressed:
		_press(action, value)
	else:
		_release(action)


func _process(delta: float) -> void:
	if _pending.is_empty():
		return
	var keep: Array = []
	for item in _pending:
		var d: Dictionary = item
		if not bool(d.get("pressed", false)):
			_press(str(d.get("action", "")), float(d.get("value", 1.0)))
			d["pressed"] = true
		d["remaining"] = float(d.get("remaining", 0)) - delta
		if float(d["remaining"]) <= 0:
			_release(str(d.get("action", "")))
		else:
			keep.append(d)
	_pending = keep


func _press(action: String, value: float) -> void:
	if action == "":
		return
	if InputMap.has_action(action):
		Input.action_press(action, value)
		var ev := InputEventAction.new()
		ev.action = action
		ev.pressed = true
		ev.strength = value
		Input.parse_input_event(ev)
		return
	# Treat as physical key name if possible
	var key := _key_from_name(action)
	if key != KEY_NONE:
		var ke := InputEventKey.new()
		ke.keycode = key
		ke.physical_keycode = key
		ke.pressed = true
		Input.parse_input_event(ke)


func _release(action: String) -> void:
	if action == "":
		return
	if InputMap.has_action(action):
		Input.action_release(action)
		var ev := InputEventAction.new()
		ev.action = action
		ev.pressed = false
		Input.parse_input_event(ev)
		return
	var key := _key_from_name(action)
	if key != KEY_NONE:
		var ke := InputEventKey.new()
		ke.keycode = key
		ke.physical_keycode = key
		ke.pressed = false
		Input.parse_input_event(ke)


func _key_from_name(name: String) -> Key:
	var upper := name.to_upper()
	if upper.length() == 1:
		var c := upper.unicode_at(0)
		if c >= 65 and c <= 90:
			return c as Key
	match upper:
		"SPACE", "JUMP":
			return KEY_SPACE
		"ENTER", "RETURN":
			return KEY_ENTER
		"ESCAPE", "ESC":
			return KEY_ESCAPE
		"LEFT":
			return KEY_LEFT
		"RIGHT":
			return KEY_RIGHT
		"UP":
			return KEY_UP
		"DOWN":
			return KEY_DOWN
		"SHIFT", "SPRINT":
			return KEY_SHIFT
		"CTRL", "CONTROL":
			return KEY_CTRL
		"ALT":
			return KEY_ALT
		_:
			return KEY_NONE
