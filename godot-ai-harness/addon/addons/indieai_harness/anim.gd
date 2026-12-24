@tool
extends RefCounted
class_name HarnessAnim

## Animation dump / force-play for harness checks.
## Supports AnimationPlayer (+ AnimationTree bypass) and AnimatedSprite2D (2D PixelLab).

const CLIP_LIST_CAP := 40


static func resolve_node(plugin: EditorPlugin, node_path: String) -> Node:
	if plugin == null:
		return null
	var root := plugin.get_editor_interface().get_edited_scene_root()
	return resolve_from_root(root, node_path)


static func resolve_from_root(root: Node, node_path: String) -> Node:
	if root == null:
		return null
	if node_path == "" or node_path == "." or node_path == str(root.name):
		return root
	var node := root.get_node_or_null(NodePath(node_path))
	if node != null:
		return node
	node = root.get_node_or_null(NodePath(node_path.trim_prefix(str(root.name) + "/")))
	if node != null:
		return node
	if node_path.begins_with("/") and root.is_inside_tree():
		var tree := root.get_tree()
		if tree:
			var abs_node := tree.root.get_node_or_null(NodePath(node_path))
			if abs_node != null:
				return abs_node
	return root.find_child(node_path.get_file(), true, false)


static func find_animation_player(node: Node) -> AnimationPlayer:
	if node == null:
		return null
	if node is AnimationPlayer:
		return node as AnimationPlayer
	var direct := node.get_node_or_null("AnimationPlayer")
	if direct is AnimationPlayer:
		return direct as AnimationPlayer
	var found := node.find_children("*", "AnimationPlayer", true, false)
	if found.size() > 0 and found[0] is AnimationPlayer:
		return found[0] as AnimationPlayer
	return null


static func find_animation_tree(node: Node) -> AnimationTree:
	if node == null:
		return null
	if node is AnimationTree:
		return node as AnimationTree
	var direct := node.get_node_or_null("AnimationTree")
	if direct is AnimationTree:
		return direct as AnimationTree
	var found := node.find_children("*", "AnimationTree", true, false)
	if found.size() > 0 and found[0] is AnimationTree:
		return found[0] as AnimationTree
	return null


static func find_animated_sprite(node: Node) -> AnimatedSprite2D:
	if node == null:
		return null
	if node is AnimatedSprite2D:
		return node as AnimatedSprite2D
	var direct := node.get_node_or_null("AnimatedSprite2D")
	if direct is AnimatedSprite2D:
		return direct as AnimatedSprite2D
	var found := node.find_children("*", "AnimatedSprite2D", true, false)
	if found.size() > 0 and found[0] is AnimatedSprite2D:
		return found[0] as AnimatedSprite2D
	return null


static func list_clips(player: AnimationPlayer) -> Array:
	var out: Array = []
	if player == null:
		return out
	for name in player.get_animation_list():
		out.append(str(name))
		if out.size() >= CLIP_LIST_CAP:
			break
	return out


static func list_sprite_clips(sprite: AnimatedSprite2D) -> Array:
	var out: Array = []
	if sprite == null or sprite.sprite_frames == null:
		return out
	for name in sprite.sprite_frames.get_animation_names():
		out.append(str(name))
		if out.size() >= CLIP_LIST_CAP:
			break
	return out


static func resolve_sprite_clip(sprite: AnimatedSprite2D, clip: String) -> String:
	if sprite == null or sprite.sprite_frames == null or clip == "":
		return ""
	var frames: SpriteFrames = sprite.sprite_frames
	if frames.has_animation(clip):
		return clip
	# Short names from AIHarness clipMap / scenarios → Anim_south default.
	var candidates: Array[String] = [
		clip,
		"%s_south" % clip,
		clip.replace(" ", ""),
		"%s_south" % clip.replace(" ", ""),
	]
	var mapped := HarnessMemory.clip_map()
	if mapped.has(clip.to_lower()):
		candidates.insert(0, str(mapped[clip.to_lower()]))
	for c in candidates:
		if frames.has_animation(c):
			return c
	# Case-insensitive / prefix match (Idle → Idle_south).
	var lower := clip.to_lower()
	for name in frames.get_animation_names():
		var n := str(name)
		if n.to_lower() == lower or n.to_lower().begins_with(lower + "_"):
			return n
	return ""


static func sprite_normalized_time(sprite: AnimatedSprite2D) -> float:
	if sprite == null or sprite.sprite_frames == null:
		return 0.0
	var anim := sprite.animation
	if anim == "" or not sprite.sprite_frames.has_animation(anim):
		return 0.0
	var count := sprite.sprite_frames.get_frame_count(anim)
	if count <= 1:
		return 0.0
	return float(sprite.frame) / float(count - 1)


static func sprite_length(sprite: AnimatedSprite2D) -> float:
	if sprite == null or sprite.sprite_frames == null:
		return 0.0
	var anim := sprite.animation
	if anim == "" or not sprite.sprite_frames.has_animation(anim):
		return 0.0
	var count := maxi(sprite.sprite_frames.get_frame_count(anim), 1)
	var fps := maxf(sprite.sprite_frames.get_animation_speed(anim), 0.001)
	return float(count) / fps


static func dump(plugin: EditorPlugin, params: Dictionary) -> Dictionary:
	var node_path := str(params.get("node", params.get("path", "")))
	var node := resolve_node(plugin, node_path)
	return dump_node(node, node_path)


static func dump_node(node: Node, node_path: String = "") -> Dictionary:
	if node == null:
		return {"ok": false, "error": "node_not_found: %s" % node_path}

	var player := find_animation_player(node)
	var sprite := find_animated_sprite(node)
	var tree := find_animation_tree(node)
	var clips: Array = []
	var lengths: Dictionary = {}
	var current := ""
	var norm := 0.0
	var speed := 1.0
	var length := 0.0
	var backend := ""

	if player:
		backend = "AnimationPlayer"
		clips = list_clips(player)
		for c in clips:
			if player.has_animation(c):
				var anim := player.get_animation(c)
				if anim:
					lengths[c] = anim.length
		current = player.current_animation
		speed = player.speed_scale
		if current != "" and player.has_animation(current):
			length = player.current_animation_length
			norm = player.current_animation_position / maxf(length, 0.001)
	elif sprite:
		backend = "AnimatedSprite2D"
		clips = list_sprite_clips(sprite)
		current = sprite.animation
		speed = sprite.speed_scale
		length = sprite_length(sprite)
		norm = sprite_normalized_time(sprite)
		for c in clips:
			if sprite.sprite_frames and sprite.sprite_frames.has_animation(c):
				var cnt := sprite.sprite_frames.get_frame_count(c)
				var fps := maxf(sprite.sprite_frames.get_animation_speed(c), 0.001)
				lengths[c] = float(cnt) / fps

	var tree_playback := ""
	if tree and tree.active:
		tree_playback = "active"

	var feet := _feet_vs_floor(node)

	return {
		"ok": true,
		"node": str(node.get_path()) if node.is_inside_tree() else node.name,
		"backend": backend,
		"animPlayerPath": str(player.get_path()) if player and player.is_inside_tree() else "",
		"animSpritePath": str(sprite.get_path()) if sprite and sprite.is_inside_tree() else "",
		"animTreePath": str(tree.get_path()) if tree and tree.is_inside_tree() else "",
		"treePlayback": tree_playback,
		"clips": clips,
		"clipCount": clips.size(),
		"lengths": lengths,
		"current": current,
		"normalizedTime": norm,
		"speedScale": speed,
		"length": length,
		"feet": feet,
		"note": "Supports AnimationPlayer and AnimatedSprite2D force-play.",
	}


static func play(plugin: EditorPlugin, params: Dictionary) -> Dictionary:
	var node_path := str(params.get("node", params.get("path", "")))
	var node := resolve_node(plugin, node_path)
	return play_node(node, params, node_path)


static func play_node(node: Node, params: Dictionary, node_path: String = "") -> Dictionary:
	var clip := str(params.get("clip", params.get("animation", "")))
	var seek_t := float(params.get("seek", 0.0))
	var speed := float(params.get("speedScale", params.get("speed_scale", 1.0)))

	if node == null:
		return {"ok": false, "error": "node_not_found: %s" % node_path}
	if clip == "":
		return {"ok": false, "error": "missing clip"}

	var player := find_animation_player(node)
	if player != null:
		return _play_animation_player(node, player, clip, seek_t, speed, node_path)

	var sprite := find_animated_sprite(node)
	if sprite != null:
		return _play_animated_sprite(node, sprite, clip, seek_t, speed, node_path)

	return {"ok": false, "error": "no_animation_player_or_sprite under %s" % node_path}


static func _play_animation_player(
	node: Node, player: AnimationPlayer, clip: String, seek_t: float, speed: float, node_path: String
) -> Dictionary:
	if not player.has_animation(clip):
		return {
			"ok": false,
			"error": "clip_not_found: %s" % clip,
			"clips": list_clips(player),
		}

	var tree := find_animation_tree(node)
	var tree_was_active := false
	if tree:
		tree_was_active = tree.active
		tree.active = false

	player.speed_scale = speed
	player.play(clip)
	if seek_t > 0.0:
		player.seek(seek_t, true)

	var length := player.current_animation_length
	var norm := player.current_animation_position / maxf(length, 0.001)

	return {
		"ok": true,
		"backend": "AnimationPlayer",
		"node": str(node.get_path()) if node.is_inside_tree() else node.name,
		"clip": clip,
		"seek": seek_t,
		"speedScale": speed,
		"normalizedTime": norm,
		"length": length,
		"animPlayerPath": str(player.get_path()) if player.is_inside_tree() else "",
		"treeDisabled": tree != null,
		"treeWasActive": tree_was_active,
		"note": "AnimationTree disabled for harness force-play if present.",
	}


static func _play_animated_sprite(
	node: Node, sprite: AnimatedSprite2D, clip: String, seek_t: float, speed: float, node_path: String
) -> Dictionary:
	var resolved := resolve_sprite_clip(sprite, clip)
	if resolved == "":
		return {
			"ok": false,
			"error": "clip_not_found: %s" % clip,
			"clips": list_sprite_clips(sprite),
		}

	sprite.speed_scale = speed
	sprite.play(resolved)
	var length := sprite_length(sprite)
	if seek_t > 0.0 and length > 0.0:
		var frames_res: SpriteFrames = sprite.sprite_frames
		var count := maxi(frames_res.get_frame_count(resolved), 1)
		var norm_seek := clampf(seek_t if seek_t <= 1.0 else seek_t / length, 0.0, 1.0)
		sprite.frame = clampi(int(round(norm_seek * float(count - 1))), 0, count - 1)

	return {
		"ok": true,
		"backend": "AnimatedSprite2D",
		"node": str(node.get_path()) if node.is_inside_tree() else node.name,
		"clip": resolved,
		"requestedClip": clip,
		"seek": seek_t,
		"speedScale": speed,
		"normalizedTime": sprite_normalized_time(sprite),
		"length": length,
		"frame": sprite.frame,
		"frameCount": sprite.sprite_frames.get_frame_count(resolved) if sprite.sprite_frames else 0,
		"animSpritePath": str(sprite.get_path()) if sprite.is_inside_tree() else "",
		"note": "AnimatedSprite2D force-play; seek<=1 treated as normalized when <=1.",
	}


static func assert_anim(plugin: EditorPlugin, params: Dictionary) -> Array:
	var node_path := str(params.get("node", params.get("path", "")))
	var node := resolve_node(plugin, node_path)
	return assert_anim_node(node, params, node_path)


static func assert_anim_node(node: Node, params: Dictionary, node_path: String = "") -> Array:
	var violations: Array = []
	var expect_clip := str(params.get("clip", ""))
	var expect_any: Array = []
	var raw_any = params.get("clips", params.get("clipAny", params.get("clip_any", [])))
	if raw_any is Array:
		for c in raw_any:
			expect_any.append(str(c))
	if expect_clip != "" and expect_any.is_empty():
		expect_any.append(expect_clip)
	var min_t := float(params.get("minTime", params.get("min_time", -1.0)))
	var max_t := float(params.get("maxTime", params.get("max_time", -1.0)))

	if node == null:
		violations.append({
			"code": "assert_anim_node_missing",
			"severity": "error",
			"message": "assert_anim node not found: %s" % node_path,
			"implicatedAssets": [node_path],
		})
		return violations

	var player := find_animation_player(node)
	var sprite := find_animated_sprite(node)
	var current := ""
	var norm := 0.0

	if player:
		current = player.current_animation
		if current != "" and player.has_animation(current):
			norm = player.current_animation_position / maxf(player.current_animation_length, 0.001)
	elif sprite:
		current = sprite.animation
		norm = sprite_normalized_time(sprite)
		# Allow short expected names to match Anim_direction clips.
		var expanded: Array = []
		for c in expect_any:
			var resolved := resolve_sprite_clip(sprite, str(c))
			expanded.append(str(c))
			if resolved != "" and not expanded.has(resolved):
				expanded.append(resolved)
		expect_any = expanded
	else:
		violations.append({
			"code": "assert_anim_no_player",
			"severity": "error",
			"message": "No AnimationPlayer/AnimatedSprite2D under %s" % node_path,
			"implicatedAssets": [node_path],
		})
		return violations

	if expect_any.size() > 0 and not expect_any.has(current):
		violations.append({
			"code": "assert_anim_clip",
			"severity": "error",
			"message": "Expected one of %s on %s, got '%s'" % [str(expect_any), node_path, current],
			"implicatedAssets": [node_path],
		})
	if min_t >= 0.0 and norm < min_t:
		violations.append({
			"code": "assert_anim_min_time",
			"severity": "error",
			"message": "%s normalizedTime %.3f < minTime %.3f" % [node_path, norm, min_t],
			"implicatedAssets": [node_path],
		})
	if max_t >= 0.0 and norm > max_t:
		violations.append({
			"code": "assert_anim_max_time",
			"severity": "error",
			"message": "%s normalizedTime %.3f > maxTime %.3f" % [node_path, norm, max_t],
			"implicatedAssets": [node_path],
		})
	return violations


static func _feet_vs_floor(node: Node) -> Dictionary:
	var floor_y := HarnessMemory.floor_y()
	if node is Node3D:
		var aabb := HarnessAssets.compute_global_aabb(node as Node3D)
		if aabb.size == Vector3.ZERO and aabb.position == Vector3.ZERO:
			return {"minY": null, "floorY": floor_y, "delta": null}
		var min_y := aabb.position.y
		return {
			"minY": min_y,
			"floorY": floor_y,
			"delta": min_y - floor_y,
		}
	return {"minY": null, "floorY": floor_y, "delta": null}
