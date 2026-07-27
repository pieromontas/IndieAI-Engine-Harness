# Agent notes — Godot AI Harness

This Godot project exposes a live Editor bridge for AI agents (Cursor, Antigravity) on port **8789**.

## Before changing gameplay or visuals

1. Call `godot_status`.
2. Reproduce with `godot_run_scenario` (or `godot_capture` if no scenario exists yet).
3. After edits: `godot_refresh` → same scenario/seed again.
4. Do not claim a fix from script parse success alone.

## Edit boundaries

Allowed: `.gd`, `.tscn` (text), JSON scenarios/config.  
Avoid: casual edits to binary `.res` / imported assets.

## Artifacts

Runs land in `AIHarness/runs/<runId>/` (PNG + `report.json`).  
Baselines live in `AIHarness/baselines/`.  
Scenarios live in `AIHarness/scenarios/*.json`.
