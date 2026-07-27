---
name: unreal-harness
description: Use the Unreal AI Harness MCP tools to capture what the game looks like, propose fixes, and verify with seeded scenario re-runs. Use whenever developing inside an Unreal project that has the AIHarness plugin installed.
---

# Unreal AI Harness (Antigravity)

## When to use

Any visual, gameplay, animation, UI, or log-adjacent bug in an Unreal project wired to the `unreal-harness` MCP server (port 8788).

## Required loop

1. `unreal_status` — confirm Editor is listening.
2. `unreal_list_scenarios` / `unreal_run_scenario` — reproduce with a seed.
3. Read returned images + violations + implicated assets.
4. Edit **C++ / Python / JSON only** (never raw `.uasset` binaries).
5. `unreal_refresh` — reload Python; set `liveCoding: true` after C++ edits.
6. Re-run the **same** scenario + seed.
7. `unreal_compare_baseline` (or compare violation lists / images) before declaring fixed.

Green compile ≠ fixed. No accept without a re-run.

## Host project setup

- Junction plugin into `<UEProject>/Plugins/AIHarness`
- Enable **Python Editor Script Plugin**
- Tools → AI Harness Status (port 8788)
- Tag actors with `HarnessProbe`
- Put scenarios in `AIHarness/scenarios/*.json`
