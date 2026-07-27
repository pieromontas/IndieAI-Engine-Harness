---
name: godot-harness
description: Use the Godot AI Harness MCP tools to capture what the game looks like, propose fixes, and verify with seeded scenario re-runs. Use whenever developing inside a Godot project that has the indieai_harness addon installed.
---

# Godot AI Harness (Antigravity)

## When to use

Any visual, gameplay, animation, UI, or log-adjacent bug in a Godot project wired to the `godot-harness` MCP server (port 8789).

## Required loop

1. `godot_status` — confirm Editor is listening.
2. `godot_list_scenarios` / `godot_run_scenario` — reproduce with a seed.
3. Read returned images + violations + implicated assets.
4. Edit **GDScript / .tscn / JSON only** (prefer text scenes; avoid binary `.res` when possible).
5. `godot_refresh` — rescan filesystem.
6. Re-run the **same** scenario + seed.
7. `godot_compare_baseline` (or compare violation lists / images) before declaring fixed.

Green parse ≠ fixed. No accept without a re-run.

## Host project setup

- Junction/copy addon into `<GodotProject>/addons/indieai_harness`
- Project → Project Settings → Plugins → enable **IndieAI Harness**
- Tools → AI Harness Status (port 8789)
- Tag nodes with group `HarnessProbe`
- Put scenarios in `AIHarness/scenarios/*.json`
