---
name: godot-harness
description: Use Godot AI Harness MCP tools to capture Play, run smoke scenarios, and verify fixes.
---

# Godot AI Harness

1. `godot_status` — confirm listening on 8789
2. `godot_memory_get` — obey hot lessons (`seenCount >= 2`)
3. `godot_run_scenario` with a fixed seed
4. Read **`passed`**, **`verdict`**, **`checks[]`** — not FPS / magenta alone
5. Fix issues; edit `.gd` / `.tscn` / JSON only
6. `godot_refresh` → re-run **same** scenario + seed
7. Do not claim fixed from parse alone

Use `godot_measure` / `godot_look_at` / `godot_set_pose` for landmark layout.
Scenario `accept[]` asserts make `ok` mean intent passed, not just “ran”.
