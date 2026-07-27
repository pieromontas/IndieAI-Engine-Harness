# Agent notes — Unity AI Harness

This Unity project exposes a live Editor bridge for AI agents (Cursor, Antigravity).

## Before changing gameplay or visuals

1. Call `unity_status`.
2. Reproduce with `unity_run_scenario` (or `unity_capture` if no scenario exists yet).
3. After edits: `unity_refresh` → same scenario/seed again.
4. Do not claim a fix from compile success alone.

## Edit boundaries

Allowed: `.cs`, ScriptableObject assets, JSON/config.  
Avoid: hand-editing `.unity` / `.prefab` YAML fileIDs/GUIDs.

## Artifacts

Runs land in `AIHarness/runs/<runId>/` (PNG + `report.json`).  
Baselines live in `AIHarness/baselines/`.
