---
name: unreal-harness
description: Use the Unreal AI Harness MCP tools to capture what the game looks like, propose fixes, and verify with seeded scenario re-runs. Use whenever developing inside an Unreal project that has the AIHarness plugin installed.
---

# Unreal AI Harness (Antigravity)

## When to use

Any visual, gameplay, animation, UI, or log-adjacent bug in an Unreal project wired to the `unreal-harness` MCP server (port 8788).

## Required loop

1. `unreal_status` — confirm Editor is listening.
2. `unreal_scene_dump` — probe state without pixels (cheap).
3. `unreal_list_scenarios` / `unreal_run_scenario` with default **`includeImages: on-failure`** — reproduce with a seed.
4. Read **violations + consoleErrors + metrics** first; images are attached only when `imagesAttached > 0`.
5. Edit **C++ / Python / JSON only** (never raw `.uasset` binaries).
6. `unreal_refresh` — reload Python; set `liveCoding: true` after C++ edits.
7. Re-run the **same** scenario + seed.
8. `unreal_compare_baseline` with default **`includeImages: on-failure`** before declaring fixed.

The checks cannot see every visual bug (clipping, wrong pose, bad layout). If the bug is visual and the run reports no violations, re-run with `includeImages: final-only`, or `always` for several beats. Use `responseDetail: full` only when debugging.

Green compile ≠ fixed. No accept without a re-run.

## Token defaults (MCP v0.2)

- `HARNESS_INCLUDE_IMAGES=on-failure` — skip PNGs when heuristics pass
- `HARNESS_RESPONSE_DETAIL=summary` — omit actors, console and beat timing (console errors are still reported)
- `unreal_log` with `limit: 20` — avoid log dumps

## Host project setup

- Junction plugin into `<UEProject>/Plugins/AIHarness`
- Enable **Python Editor Script Plugin**
- Tools → AI Harness Status (port 8788)
- Tag actors with `HarnessProbe`
- Put scenarios in `AIHarness/scenarios/*.json`
