@tool
extends RefCounted
class_name HarnessCapture


## Capture viewport to PNG. Prefer game viewport when a SceneTree is provided.
static func capture_viewport(viewport: Viewport, abs_path: String) -> Dictionary:
	var result := {
		"ok": false,
		"imagePath": "",
		"width": 0,
		"height": 0,
		"error": "",
	}
	if viewport == null:
		result.error = "no_viewport"
		return result

	await RenderingServer.frame_post_draw
	var tex: ViewportTexture = viewport.get_texture()
	if tex == null:
		result.error = "no_texture"
		return result
	var img: Image = tex.get_image()
	if img == null or img.is_empty():
		result.error = "empty_image"
		return result

	DirAccess.make_dir_recursive_absolute(abs_path.get_base_dir())
	var err := img.save_png(abs_path)
	if err != OK:
		result.error = "save_failed_%d" % err
		return result

	result.ok = true
	result.imagePath = HarnessPaths.to_slash(abs_path)
	result.width = img.get_width()
	result.height = img.get_height()
	return result


## Editor 3D viewport capture (when not playing).
static func capture_editor_3d(plugin: EditorPlugin, abs_path: String) -> Dictionary:
	var vp: SubViewport = null
	# Godot 4 EditorInterface.get_editor_viewport_3d
	var ei := plugin.get_editor_interface()
	if ei.has_method("get_editor_viewport_3d"):
		var ev = ei.get_editor_viewport_3d(0)
		if ev != null and ev.has_method("get_viewport"):
			vp = ev.get_viewport()
		elif ev is Viewport:
			vp = ev
	if vp == null:
		# Fallback: root window viewport
		vp = plugin.get_tree().root.get_viewport()
	return await capture_viewport(vp, abs_path)
