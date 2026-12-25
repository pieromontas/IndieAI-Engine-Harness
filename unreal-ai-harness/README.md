# Unreal AI Harness

Python-first **Unreal Editor plugin** + **MCP server** (port **8788**) that gives Cursor and Antigravity eyes on a live PIE session: screenshots, probe state, log tail, JSON scenarios, console commands, and baseline image diffs.

Sibling to [`unity-ai-harness`](../unity-ai-harness/README.md) — same wire protocol, separate port, Unity setup untouched.

## What it looks like

1. Unreal Editor open, **Tools → AI Harness Status** logs `Listening on port 8788`.
2. In Cursor / Antigravity: *“Run the `smoke` scenario and fix what you see.”*
3. Agent calls `unreal_run_scenario` → JSON, plus PNGs when something fails → edits code → `unreal_refresh` → re-runs same seed → `unreal_compare_baseline` before declaring done.

```text
Cursor / Antigravity
        | MCP stdio
        v
unreal-ai-harness-mcp  --TCP 8788-->  Unreal Editor (AIHarness plugin)
        ^                                    |
        +---- PNG paths + JSON reports <-----+
              <UEProject>/AIHarness/runs/<runId>/
```

## Install into a UE project

### 1. Junction the plugin

```powershell
mklink /J "<UEProject>\Plugins\AIHarness" "<path-to-repo>\unreal-ai-harness\plugin\AIHarness"
```

(Run from an elevated prompt if needed. Or copy the folder if you prefer.)

### 2. Enable Python

**Edit → Plugins → Scripting → Python Editor Script Plugin** → enable → restart Editor.

Also ensure **AIHarness** appears under Plugins and is enabled (`EnabledByDefault` is true).

### 3. Seed scenarios

Copy [`templates/scenarios/smoke.json`](templates/scenarios/smoke.json) to:

```text
<UEProject>/AIHarness/scenarios/smoke.json
```

### 4. Tag probes

Select important actors → Details → Tags → add **`HarnessProbe`**.

### 5. MCP server

```bash
cd unreal-ai-harness/mcp-server
npm install
npm run build
```

**Cursor** — copy [`templates/.cursor/mcp.json`](templates/.cursor/mcp.json) into the UE project’s `.cursor/mcp.json` (use an absolute path to `dist/index.js` if the workspace root is the UE project). Also copy the rule from [`templates/.cursor/rules/`](templates/.cursor/rules/).

**Antigravity** — copy [`templates/.agents/mcp_config.json`](templates/.agents/mcp_config.json) and the skill under [`templates/.agents/skills/unreal-harness/`](templates/.agents/skills/unreal-harness/).

Env:

| Variable | Default | Meaning |
| --- | --- | --- |
| `UNREAL_HARNESS_PORT` | `8788` | TCP port |
| `UNREAL_HARNESS_HOST` | `127.0.0.1` | Bridge host |
| `UNREAL_HARNESS_IMAGE_WIDTH` | `768` | Downscale width |
| `UNREAL_HARNESS_SSIM_THRESHOLD` | `0.95` | Baseline pass threshold |
| `UNREAL_HARNESS_MAX_CHANGED_PERCENT` | `0.1` | Baseline fails when more than this share of the picture (in percent) visibly changed |

Offline verify (no Unreal required):

```bash
cd unreal-ai-harness/mcp-server
npm run test:e2e
```

## MCP tools

| Tool | Purpose |
| --- | --- |
| `unreal_status` | Connected? PIE? Engine version? Level? |
| `unreal_capture` | Screenshot + heuristics; image on failure, probes with `responseDetail: full` |
| `unreal_run_scenario` | JSON playbook → report, images on failure |
| `unreal_list_scenarios` | Discover scenarios |
| `unreal_scene_dump` | Actors / probes, no pixels |
| `unreal_log` | Saved/Logs tail |
| `unreal_console` | Execute console / cheat / `ce` |
| `unreal_refresh` | Reload Python (+ optional Live Coding) |
| `unreal_compare_baseline` | SSIM, pHash and `changedPercent` vs baselines |

### Token optimization (MCP v0.2)

| Param / env | Default | Meaning |
| --- | --- | --- |
| `includeImages` / `HARNESS_INCLUDE_IMAGES` | `on-failure` | Embed PNGs only when violations, `ok: false`, or baseline fails |
| `responseDetail` / `HARNESS_RESPONSE_DETAIL` | `summary` | Omit `actors`, `console` and beat timing. Console errors are still counted and quoted, and beats keep their violation codes |
| `HARNESS_MAX_IMAGES` | `3` | Cap inline images. On failure, captures with violations come first |
| `includeImages: final-only` | — | Embed only the last capture, pass or fail. `compare_baseline` treats it as `on-failure` |
| `includeImages: always` / `never` | — | Always embed the most recent captures (up to `HARNESS_MAX_IMAGES`), or none |

Full reports stay at `AIHarness/runs/<runId>/`. The MCP server checks the pixels afterwards, so black-screen and material findings (and the `ok: false` they cause) are only in the tool response. Prefer `unreal_scene_dump` before captures.

## JSON scenario format

```json
{
  "id": "smoke",
  "displayName": "Smoke Capture",
  "level": "",
  "defaultSeed": 42,
  "beats": [
    { "type": "wait", "duration": 0.5, "label": "settle" },
    { "type": "console", "command": "ce Jump", "duration": 0.2 },
    { "type": "wait_frames", "frames": 10 },
    { "type": "capture", "label": "capture" }
  ]
}
```

Beat types: `wait`, `wait_frames`, `console` (alias `input` / `command`), `capture`.

Drive gameplay via **console commands** (`UCheatManager` methods, `ce <EventName>`, input axes if your project exposes them).

## Heuristics

- **Python (state):** NaN transforms, below-floor (Z), off-screen critical probes
- **Node (pixels):** black screen, magenta missing-material, default/checker-material proxy

## Constraints

- Needs a **live Editor with GPU** (not a cooked headless server without rendering).
- Determinism is weaker than Unity phase-one (`t.MaxFPS` only); full fixed-timestep needs a later C++ port.
- Agents should not edit `.uasset` / `.umap` binaries by hand.
- `unreal_refresh` reloads Python modules; C++ still needs Live Coding or a full rebuild.

## Layout

```text
unreal-ai-harness/
  plugin/AIHarness/     Content-only .uplugin + Python
    Content/Python/
      init_unreal.py
      harness/
  mcp-server/           Node stdio MCP (port 8788)
  templates/            mcp.json, rules, skills, smoke.json
  README.md
```

## Worked agent session

```text
You: Run smoke and tell me what you see.

Agent:
  unreal_status           -> pie=false, port=8788
  unreal_run_scenario     -> violations (add includeImages: final-only to see a passing run)
  (edit code / scenario)
  unreal_refresh          -> reloaded modules
  unreal_run_scenario     -> same seed
  unreal_compare_baseline -> passed
```

## License

Use freely in your indie projects.
