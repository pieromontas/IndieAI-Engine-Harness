@tool
extends RefCounted
class_name HarnessAssets

## Local asset scan + place/tune helpers for the edited scene.

const SNAP_EPS := 0.05
const RAY_HIGH := 50.0
const RAY_LOW := -50.0


static func list_project_assets(params: Dictionary) -> Dictionary:
	var query := str(params.get("query", "")).to_lower()
	var role := str(params.get("role", ""))
	var limit := int(params.get("limit", 80))
	var roots: Array = []
	match role:
		"player":
			roots = ["res://assets/kaykit/adventurers"]
		"player_anims":
			roots = ["res://assets/kaykit/animations"]
		"map":
			roots = ["res://assets/kaykit/dungeon"]
		"monsters":
			roots = ["res://assets/quaternius/monsters"]
		_:
			roots = [
				"res://assets/kaykit",
				"res://assets/quaternius",
				"res://assets",
			]

	var assets: Array = []
	for r in roots:
		_scan_dir(r, query, assets, 0)
		if assets.size() >= limit:
			break

	if assets.size() > limit:
		assets = assets.slice(0, limit)
	return {"count": assets.size(), "assets": assets, "roots": roots}


static func _scan_dir(res_dir: String, query: String, out: Array, depth: int) -> void:
	if depth > 10:
		return
	var dir := DirAccess.open(res_dir)
	if dir == null:
		return
	dir.list_dir_begin()
	var name := dir.get_next()
	while name != "":
		if name.begins_with("."):
			name = dir.get_next()
			continue
		var path := res_dir.path_join(name) if not res_dir.ends_with("/") else res_dir + name
		# Normalize
		if not path.begins_with("res://"):
			path = res_dir.rstrip("/") + "/" + name
		if dir.current_is_dir():
			if name != ".godot":
				_scan_dir(path, query, out, depth + 1)
		else:
			var lower := name.to_lower()
			if lower.ends_with(".glb") or lower.ends_with(".gltf") or lower.ends_with(".fbx") or lower.ends_with(".tscn"):
				if query == "" or path.to_lower().contains(query) or lower.contains(query):
					out.append({
						"name": name,
						"resPath": path,
						"ext": lower.get_extension(),
					})
		name = dir.get_next()
	dir.list_dir_end()


static func compute_global_aabb(node: Node3D) -> AABB:
	var merged := AABB()
	var has_any := false
	var visuals := node.find_children("*", "VisualInstance3D", true, false)
	for v in visuals:
		if v is VisualInstance3D:
			var vi := v as VisualInstance3D
			var local_aabb := vi.get_aabb()
			if local_aabb.size.length() < 1e-8:
				continue
			var xf_aabb: AABB = vi.global_transform * local_aabb
			if not has_any:
				merged = xf_aabb
				has_any = true
			else:
				merged = merged.merge(xf_aabb)
	if not has_any:
		# Degenerate: use node origin as a point
		return AABB(node.global_position, Vector3.ZERO)
	return merged


static func aabb_to_dict(aabb: AABB) -> Dictionary:
	return {
		"minY": aabb.position.y,
		"maxY": aabb.position.y + aabb.size.y,
		"min": {"x": aabb.position.x, "y": aabb.position.y, "z": aabb.position.z},
		"max": {
			"x": aabb.position.x + aabb.size.x,
			"y": aabb.position.y + aabb.size.y,
			"z": aabb.position.z + aabb.size.z,
		},
		"size": {"x": aabb.size.x, "y": aabb.size.y, "z": aabb.size.z},
	}


static func place_asset(plugin: EditorPlugin, params: Dictionary) -> Dictionary:
	if plugin == null:
		return {"ok": false, "error": "no_plugin"}
	var ei := plugin.get_editor_interface()
	var root := ei.get_edited_scene_root()
	if root == null:
		return {"ok": false, "error": "no_edited_scene — open world_3d.tscn or player_3d.tscn in the editor"}

	var res_path := str(params.get("path", params.get("resPath", "")))
	if res_path == "":
		return {"ok": false, "error": "missing path (res://...)"}
	if not res_path.begins_with("res://"):
		res_path = "res://" + res_path.lstrip("/")

	if not ResourceLoader.exists(res_path):
		return {"ok": false, "error": "resource_not_found: %s (import/refresh first)" % res_path}

	var parent: Node = root
	var parent_path := str(params.get("parent", ""))
	if parent_path != "" and parent_path != ".":
		var p := root.get_node_or_null(NodePath(parent_path))
		if p == null:
			return {"ok": false, "error": "parent_not_found: %s" % parent_path}
		parent = p

	var res: Resource = load(res_path)
	var node: Node = null
	if res is PackedScene:
		node = (res as PackedScene).instantiate()
	elif res is Mesh:
		var mi := MeshInstance3D.new()
		mi.mesh = res as Mesh
		node = mi
	else:
		return {"ok": false, "error": "unsupported_resource_type for %s" % res_path}

	var node_name := str(params.get("name", ""))
	if node_name != "":
		node.name = node_name

	parent.add_child(node)
	node.owner = root
	_set_owner_recursive(node, root)

	var auto_probe := true
	if params.has("autoProbe"):
		auto_probe = bool(params.get("autoProbe"))
	elif params.has("auto_probe"):
		auto_probe = bool(params.get("auto_probe"))
	if auto_probe:
		node.add_to_group(HarnessPaths.PROBE_GROUP)
		node.set_meta("harness_probe", true)
		node.set_meta("harness_floor_y", HarnessMemory.floor_y())

	var floor_y := HarnessMemory.floor_y()
	var snapped := false
	var ground_hit: Dictionary = {}
	var violations: Array = []
	var aabb_dict: Dictionary = {}
	var final_pos := Vector3.ZERO

	if node is Node3D:
		var n3 := node as Node3D
		var pos_dict = params.get("position", null)
		var y_explicit := false
		var want_x := 0.0
		var want_y := 0.0
		var want_z := 0.0
		if typeof(pos_dict) == TYPE_DICTIONARY:
			want_x = float(pos_dict.get("x", 0))
			want_z = float(pos_dict.get("z", 0))
			y_explicit = pos_dict.has("y")
			want_y = float(pos_dict.get("y", 0)) if y_explicit else 0.0
			n3.position = Vector3(want_x, want_y if y_explicit else 0.0, want_z)

		if params.has("rotationDegrees"):
			var rot = params.get("rotationDegrees")
			if typeof(rot) == TYPE_DICTIONARY:
				n3.rotation_degrees = Vector3(float(rot.get("x", 0)), float(rot.get("y", 0)), float(rot.get("z", 0)))
		if params.has("scale"):
			var sc = params.get("scale")
			if typeof(sc) == TYPE_FLOAT or typeof(sc) == TYPE_INT:
				var s := float(sc)
				n3.scale = Vector3(s, s, s)
			elif typeof(sc) == TYPE_DICTIONARY:
				n3.scale = Vector3(float(sc.get("x", 1)), float(sc.get("y", 1)), float(sc.get("z", 1)))

		# Force transform update before AABB / ray
		n3.force_update_transform()

		var snap := HarnessMemory.snap_to_ground_default()
		if y_explicit:
			snap = false
		if params.has("snapToGround"):
			snap = bool(params.get("snapToGround"))
		elif params.has("snap_to_ground"):
			snap = bool(params.get("snap_to_ground"))

		var ground_mask := 0xFFFFFFFF
		if params.has("groundMask"):
			ground_mask = int(params.get("groundMask"))
		elif params.has("ground_mask"):
			ground_mask = int(params.get("ground_mask"))

		if snap:
			var hit_y := floor_y
			var hit_info := _raycast_ground(n3, ground_mask)
			if hit_info.get("ok", false):
				hit_y = float(hit_info.get("y", floor_y))
				ground_hit = {
					"y": hit_y,
					"normal": hit_info.get("normal", {"x": 0, "y": 1, "z": 0}),
					"source": "raycast",
				}
			else:
				ground_hit = {
					"y": floor_y,
					"normal": {"x": 0, "y": 1, "z": 0},
					"source": "floorY",
				}
			var aabb_before := compute_global_aabb(n3)
			var min_y := aabb_before.position.y
			var delta := hit_y - min_y
			n3.position.y += delta
			n3.force_update_transform()
			snapped = true

		var aabb := compute_global_aabb(n3)
		aabb_dict = aabb_to_dict(aabb)
		final_pos = n3.global_position

		var min_y2 := float(aabb_dict.get("minY", final_pos.y))
		if min_y2 > floor_y + SNAP_EPS:
			violations.append({
				"code": "floating",
				"severity": "warning",
				"message": "%s floating (minY=%.3f floorY=%.3f)" % [n3.name, min_y2, floor_y],
				"implicatedAssets": [str(n3.get_path()) if n3.is_inside_tree() else n3.name],
			})
			HarnessMemory.record_lesson("floating_y_zero", "Use snapToGround or adjust Y so AABB minY ~= floorY")
		elif min_y2 < floor_y - SNAP_EPS:
			violations.append({
				"code": "buried",
				"severity": "warning",
				"message": "%s buried (minY=%.3f floorY=%.3f)" % [n3.name, min_y2, floor_y],
				"implicatedAssets": [str(n3.get_path()) if n3.is_inside_tree() else n3.name],
			})
			HarnessMemory.record_lesson("buried_below_floor", "Raise Y or snapToGround so AABB minY ~= floorY")
		else:
			HarnessMemory.record_asset_ok(res_path, {
				"feetOffset": min_y2 - final_pos.y,
				"lastGoodPosition": {"x": final_pos.x, "y": final_pos.y, "z": final_pos.z},
				"aabb": aabb_dict,
			})

	if ei.has_method("mark_scene_as_unsaved"):
		ei.mark_scene_as_unsaved()

	return {
		"ok": true,
		"nodePath": str(node.get_path()) if node.is_inside_tree() else node.name,
		"name": node.name,
		"parent": str(parent.get_path()) if parent.is_inside_tree() else parent.name,
		"resPath": res_path,
		"position": {"x": final_pos.x, "y": final_pos.y, "z": final_pos.z},
		"aabb": aabb_dict,
		"groundHit": ground_hit,
		"snapped": snapped,
		"autoProbe": auto_probe,
		"floorY": floor_y,
		"violations": violations,
	}


static func _raycast_ground(n3: Node3D, ground_mask: int) -> Dictionary:
	if not n3.is_inside_tree():
		return {"ok": false, "error": "not_in_tree"}
	var world := n3.get_world_3d()
	if world == null:
		return {"ok": false, "error": "no_world_3d"}
	var space := world.direct_space_state
	if space == null:
		return {"ok": false, "error": "no_space_state"}
	var origin := n3.global_position
	var from := Vector3(origin.x, origin.y + RAY_HIGH, origin.z)
	var to := Vector3(origin.x, origin.y + RAY_LOW, origin.z)
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.collision_mask = ground_mask
	query.collide_with_areas = false
	query.collide_with_bodies = true
	# Exclude the placed node itself
	var exclude: Array = []
	_collect_rids(n3, exclude)
	query.exclude = exclude
	var hit := space.intersect_ray(query)
	if hit.is_empty():
		return {"ok": false, "error": "no_hit"}
	var pos: Vector3 = hit.get("position", origin)
	var normal: Vector3 = hit.get("normal", Vector3.UP)
	return {
		"ok": true,
		"y": pos.y,
		"normal": {"x": normal.x, "y": normal.y, "z": normal.z},
	}


static func _collect_rids(node: Node, out: Array) -> void:
	if node is CollisionObject3D:
		out.append((node as CollisionObject3D).get_rid())
	for c in node.get_children():
		_collect_rids(c, out)


static func set_node_props(plugin: EditorPlugin, params: Dictionary) -> Dictionary:
	if plugin == null:
		return {"ok": false, "error": "no_plugin"}
	var ei := plugin.get_editor_interface()
	var root := ei.get_edited_scene_root()
	if root == null:
		return {"ok": false, "error": "no_edited_scene"}

	var node_path := str(params.get("node", params.get("path", "")))
	if node_path == "":
		return {"ok": false, "error": "missing node path"}
	var node := root.get_node_or_null(NodePath(node_path))
	if node == null and node_path.begins_with("/"):
		node = ei.get_edited_scene_root().get_tree().root.get_node_or_null(NodePath(node_path))
	if node == null:
		node = root.get_node_or_null(NodePath(node_path.trim_prefix(str(root.name) + "/")))
	if node == null:
		return {"ok": false, "error": "node_not_found: %s" % node_path}

	var props = params.get("props", params.get("properties", {}))
	if typeof(props) != TYPE_DICTIONARY:
		return {"ok": false, "error": "props must be an object"}

	var applied: Array = []
	var skipped: Array = []
	for key in props.keys():
		var k := str(key)
		var v = props[key]
		if typeof(v) == TYPE_DICTIONARY and (v.has("x") or v.has("y") or v.has("z")):
			v = Vector3(float(v.get("x", 0)), float(v.get("y", 0)), float(v.get("z", 0)))
		if k in node:
			node.set(k, v)
			applied.append(k)
		else:
			node.set(k, v)
			if node.get(k) != null or true:
				applied.append(k)
			else:
				skipped.append(k)

	if ei.has_method("mark_scene_as_unsaved"):
		ei.mark_scene_as_unsaved()

	return {
		"ok": true,
		"nodePath": str(node.get_path()) if node.is_inside_tree() else node_path,
		"applied": applied,
		"skipped": skipped,
	}


static func _set_owner_recursive(node: Node, owner: Node) -> void:
	for c in node.get_children():
		c.owner = owner
		_set_owner_recursive(c, owner)
