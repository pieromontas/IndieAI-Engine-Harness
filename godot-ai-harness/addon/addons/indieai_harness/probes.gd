@tool
extends RefCounted
class_name HarnessProbes

const GROUP := "HarnessProbe"


static func collect_from_tree(root: Node, camera: Node = null) -> Array:
	var actors: Array = []
	if root == null:
		return actors
	var nodes: Array = []
	# Prefer tree group when running in Play; always walk edited-scene roots.
	if root.is_inside_tree() and root.get_tree():
		for n in root.get_tree().get_nodes_in_group(GROUP):
			if root.is_ancestor_of(n) or n == root:
				nodes.append(n)
	if nodes.is_empty():
		_walk(root, nodes)
	for n in nodes:
		if n is Node:
			actors.append(describe_node(n as Node, camera))
	return actors


static func _walk(node: Node, out: Array) -> void:
	if node.is_in_group(GROUP) or node.has_meta("harness_probe"):
		out.append(node)
	for c in node.get_children():
		_walk(c, out)


static func describe_node(node: Node, camera: Node = null) -> Dictionary:
	var pos := Vector3.ZERO
	var rot := Vector3.ZERO
	var has_nan := false
	var visible := true
	var screen := {"x": 0, "y": 0, "width": 0, "height": 0}

	if node is Node3D:
		var n3 := node as Node3D
		pos = n3.global_position
		rot = n3.global_rotation_degrees
		has_nan = _vec_nan(pos) or _vec_nan(rot)
		visible = n3.is_visible_in_tree()
		if camera is Camera3D and (camera as Camera3D).is_position_in_frustum(pos):
			var sp: Vector2 = (camera as Camera3D).unproject_position(pos)
			screen = {"x": sp.x, "y": sp.y, "width": 32, "height": 32}
	elif node is Node2D:
		var n2 := node as Node2D
		var p2 := n2.global_position
		pos = Vector3(p2.x, p2.y, 0)
		rot = Vector3(0, 0, n2.global_rotation_degrees)
		has_nan = is_nan(p2.x) or is_nan(p2.y)
		visible = n2.is_visible_in_tree()
		screen = {"x": p2.x, "y": p2.y, "width": 32, "height": 32}
	elif node is Control:
		var c := node as Control
		var r := c.get_global_rect()
		pos = Vector3(r.position.x, r.position.y, 0)
		visible = c.is_visible_in_tree()
		screen = {"x": r.position.x, "y": r.position.y, "width": r.size.x, "height": r.size.y}

	var anim := ""
	var anim_t := 0.0
	var ap := node.get_node_or_null("AnimationPlayer")
	if ap == null and node is AnimationPlayer:
		ap = node
	if ap is AnimationPlayer:
		var player := ap as AnimationPlayer
		anim = player.current_animation
		if anim != "" and player.has_animation(anim):
			anim_t = player.current_animation_position / maxf(player.current_animation_length, 0.001)

	var tags: Array = [GROUP]
	if node.has_meta("harness_tags"):
		var t = node.get_meta("harness_tags")
		if t is Array:
			tags.append_array(t)

	return {
		"name": node.name,
		"path": str(node.get_path()) if node.is_inside_tree() else node.name,
		"position": {"x": pos.x, "y": pos.y, "z": pos.z},
		"rotationEuler": {"x": rot.x, "y": rot.y, "z": rot.z},
		"screenRect": screen,
		"animState": anim,
		"animNormalizedTime": anim_t,
		"visible": visible,
		"hasNaN": has_nan,
		"tags": tags,
	}


static func _vec_nan(v: Vector3) -> bool:
	return is_nan(v.x) or is_nan(v.y) or is_nan(v.z)


static func find_camera(root: Node) -> Node:
	if root == null:
		return null
	var cams3 := root.find_children("*", "Camera3D", true, false)
	if cams3.size() > 0:
		return cams3[0]
	var cams2 := root.find_children("*", "Camera2D", true, false)
	if cams2.size() > 0:
		return cams2[0]
	return null
