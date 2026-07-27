extends Node
class_name HarnessProbeMarker

## Optional marker: add this script (or put the node in group HarnessProbe).

@export var probe_id: String = ""
@export var floor_y: float = -50.0
@export var critical: bool = true


func _ready() -> void:
	add_to_group(HarnessPaths.PROBE_GROUP)
	if probe_id != "":
		set_meta("harness_probe_id", probe_id)
	set_meta("harness_probe", true)
	set_meta("harness_floor_y", floor_y)
