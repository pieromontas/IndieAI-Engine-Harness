---
name: godot-local-kit
description: Local-first KayKit/Quaternius asset workflow for Kiyo — find in project folders, place via godot_place_asset, tune one number + capture.
---

# Godot local kit — find → place → tune

## MCP

- `godot-assets`: kit status / list / search / ensure dirs
- `godot-harness`: memory_get / place_asset (snap) / anim_dump / anim_play / set_node_props / capture / refresh

Project: `D:/AIDev/Godot/Kiyo/new-game-project` (`GODOT_PROJECT_ROOT`)

## Loop

1. `godot_status` → `godot_memory_get`
2. `assets_kit_status`
3. `assets_search` → pick `res://` path
4. `godot_place_asset` with XZ only (omit Y for snap)
5. Check `aabb` / `floating` / `buried` → one tweak if needed
6. `godot_refresh` → `godot_scene_dump` → optional `godot_capture`
7. One numeric tweak → dump/capture again

## Animation

`godot_anim_dump` → `godot_anim_play` → assert via dump or `anim_smoke` scenario. Persist clipMap in memory.

Do not browse itch if roles already have local meshes. Never repeat hot lessons (`seenCount >= 2`).
