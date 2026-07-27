# Agent notes — Unreal AI Harness

This Unreal project exposes a live Editor bridge for AI agents (Cursor, Antigravity) on port **8788**.

## Before changing gameplay or visuals

1. Call `unreal_status`.
2. Reproduce with `unreal_run_scenario` (or `unreal_capture` if no scenario exists yet).
3. After edits: `unreal_refresh` → same scenario/seed again.
4. Do not claim a fix from compile success alone.

## Edit boundaries

Allowed: `.cpp` / `.h`, Python under the plugin, JSON scenarios/config.  
Avoid: hand-editing `.uasset` / `.umap` binaries.

## Artifacts

Runs land in `AIHarness/runs/<runId>/` (PNG + `report.json`).  
Baselines live in `AIHarness/baselines/`.  
Scenarios live in `AIHarness/scenarios/*.json`.
