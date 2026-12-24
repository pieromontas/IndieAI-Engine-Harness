@tool
extends RefCounted
class_name HarnessProbes

const GROUP := "HarnessProbe"
const CLIP_LIST_CAP := 40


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
	var vp_size := Vector2.ZERO
	if camera is Camera3D:
		var vp := (camera as Camera3D).get_viewport()
		if vp:
			vp_size = Vector2(vp.get_visible_rect().size)
	for n in nodes:
		if n is Node:
			actors.append(describe_node(n as Node, camera, vp_size))
	return actors


static func _walk(node: Node, out: Array) -> void:
	if node.is_in_group(GROUP) or node.has_meta("harness_probe"):
		out.append(node)
	for c in node.get_children():
		_walk(c, out)


static func describe_node(node: Node, camera: Node = null, vp_size: Vector2 = Vector2.ZERO) -> Dictionary:
	var pos := Vector3.ZERO
	var rot := Vector3.ZERO
	var has_nan := false
	var visible := true
	var screen := {
		"x": 0.0,
		"y": 0.0,
		"width": 0.0,
		"height": 0.0,
		"coverageX": 0.0,
		"coverageY": 0.0,
		"projected": false,
	}
	var aabb_dict := {}
	var min_y = null
	var floor_y := HarnessMemory.floor_y()
	if node.has_meta("harness_floor_y"):
		floor_y = float(node.get_meta("harness_floor_y"))

	var distance_m := -1.0
	var height_m := 0.0
	var width_m := 0.0
	var depth_m := 0.0
	var aspect := 0.0

	if node is Node3D:
		var n3 := node as Node3D
		pos = n3.global_position
		rot = n3.global_rotation_degrees
		has_nan = _vec_nan(pos) or _vec_nan(rot)
		visible = n3.is_visible_in_tree()
		var aabb := HarnessAssets.compute_global_aabb(n3)
		aabb_dict = HarnessAssets.aabb_to_dict(aabb)
		min_y = float(aabb_dict.get("minY", pos.y))
		height_m = float(aabb.size.y)
		width_m = float(aabb.size.x)
		depth_m = float(aabb.size.z)
		var footprint := maxf(width_m, depth_m)
		aspect = footprint / maxf(height_m, 0.001)
		aabb_dict["heightM"] = height_m
		aabb_dict["widthM"] = width_m
		aabb_dict["depthM"] = depth_m
		aabb_dict["aspect"] = aspect
		if camera is Camera3D:
			var cam := camera as Camera3D
			distance_m = cam.global_position.distance_to(aabb.get_center())
			screen = _project_aabb_screen(aabb, cam, vp_size)
	elif node is Node2D:
		var n2 := node as Node2D
		var p2 := n2.global_position
		pos = Vector3(p2.x, p2.y, 0)
		rot = Vector3(0, 0, n2.global_rotation_degrees)
		has_nan = is_nan(p2.x) or is_nan(p2.y)
		visible = n2.is_visible_in_tree()
		screen = {"x": p2.x, "y": p2.y, "width": 32.0, "height": 32.0, "coverageX": 0.0, "coverageY": 0.0, "projected": false}
	elif node is Control:
		var c := node as Control
		var r := c.get_global_rect()
		pos = Vector3(r.position.x, r.position.y, 0)
		visible = c.is_visible_in_tree()
		screen = {
			"x": r.position.x,
			"y": r.position.y,
			"width": r.size.x,
			"height": r.size.y,
			"coverageX": 0.0,
			"coverageY": 0.0,
			"projected": true,
		}

	var anim_info := _resolve_anim(node)

	var tags: Array = [GROUP]
	if node.is_in_group("landmarks"):
		tags.append("landmarks")
	if node.has_meta("harness_tags"):
		var t = node.get_meta("harness_tags")
		if t is Array:
			tags.append_array(t)

	var role := resolve_role(node)
	var critical := role != "debug"
	if "critical" in node:
		critical = bool(node.get("critical"))
	elif node.has_meta("harness_critical"):
		critical = bool(node.get_meta("harness_critical"))

	var skinned := _has_skeleton(node)

	return {
		"name": node.name,
		"path": str(node.get_path()) if node.is_inside_tree() else node.name,
		"role": role,
		"position": {"x": pos.x, "y": pos.y, "z": pos.z},
		"rotationEuler": {"x": rot.x, "y": rot.y, "z": rot.z},
		"screenRect": screen,
		"aabb": aabb_dict,
		"minY": min_y,
		"floorY": floor_y,
		"heightM": height_m,
		"widthM": width_m,
		"depthM": depth_m,
		"aspect": aspect,
		"distanceM": distance_m,
		"animState": anim_info.get("animState", ""),
		"animNormalizedTime": anim_info.get("animNormalizedTime", 0.0),
		"animSpeedScale": anim_info.get("animSpeedScale", 1.0),
		"animPlayerPath": anim_info.get("animPlayerPath", ""),
		"animTreePath": anim_info.get("animTreePath", ""),
		"clipList": anim_info.get("clipList", []),
		"skinned": skinned,
		"critical": critical,
		"visible": visible,
		"hasNaN": has_nan,
		"tags": tags,
	}


## Project all 8 AABB corners to screen space for a real coverage rect.
static func _project_aabb_screen(aabb: AABB, camera: Camera3D, vp_size: Vector2) -> Dictionary:
	var empty := {
		"x": 0.0,
		"y": 0.0,
		"width": 0.0,
		"height": 0.0,
		"coverageX": 0.0,
		"coverageY": 0.0,
		"projected": false,
	}
	if camera == null:
		return empty
	var corners: Array[Vector3] = [
		aabb.position,
		aabb.position + Vector3(aabb.size.x, 0, 0),
		aabb.position + Vector3(0, aabb.size.y, 0),
		aabb.position + Vector3(0, 0, aabb.size.z),
		aabb.position + Vector3(aabb.size.x, aabb.size.y, 0),
		aabb.position + Vector3(aabb.size.x, 0, aabb.size.z),
		aabb.position + Vector3(0, aabb.size.y, aabb.size.z),
		aabb.position + aabb.size,
	]
	var min_x := INF
	var min_y := INF
	var max_x := -INF
	var max_y := -INF
	var any := false
	for corner in corners:
		if camera.is_position_behind(corner):
			continue
		var sp: Vector2 = camera.unproject_position(corner)
		min_x = minf(min_x, sp.x)
		min_y = minf(min_y, sp.y)
		max_x = maxf(max_x, sp.x)
		max_y = maxf(max_y, sp.y)
		any = true
	if not any:
		return empty
	var w := maxf(0.0, max_x - min_x)
	var h := maxf(0.0, max_y - min_y)
	var cov_x := 0.0
	var cov_y := 0.0
	if vp_size.x > 1.0 and vp_size.y > 1.0:
		# Clamp to viewport before coverage so offscreen overhang does not inflate.
		var clamped_min_x := clampf(min_x, 0.0, vp_size.x)
		var clamped_max_x := clampf(max_x, 0.0, vp_size.x)
		var clamped_min_y := clampf(min_y, 0.0, vp_size.y)
		var clamped_max_y := clampf(max_y, 0.0, vp_size.y)
		cov_x = maxf(0.0, clamped_max_x - clamped_min_x) / vp_size.x
		cov_y = maxf(0.0, clamped_max_y - clamped_min_y) / vp_size.y
	return {
		"x": min_x,
		"y": min_y,
		"width": w,
		"height": h,
		"coverageX": cov_x,
		"coverageY": cov_y,
		"projected": true,
	}


static func resolve_role(node: Node) -> String:
	if node == null:
		return "prop"
	if node.has_meta("harness_role"):
		return str(node.get_meta("harness_role")).to_lower()
	if node.is_in_group("landmarks"):
		return "landmark"
	if node.is_in_group("debug") or node.is_in_group("HarnessDebug"):
		return "debug"
	var memory_role := HarnessMemory.probe_role(str(node.name))
	if memory_role != "":
		return memory_role
	var n := str(node.name).to_lower()
	if n == "player" or n.begins_with("player"):
		return "player"
	if n.contains("landmark") or n.contains("mountain"):
		return "landmark"
	if n.contains("debug") or n.contains("texturedmesh") or n.contains("whitemesh"):
		return "debug"
	return "prop"


static func measure_node(root: Node, node_path: String, camera: Node = null) -> Dictionary:
	if root == null:
		return {"ok": false, "error": "no_root"}
	var node := _resolve_node(root, node_path)
	if node == null:
		return {"ok": false, "error": "node_not_found", "node": node_path}
	if camera == null:
		camera = find_camera(root)
	var vp_size := Vector2.ZERO
	if camera is Camera3D:
		var vp := (camera as Camera3D).get_viewport()
		if vp:
			vp_size = Vector2(vp.get_visible_rect().size)
	var desc := describe_node(node, camera, vp_size)
	return {
		"ok": true,
		"node": node_path,
		"name": desc.get("name", ""),
		"path": desc.get("path", ""),
		"role": desc.get("role", ""),
		"position": desc.get("position", {}),
		"aabb": desc.get("aabb", {}),
		"heightM": desc.get("heightM", 0.0),
		"widthM": desc.get("widthM", 0.0),
		"depthM": desc.get("depthM", 0.0),
		"aspect": desc.get("aspect", 0.0),
		"distanceM": desc.get("distanceM", -1.0),
		"screenRect": desc.get("screenRect", {}),
		"floorY": desc.get("floorY", 0.0),
		"minY": desc.get("minY", null),
		"visible": desc.get("visible", true),
	}


static func set_pose(root: Node, params: Dictionary) -> Dictionary:
	if root == null:
		return {"ok": false, "error": "no_root"}
	var path := str(params.get("node", params.get("path", "Player")))
	var node := _resolve_node(root, path)
	if node == null or not (node is Node3D):
		return {"ok": false, "error": "node_not_found", "node": path}
	var n3 := node as Node3D
	if params.has("position"):
		var p = params.get("position")
		if typeof(p) == TYPE_DICTIONARY:
			n3.global_position = Vector3(float(p.get("x", n3.global_position.x)), float(p.get("y", n3.global_position.y)), float(p.get("z", n3.global_position.z)))
	if params.has("yaw") or params.has("rotationY"):
		var yaw := float(params.get("yaw", params.get("rotationY", n3.rotation_degrees.y)))
		n3.rotation_degrees.y = yaw
	if params.has("rotationDegrees"):
		var r = params.get("rotationDegrees")
		if typeof(r) == TYPE_DICTIONARY:
			n3.rotation_degrees = Vector3(float(r.get("x", 0)), float(r.get("y", 0)), float(r.get("z", 0)))
	return {
		"ok": true,
		"node": path,
		"position": {"x": n3.global_position.x, "y": n3.global_position.y, "z": n3.global_position.z},
		"rotationEuler": {"x": n3.rotation_degrees.x, "y": n3.rotation_degrees.y, "z": n3.rotation_degrees.z},
	}


static func look_at_target(root: Node, params: Dictionary) -> Dictionary:
	if root == null:
		return {"ok": false, "error": "no_root"}
	var path := str(params.get("node", params.get("path", "Player")))
	var node := _resolve_node(root, path)
	if node == null or not (node is Node3D):
		return {"ok": false, "error": "node_not_found", "node": path}
	var target_pos := Vector3.ZERO
	var target_name := str(params.get("target", params.get("lookAt", "")))
	if target_name != "":
		var target := _resolve_node(root, target_name)
		if target == null or not (target is Node3D):
			return {"ok": false, "error": "target_not_found", "target": target_name}
		var t3 := target as Node3D
		var aabb := HarnessAssets.compute_global_aabb(t3)
		if aabb.size.length() > 1e-4:
			target_pos = aabb.get_center()
		else:
			target_pos = t3.global_position
	elif params.has("position"):
		var p = params.get("position")
		if typeof(p) == TYPE_DICTIONARY:
			target_pos = Vector3(float(p.get("x", 0)), float(p.get("y", 0)), float(p.get("z", 0)))
	else:
		return {"ok": false, "error": "target_or_position_required"}

	var n3 := node as Node3D
	var from := n3.global_position
	var flat := Vector3(target_pos.x - from.x, 0.0, target_pos.z - from.z)
	if flat.length() < 0.001:
		return {"ok": false, "error": "target_too_close", "target": target_name}
	var yaw := rad_to_deg(atan2(-flat.x, -flat.z))
	n3.rotation_degrees.y = yaw
	# Optional pitch on a child CameraPivot / SpringArm if present.
	var pitch := float(params.get("pitch", NAN))
	if not is_nan(pitch):
		var pivot = n3.find_child("CameraPivot", true, false)
		if pivot is Node3D:
			(pivot as Node3D).rotation_degrees.x = pitch
	return {
		"ok": true,
		"node": path,
		"target": target_name,
		"yaw": yaw,
		"targetPosition": {"x": target_pos.x, "y": target_pos.y, "z": target_pos.z},
	}


static func _resolve_node(root: Node, path: String) -> Node:
	if root == null or path.strip_edges() == "":
		return null
	var p := path.strip_edges()
	if p.begins_with("/"):
		var abs_node := root.get_node_or_null(NodePath(p))
		if abs_node:
			return abs_node
		# Try relative to /root/World3D style paths by stripping to scene-relative.
		var parts := p.split("/", false)
		if parts.size() > 0:
			var leaf := str(parts[parts.size() - 1])
			var found := root.find_child(leaf, true, false)
			if found:
				return found
	var rel := root.get_node_or_null(NodePath(p))
	if rel:
		return rel
	return root.find_child(p.get_file() if p.contains("/") else p, true, false)


static func _resolve_anim(node: Node) -> Dictionary:
	var player := HarnessAnim.find_animation_player(node)
	var sprite := HarnessAnim.find_animated_sprite(node)
	var tree := HarnessAnim.find_animation_tree(node)
	var anim := ""
	var anim_t := 0.0
	var speed := 1.0
	var clips: Array = []
	var sprite_path := ""
	if player:
		clips = HarnessAnim.list_clips(player)
		anim = player.current_animation
		speed = player.speed_scale
		if anim != "" and player.has_animation(anim):
			anim_t = player.current_animation_position / maxf(player.current_animation_length, 0.001)
	elif sprite:
		clips = HarnessAnim.list_sprite_clips(sprite)
		anim = sprite.animation
		speed = sprite.speed_scale
		anim_t = HarnessAnim.sprite_normalized_time(sprite)
		sprite_path = str(sprite.get_path()) if sprite.is_inside_tree() else ""
	return {
		"animState": anim,
		"animNormalizedTime": anim_t,
		"animSpeedScale": speed,
		"animPlayerPath": str(player.get_path()) if player and player.is_inside_tree() else "",
		"animSpritePath": sprite_path,
		"animTreePath": str(tree.get_path()) if tree and tree.is_inside_tree() else "",
		"clipList": clips,
	}


static func _has_skeleton(node: Node) -> bool:
	if node is Skeleton3D:
		return true
	var found := node.find_children("*", "Skeleton3D", true, false)
	return found.size() > 0


static func _vec_nan(v: Vector3) -> bool:
	return is_nan(v.x) or is_nan(v.y) or is_nan(v.z)


static func find_camera(root: Node) -> Node:
	if root == null:
		return null
	var cams3 := root.find_children("*", "Camera3D", true, false)
	for c in cams3:
		if c is Camera3D and (c as Camera3D).current:
			return c
	if cams3.size() > 0:
		return cams3[0]
	var cams2 := root.find_children("*", "Camera2D", true, false)
	if cams2.size() > 0:
		return cams2[0]
	return null
