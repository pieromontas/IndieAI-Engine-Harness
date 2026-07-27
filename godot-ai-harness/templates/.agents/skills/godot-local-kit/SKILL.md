---
name: godot-local-kit
description: Local-first KayKit/Quaternius asset workflow for Kiyo — find in project folders, place via godot_place_asset, tune one number + capture.
---

# Godot local kit — find → place → tune

## MCP

- `godot-assets`: kit status / list / search / ensure dirs
- `godot-harness`: place_asset / set_node_props / capture / refresh

Project: `D:/AIDev/Godot/Kiyo/new-game-project` (`GODOT_PROJECT_ROOT`)

## Loop

1. `assets_kit_status`
2. `assets_search` → pick `res://` path
3. `godot_place_asset` or `godot_set_node_props`
4. `godot_refresh` → `godot_capture`
5. One numeric tweak → capture again

Do not browse itch if roles already have local meshes.
