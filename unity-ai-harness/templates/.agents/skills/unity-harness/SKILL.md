---
name: unity-harness
description: Use the Unity AI Harness MCP tools to capture what the game looks like, propose fixes, and verify with seeded scenario re-runs. Use whenever developing inside a Unity project that has com.indieai.harness installed.
---

# Unity AI Harness (Antigravity)

## When to use

Any visual, gameplay, animation, UI, or compile-adjacent bug in a Unity project wired to the `unity-harness` MCP server.

## Required loop

1. `unity_status` — confirm Editor is listening.
2. `unity_scene_dump` — probe state without pixels (cheap).
3. `unity_list_scenarios` / `unity_run_scenario` with default **`includeImages: on-failure`** — reproduce with a seed.
4. Read **violations + consoleErrors + metrics** first; images are attached only when `imagesAttached > 0`.
5. Edit **C# / ScriptableObjects / JSON only** (never raw scene YAML GUIDs).
6. `unity_refresh` — land the edit and surface compile errors. It stops Play mode first.
7. Re-run the **same** scenario + seed.
8. `unity_compare_baseline` with default **`includeImages: on-failure`** before declaring fixed.

The checks cannot see every visual bug (clipping, wrong pose, bad layout). If the bug is visual and the run reports no violations, re-run with `includeImages: final-only`, or `always` for several beats. Use `responseDetail: full` only when debugging.

Green compile ≠ fixed. No accept without a re-run.

## Token defaults (MCP v0.2)

- `HARNESS_INCLUDE_IMAGES=on-failure` — skip PNGs when heuristics pass
- `HARNESS_RESPONSE_DETAIL=summary` — omit actors, console and beat timing (console errors are still reported)
- `unity_console` with `limit: 20` — avoid log dumps

## Tool cheat sheet

- `unity_capture` — one frame; add `includeImages: always` to see it and `responseDetail: full` for probes
- `unity_scene_dump` — state without pixels
- `unity_console` — filter Warning/Error
- `unity_input` — hold an action in the live session for `duration` seconds
- `unity_compare_baseline` — accept or reject; `changedPercent` over `maxChangedPercent` means something visibly changed, even when SSIM is high

## Host project setup

- UPM: `com.indieai.harness` from `unity-ai-harness/package`
- Window → IndieAI → AI Harness (port 8787)
- Enter Play Mode Options: disable Reload Domain (optional, makes runs start faster)
- Tag important actors with `HarnessProbe`
- Create scenarios via Assets → Create → IndieAI → Harness Scenario
- Poll scripted input from gameplay code via `IndieAI.Harness.HarnessInput`
