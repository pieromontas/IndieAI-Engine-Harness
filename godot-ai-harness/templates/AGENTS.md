# Agent notes — Godot AI Harness

This Godot project exposes a live Editor bridge for AI agents (Cursor, Antigravity) on port **8789**.

## Before changing gameplay or visuals

1. Call `godot_status`.
2. Call `godot_memory_get` (floorY, clipMap, hot lessons).
3. Reproduce with `godot_run_scenario` (or `godot_capture` / `godot_anim_dump` if no scenario exists yet).
4. After edits: `godot_refresh` → same scenario/seed again.
5. Do not claim a fix from script parse success alone.

## Placement

- Prefer `godot_place_asset` with XZ only so ground snap runs.
- Do not hand-set Y=0 unless correcting after a dump.

## Animation

- `godot_anim_dump` before inventing clip names.
- `godot_anim_play` for force-play checks (bypasses AnimationTree).
- Scenario beats: `anim_play`, `assert_anim`.

## Edit boundaries

Allowed: `.gd`, `.tscn` (text), JSON scenarios/config, `AIHarness/project.json`.  
Avoid: casual edits to binary `.res` / imported assets.

## Artifacts

Runs land in `AIHarness/runs/<runId>/` (PNG + `report.json`).  
Baselines live in `AIHarness/baselines/`.  
Scenarios live in `AIHarness/scenarios/*.json`.  
Memory lives in `AIHarness/project.json`.
