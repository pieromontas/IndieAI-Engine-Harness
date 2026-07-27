# Godot AI Harness

GDScript **Godot 4 EditorPlugin** + **MCP server** (port **8789**) that gives Cursor and Antigravity eyes on a live Editor / Play session: screenshots, probe state, console buffer, JSON scenarios, input injection, and baseline image diffs.

Sibling to [`unity-ai-harness`](../unity-ai-harness/README.md) (8787) and [`unreal-ai-harness`](../unreal-ai-harness/README.md) (8788) — same wire protocol, separate port.

## What it looks like

1. Godot Editor open, **Project → Project Settings → Plugins → IndieAI Harness** enabled. Output shows `[AIHarness] Listening on 127.0.0.1:8789`.
2. In Cursor / Antigravity: *“Run the `smoke` scenario and fix what you see.”*
3. Agent calls `godot_run_scenario` → PNGs + JSON → edits code → `godot_refresh` → re-runs same seed → `godot_compare_baseline` before declaring done.

```text
Cursor / Antigravity
        | MCP stdio
        v
godot-ai-harness-mcp  --TCP 8789-->  Godot Editor (addons/indieai_harness)
        ^                                    |
        +---- PNG paths + JSON reports <-----+
              <GodotProject>/AIHarness/runs/<runId>/
```

During **Play**, a runtime autoload also listens on **8790** so captures/input hit the game viewport (editor proxies to it).

## Install into a Godot 4 project

### 1. Junction the addon

```powershell
mklink /J "<GodotProject>\addons\indieai_harness" "<path-to-repo>\godot-ai-harness\addon\addons\indieai_harness"
```

(Or copy the folder. Create `addons\` first if needed.)

### 2. Enable the plugin

**Project → Project Settings → Plugins → IndieAI Harness → Enable.**

The plugin registers autoload `IndieAIHarnessRuntime` for Play-mode capture.

### 3. Seed scenarios

Copy [`templates/scenarios/smoke.json`](templates/scenarios/smoke.json) to:

```text
<GodotProject>/AIHarness/scenarios/smoke.json
```

### 4. Tag probes

Select important nodes → Node → Groups → add **`HarnessProbe`**  
(or attach `harness_probe.gd` from the addon).

### 5. MCP server

```bash
cd godot-ai-harness/mcp-server
npm install
npm run build
```

**Cursor** — copy [`templates/.cursor/mcp.json`](templates/.cursor/mcp.json) into the Godot project’s `.cursor/mcp.json` (use an absolute path to `dist/index.js` if the workspace root is the Godot project). Also copy the rule from [`templates/.cursor/rules/`](templates/.cursor/rules/).

**Antigravity** — copy [`templates/.agents/mcp_config.json`](templates/.agents/mcp_config.json) and the skill under [`templates/.agents/skills/godot-harness/`](templates/.agents/skills/godot-harness/).

Env:

| Variable | Default | Meaning |
| --- | --- | --- |
| `GODOT_HARNESS_PORT` | `8789` | Editor TCP port |
| `GODOT_HARNESS_HOST` | `127.0.0.1` | Bridge host |
| `GODOT_HARNESS_IMAGE_WIDTH` | `768` | Downscale width |
| `GODOT_HARNESS_SSIM_THRESHOLD` | `0.95` | Baseline pass threshold |

Offline verify (no Godot required):

```bash
cd godot-ai-harness/mcp-server
npm run test:e2e
```

## MCP tools

| Tool | Bridge method | Notes |
| --- | --- | --- |
| `godot_status` | `status` | connected, playing, version, scene, port |
| `godot_console` | `console` | harness log ring buffer |
| `godot_refresh` | `refresh` | filesystem scan |
| `godot_capture` | `capture` | PNG + probes; Node adds pixel heuristics |
| `godot_scene_dump` | `scene_dump` | probes, no pixels |
| `godot_list_scenarios` | `list_scenarios` | `AIHarness/scenarios/*.json` |
| `godot_run_scenario` | `run_scenario` | Play + seeded beats; **stops Play when done** (pass `keepPlaying: true` to leave it open) |
| `godot_stop_play` | `stop_play` | Force-stop Editor Play mode |
| `godot_input` | `input` | InputMap action / key while playing |
| `godot_list_assets` | `list_assets` | Local kit meshes under `res://assets` |
| `godot_place_asset` | `place_asset` | Instance GLB/scene into edited scene |
| `godot_set_node_props` | `set_node_props` | Tune exports (one value per step) |
| `godot_compare_baseline` | `compare_baseline` | SSIM + pHash in Node |

### Local asset MCP (`assets-mcp/`)

Separate server **`godot-assets`** (no Godot required for catalog):

- `assets_kit_status` / `assets_ensure_dirs` / `assets_list` / `assets_search` / `assets_kit_guide`
- Locked kit: KayKit adventurers + animations + dungeon, Quaternius monsters
- Set `GODOT_PROJECT_ROOT` to the Godot project path

Loop: kit status → local search → `godot_place_asset` → `godot_capture` → one-number tune.


## Scenario beats

JSON under `AIHarness/scenarios/`:

- `wait` — `{ "type": "wait", "duration": 0.5 }`
- `wait_frames` — `{ "type": "wait_frames", "frames": 3 }`
- `input` / `action` — `{ "type": "input", "action": "ui_accept", "duration": 0.2 }`
- `capture` — `{ "type": "capture", "label": "after_jump" }`

## Agent loop

1. `godot_status`
2. `godot_run_scenario` with `scenario: "smoke"` and a fixed `seed`
3. Fix `.gd` / `.tscn` / JSON
4. `godot_refresh` → same scenario/seed
5. `godot_compare_baseline` or compare violations

## Layout

```text
godot-ai-harness/
  addon/addons/indieai_harness/   # EditorPlugin + runtime autoload
  mcp-server/                     # Node stdio MCP
  templates/                      # Cursor + Antigravity + smoke.json
  README.md
```

## Menu

**Project → Tools → AI Harness Status** (also available via tool menu) logs listen state, client count, and Play flag.
