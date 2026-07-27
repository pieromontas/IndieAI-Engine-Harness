---
name: unity-harness
description: Use the Unity AI Harness MCP tools to capture what the game looks like, propose fixes, and verify with seeded scenario re-runs. Use whenever developing inside a Unity project that has com.indieai.harness installed.
---

# Unity AI Harness (Antigravity)

## When to use

Any visual, gameplay, animation, UI, or compile-adjacent bug in a Unity project wired to the `unity-harness` MCP server.

## Required loop

1. `unity_status` — confirm Editor is listening.
2. `unity_list_scenarios` / `unity_run_scenario` — reproduce with a seed.
3. Read returned images + violations + implicated assets.
4. Edit **C# / ScriptableObjects / JSON only** (never raw scene YAML GUIDs).
5. `unity_refresh` — land the edit and surface compile errors.
6. Re-run the **same** scenario + seed.
7. `unity_compare_baseline` (or compare violation lists / images) before declaring fixed.

Green compile ≠ fixed. No accept without a re-run.

## Tool cheat sheet

- `unity_capture` — one frame + probes
- `unity_scene_dump` — state without pixels
- `unity_console` — filter Warning/Error
- `unity_input` — poke the live session
- `unity_compare_baseline` — SSIM/pHash accept-reject

## Host project setup

- UPM: `com.indieai.harness` from `unity-ai-harness/package`
- Window → IndieAI → AI Harness (port 8787)
- Enter Play Mode Options: disable Reload Domain
- Tag important actors with `HarnessProbe`
- Create scenarios via Assets → Create → IndieAI → Harness Scenario
- Poll scripted input from gameplay code via `IndieAI.Harness.HarnessInput`
