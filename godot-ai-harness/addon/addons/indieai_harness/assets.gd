@tool
extends RefCounted
class_name HarnessAssets

## Local asset scan + place/tune helpers for the edited scene.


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
		# Allow project-relative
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

	if node is Node3D:
		var n3 := node as Node3D
		if params.has("position"):
			var pos = params.get("position")
			if typeof(pos) == TYPE_DICTIONARY:
				n3.position = Vector3(float(pos.get("x", 0)), float(pos.get("y", 0)), float(pos.get("z", 0)))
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

	if ei.has_method("mark_scene_as_unsaved"):
		ei.mark_scene_as_unsaved()

	return {
		"ok": true,
		"nodePath": str(node.get_path()),
		"name": node.name,
		"parent": str(parent.get_path()),
		"resPath": res_path,
	}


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
		# Try relative from root by stripping root name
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
		# Convert {x,y,z} dicts to Vector3 when property looks spatial
		if typeof(v) == TYPE_DICTIONARY and (v.has("x") or v.has("y") or v.has("z")):
			v = Vector3(float(v.get("x", 0)), float(v.get("y", 0)), float(v.get("z", 0)))
		if k in node:
			node.set(k, v)
			applied.append(k)
		else:
			# Try set on script exports via set()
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
