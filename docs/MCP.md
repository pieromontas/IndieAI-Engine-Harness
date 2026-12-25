# MCP reference — IndieAI Engine Harness

All harness MCP servers speak **stdio** (Model Context Protocol) and bridge to the live editor over **TCP** on localhost.

## Ports (defaults)

| Server | Env var | Default |
| --- | --- | --- |
| Unity | `UNITY_HARNESS_PORT` | `8787` |
| Unreal | `UNREAL_HARNESS_PORT` | `8788` |
| Godot (editor) | `GODOT_HARNESS_PORT` | `8789` |
| Godot (runtime Play) | (internal) | `8790` |

Host defaults to `127.0.0.1` via `*_HARNESS_HOST`.

Shared image / baseline env (all engines):

| Variable | Default | Meaning |
| --- | --- | --- |
| `*_HARNESS_IMAGE_WIDTH` | `768` | Downscale width for captures sent to the model |
| `*_HARNESS_SSIM_THRESHOLD` | `0.95` | Baseline compare pass threshold |
| `*_HARNESS_MAX_CHANGED_PERCENT` | `0.1` | Baseline fails when more than this share of the picture (in percent) visibly changed |
| `HARNESS_INCLUDE_IMAGES` | `on-failure` | When PNGs are embedded: `never`, `on-failure`, `final-only`, `always` |
| `HARNESS_RESPONSE_DETAIL` | `summary` | `summary` leaves out probe actors and raw console; `full` returns everything |
| `HARNESS_MAX_IMAGES` | `3` | Most images embedded in one response |

Passing runs embed no images by default. The capture, scenario and compare tools also take `includeImages`, and capture and scenario take `responseDetail`, to override this per call.

Godot assets catalog (separate MCP):

| Variable | Required | Meaning |
| --- | --- | --- |
| `GODOT_PROJECT_ROOT` | Yes | Absolute path to the Godot game project (for `res://assets` scan) |

---

## Cursor configuration

Place in **your game project** `.cursor/mcp.json` (or this repo root if you open the harness repo directly).

### Single engine — workspace is the harness repo

Paths are relative to repo root. Example for Godot:

```json
{
  "mcpServers": {
    "godot-harness": {
      "command": "node",
      "args": ["godot-ai-harness/mcp-server/dist/index.js"],
      "env": {
        "GODOT_HARNESS_PORT": "8789",
        "GODOT_HARNESS_HOST": "127.0.0.1"
      }
    }
  }
}
```

Engine-specific templates: `unity-ai-harness/templates/.cursor/mcp.json`, etc.

### Single engine — workspace is your game project

Use an **absolute path** to the built MCP server:

```json
{
  "mcpServers": {
    "godot-harness": {
      "command": "node",
      "args": [
        "C:/path/to/IndieAI-Engine-Harness/godot-ai-harness/mcp-server/dist/index.js"
      ],
      "env": {
        "GODOT_HARNESS_PORT": "8789"
      }
    }
  }
}
```

On Windows, forward slashes in JSON paths are fine.

### All three engines at once

Copy [`templates/.cursor/mcp-all-engines.json`](../templates/.cursor/mcp-all-engines.json) and adjust paths. Only enable servers for editors you have running.

### Godot local assets (optional)

Add a second server entry:

```json
"godot-assets": {
  "command": "node",
  "args": ["C:/path/to/IndieAI-Engine-Harness/godot-ai-harness/assets-mcp/dist/index.js"],
  "env": {
    "GODOT_PROJECT_ROOT": "C:/path/to/YourGodotProject"
  }
}
```

---

## Antigravity configuration

**Per project:** copy `templates/.agents/mcp_config.json` from each engine folder into your game project’s `.agents/mcp_config.json`.

**Global (all projects):** merge entries into `~/.gemini/config/mcp_config.json` on Windows:

```text
C:\Users\<you>\.gemini\config\mcp_config.json
```

Combined example: [`templates/.agents/mcp_config-all-engines.json`](../templates/.agents/mcp_config-all-engines.json).

Reload Antigravity / restart MCP after edits.

---

## Unity MCP tools (`unity-harness`)

| Tool | Purpose |
| --- | --- |
| `unity_status` | Connected? Playing? Compiling? Active scene? |
| `unity_capture` | Screenshot + heuristics; probes with `responseDetail: full` |
| `unity_run_scenario` | Seeded ScriptableObject scenario → report, PNGs on failure |
| `unity_list_scenarios` | List Harness Scenario assets |
| `unity_scene_dump` | Hierarchy / probes without pixels |
| `unity_console` | Editor log ring buffer |
| `unity_input` | Hold a scripted input for a given time in Play mode |
| `unity_refresh` | Stops Play mode, imports changes, waits for compilation, returns compile errors |
| `unity_compare_baseline` | SSIM, perceptual hash and `changedPercent` vs `AIHarness/baselines/` |

---

## Unreal MCP tools (`unreal-harness`)

| Tool | Purpose |
| --- | --- |
| `unreal_status` | Connected? PIE active? Engine version? Level? |
| `unreal_capture` | Viewport screenshot + heuristics; probes with `responseDetail: full` |
| `unreal_run_scenario` | JSON scenario under `AIHarness/scenarios/` |
| `unreal_list_scenarios` | Discover scenario JSON files |
| `unreal_scene_dump` | Actors / probes, no pixels |
| `unreal_log` | Saved/Logs tail |
| `unreal_console` | Execute console / cheat commands |
| `unreal_refresh` | Reload Python harness module |
| `unreal_compare_baseline` | SSIM, pHash and `changedPercent` vs baselines |

---

## Godot MCP tools (`godot-harness`)

| Tool | Bridge method | Notes |
| --- | --- | --- |
| `godot_status` | `status` | connected, playing, version, scene, port |
| `godot_console` | `console` | Harness log ring buffer |
| `godot_refresh` | `refresh` | Filesystem scan / script reload |
| `godot_capture` | `capture` | PNG; probes with `responseDetail: full`; Node adds pixel heuristics |
| `godot_scene_dump` | `scene_dump` | Probes and scene tree, no pixels |
| `godot_list_scenarios` | `list_scenarios` | `AIHarness/scenarios/*.json` |
| `godot_run_scenario` | `run_scenario` | Play + seeded beats; **stops Play when done** unless `keepPlaying: true` |
| `godot_stop_play` | `stop_play` | Force-stop Editor Play mode |
| `godot_input` | `input` | InputMap action / key while playing |
| `godot_measure` | `measure` | AABB height / aspect / screen coverage of a node |
| `godot_look_at` | `look_at` | Aim a Node3D at a target |
| `godot_set_pose` | `set_pose` | Teleport or turn a Node3D |
| `godot_anim_dump` | `anim_dump` | Clips and current animation state |
| `godot_anim_play` | `anim_play` | Force-play a clip |
| `godot_memory_get` | `memory_get` | Read `AIHarness/project.json` |
| `godot_memory_set` | `memory_set` | Merge into `AIHarness/project.json` |
| `godot_list_assets` | `list_assets` | Local kit meshes under `res://assets` |
| `godot_place_asset` | `place_asset` | Instance GLB/scene into edited scene |
| `godot_set_node_props` | `set_node_props` | Tune node exports (one property per call) |
| `godot_compare_baseline` | `compare_baseline` | SSIM, pHash and `changedPercent` (computed in Node) |

During **Play**, the editor proxies capture/input to runtime port **8790**.

---

## Godot assets MCP tools (`godot-assets`)

Separate stdio server — catalog only, Godot can be closed.

| Tool | Purpose |
| --- | --- |
| `assets_kit_status` | Which kit folders exist vs `kit.json` roles |
| `assets_ensure_dirs` | Create expected kit directory tree |
| `assets_list` | List files under a kit role path |
| `assets_search` | Filename / path substring search |
| `assets_kit_guide` | Human-readable kit layout + workflow hints |

Recommended loop: `assets_kit_status` → `assets_search` → `godot_place_asset` → `godot_capture` → `godot_set_node_props` (one number) → capture again.

---

## Agent skills & rules

Each engine ships Cursor/Antigravity guidance under `*/templates/`:

| Engine | Skill | Rule |
| --- | --- | --- |
| Unity | `.agents/skills/unity-harness/SKILL.md` | `.cursor/rules/unity-harness.mdc` |
| Unreal | `.agents/skills/unreal-harness/SKILL.md` | `.cursor/rules/unreal-harness.mdc` |
| Godot | `.agents/skills/godot-harness/SKILL.md` | `.cursor/rules/godot-harness.mdc` |
| Godot kit | `.agents/skills/godot-local-kit/SKILL.md` | — |

Copy into your game project’s `.agents/` and `.cursor/rules/` when using agents for day-to-day dev.

---

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| `ECONNREFUSED` on harness port | Enable the plugin; confirm Output shows “Listening on port …” |
| MCP tool missing in IDE | Reload MCP; verify `dist/index.js` exists (`npm run build`) |
| Godot capture timeout in editor | Use `godot_run_scenario` (Play mode) or check runtime port 8790 |
| e2e test hangs | Live editor on same port — set `*_HARNESS_PORT=8799` for test run |
| Wrong scene edited (Godot) | Open the target `.tscn` in the editor before `godot_place_asset` |

Artifacts land under `<GameProject>/AIHarness/runs/<runId>/`. Add `AIHarness/runs/` to your game project `.gitignore` if you do not want run churn in git.
