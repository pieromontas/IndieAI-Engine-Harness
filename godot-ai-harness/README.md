# Godot AI Harness

GDScript **Godot 4 EditorPlugin** + **MCP server** (port **8789**) that gives Cursor and Antigravity eyes on a live Editor / Play session: screenshots, probe state, console buffer, JSON scenarios, input injection, and baseline image diffs.

Sibling to [`unity-ai-harness`](../unity-ai-harness/README.md) (8787) and [`unreal-ai-harness`](../unreal-ai-harness/README.md) (8788) — same wire protocol, separate port.

## What it looks like

1. Godot Editor open, **Project → Project Settings → Plugins → IndieAI Harness** enabled. Output shows `[AIHarness] Listening on 127.0.0.1:8789`.
2. In Cursor / Antigravity: *“Run the `smoke` scenario and fix what you see.”*
3. Agent calls `godot_run_scenario` → JSON report, plus PNGs when something fails → edits code → `godot_refresh` → re-runs same seed → `godot_compare_baseline` before declaring done.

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
| `GODOT_HARNESS_MAX_CHANGED_PERCENT` | `0.1` | Baseline fails when more than this share of the picture (in percent) visibly changed |

Offline verify (no Godot required):

```bash
cd godot-ai-harness/mcp-server
npm run test:e2e
```

## MCP tools

| Tool | Bridge method | Notes |
| --- | --- | --- |
| `godot_status` | `status` | connected, playing, version, scene, port |
| `godot_memory_get` | `memory_get` | Read `AIHarness/project.json` (floorY, clipMap, lessons) |
| `godot_memory_set` | `memory_set` | Deep-merge patch into project memory |
| `godot_console` | `console` | errors, warnings and prints from the editor and the game (Godot 4.5+) |
| `godot_refresh` | `refresh` | filesystem scan |
| `godot_capture` | `capture` | PNG, embedded on failure; probes with `responseDetail: full`; Node adds pixel heuristics |
| `godot_scene_dump` | `scene_dump` | probes + AABB/minY/anim (no pixels) |
| `godot_list_scenarios` | `list_scenarios` | `AIHarness/scenarios/*.json` |
| `godot_run_scenario` | `run_scenario` | Play + seeded beats; **stops Play when done** (pass `keepPlaying: true` to leave it open) |
| `godot_stop_play` | `stop_play` | Force-stop Editor Play mode |
| `godot_input` | `input` | InputMap action / key while playing |
| `godot_list_assets` | `list_assets` | Local kit meshes under `res://assets` |
| `godot_place_asset` | `place_asset` | Instance + **snapToGround** + AABB; auto HarnessProbe |
| `godot_set_node_props` | `set_node_props` | Tune exports (one value per step) |
| `godot_measure` | `measure` | AABB height/aspect/screen coverage for a node |
| `godot_look_at` | `look_at` | Aim Node3D yaw at target (framing) |
| `godot_set_pose` | `set_pose` | Teleport / set yaw for proof angles |
| `godot_anim_dump` | `anim_dump` | List clips + current state (AnimationTree-aware) |
| `godot_anim_play` | `anim_play` | Force-play clip (bypasses AnimationTree) |
| `godot_compare_baseline` | `compare_baseline` | SSIM, pHash and `changedPercent`, in Node |

### Placement

- Omit `position.y` (or pass XZ only) → `snapToGround` defaults **on** (raycast, else `project.json` `world.floorY`).
- Explicit `position.y` → snap **off** unless you pass `snapToGround: true`.
- Response includes `aabb.minY`, `groundHit`, `snapped`, `violations` (`floating` / `buried`).
- `autoProbe` (default true) tags the node for `godot_scene_dump`.

### Project memory (`AIHarness/project.json`)

Persists across sessions: `world.floorY`, `snapToGround`, per-asset `lastGoodPosition`, `animation.clipMap`, `lessons[]`.  
Agents should call `godot_memory_get` after `godot_status`. Never repeat a lesson with `seenCount >= 2`.

Seed template: [`templates/AIHarness/project.json`](templates/AIHarness/project.json).

### Token optimization (MCP v0.2)

Capture/scenario/compare tools accept:

| Param / env | Default | Meaning |
| --- | --- | --- |
| `includeImages` / `HARNESS_INCLUDE_IMAGES` | `on-failure` | Embed PNGs only when violations, `ok: false`, or baseline fails |
| `responseDetail` / `HARNESS_RESPONSE_DETAIL` | `summary` | Omit `actors`, `console` and beat timing. Console errors are still counted and quoted, and beats keep their violation codes |
| `HARNESS_MAX_IMAGES` | `3` | Cap inline images. On failure, captures with violations come first |
| `includeImages: final-only` | — | Embed only the last capture, pass or fail. `compare_baseline` treats it as `on-failure` |
| `includeImages: always` / `never` | — | Always embed the most recent captures (up to `HARNESS_MAX_IMAGES`), or none |

Full JSON reports remain on disk at `AIHarness/runs/<runId>/report.json`. The MCP server checks the pixels afterwards, so black-screen and material findings (and the failure they cause) are only in the tool response. Prefer `godot_scene_dump` / `godot_anim_dump` before captures.


Separate server **`godot-assets`** (no Godot required for catalog):

- `assets_kit_status` / `assets_ensure_dirs` / `assets_list` / `assets_search` / `assets_kit_guide`
- Locked kit: KayKit adventurers + animations + dungeon, Quaternius monsters
- Set `GODOT_PROJECT_ROOT` to the Godot project path
- `assets_ensure_dirs` also seeds `AIHarness/project.json` when missing

Loop: kit status → `godot_memory_get` → local search → `godot_place_asset` (snap) → `godot_scene_dump` → one-number tune.


## Scenario beats

JSON under `AIHarness/scenarios/`:

- `wait` — `{ "type": "wait", "duration": 0.5 }`
- `wait_frames` — `{ "type": "wait_frames", "frames": 3 }`
- `input` / `action` — `{ "type": "input", "action": "ui_accept", "duration": 0.2 }`
  - several keys at once: `"actions": ["move_right", "SHIFT"]`; hold without a timer: `"pressed": true`, later `"pressed": false`
  - check the animation mid-hold: `"assertAnim": { "node": "Player", "clips": ["Walk_east"], "at": 0.3 }` (`at` defaults to half the duration)
- `look_at` — `{ "type": "look_at", "node": "Player", "target": "HeroMountainNorth", "pitch": -12 }`
- `set_pose` / `teleport` — `{ "type": "set_pose", "node": "Player", "position": { "x": 0, "y": 0.15, "z": -56 }, "yaw": 180 }`
- `anim_play` — `{ "type": "anim_play", "node": "Player", "clip": "Walk", "seek": 0 }`
- `assert_anim` — `{ "type": "assert_anim", "node": "Player", "clip": "Walk", "minTime": 0, "maxTime": 1 }`
- `assert_probe` — mid-run accept check: `{ "type": "assert_probe", "probe": "HeroMountainNorth", "assert": "aabb.aspect >= 0.85" }`
- `capture` — `{ "type": "capture", "label": "camp" }` (`label` keys `accept.onBeat`)

Unknown beat types, misspelled keys and missing scenes fail the scenario before Play starts. Start a key with `_` to use it as a comment.

### Scenario options

- `waitFor` — hold the beats until a node is ready: `"waitFor": { "node": "Level", "property": "is_ready", "equals": true, "timeout": 60 }`. `property` is optional; without it the node only has to exist.
- `defaultSeed` — used when `godot_run_scenario` gets no `seed`. The game is seeded before its first `_ready`. This covers `randi()`, `randf()`, `shuffle()` and the other global functions. A game that creates its own `RandomNumberGenerator` must seed it from `Engine.get_meta("harness_seed")`. The report's `seedApplied` is `startup` when the run is reproducible, or `mid_run` when Play was already running.
- `failOnScriptErrors` — default `true`: a GDScript error in the game fails the run. Other errors are listed as warnings in `violations`.

During a harness launch, script errors are logged instead of freezing the game in the debugger. Everything the game logs is kept in `AIHarness/runs/game_log.jsonl` until the next launch.

### Accept checks (`ran` vs `passed`)

```json
"accept": [
  { "probe": "HeroMountainNorth", "assert": "aabb.height_m >= 30" },
  { "probe": "HeroMountainNorth", "assert": "aabb.aspect >= 0.85" },
  { "probe": "HeroMountainNorth", "assert": "screen.coverage_y >= 0.08", "onBeat": "camp" }
]
```

Report fields:

| Field | Meaning |
| --- | --- |
| `ran` | Scenario executed (captures worked) |
| `passed` / `ok` | Accept checks + no failed beats, script errors, black screens or magenta frames |
| `gameErrors` | Errors the game logged during the run |
| `verdict` | Human-readable PASS/FAIL reason |
| `checks[]` | Per-assert `got` / `want` / `pass` |

Probe roles (`player` / `landmark` / `prop` / `debug`) come from group `landmarks`, meta `harness_role`, or `AIHarness/project.json` → `probes.roles`. Debug probes never fail the run. Landmark heuristics warn on thin/short silhouettes.

Templates: `smoke.json`, `anim_smoke.json`.

## Agent loop

1. `godot_status`
2. `godot_memory_get`
3. `godot_measure` / `godot_scene_dump` when layout matters
4. `godot_run_scenario` with a fixed `seed` — read **`passed` + `verdict` + `checks`**, not FPS
5. Fix `.gd` / `.tscn` / JSON / `AIHarness/project.json`
6. `godot_refresh` → same scenario/seed
7. `godot_compare_baseline` or compare violations

Green parse / green FPS ≠ visual proof.

## Layout

```text
godot-ai-harness/
  addon/addons/indieai_harness/   # EditorPlugin + runtime autoload
  mcp-server/                     # Node stdio MCP
  templates/                      # Cursor + Antigravity + scenarios + project.json
  README.md
```

## Menu

**Project → Tools → AI Harness Status** (also available via tool menu) logs listen state, client count, and Play flag.
