# Unity AI Harness

Reusable **UPM package** + **MCP server** that gives Cursor and Antigravity eyes on a live Unity Editor session: screenshots, probe state, console, metrics, seeded scenarios, and baseline image diffs.

## What it looks like

1. Unity Editor open, Play mode ready, **Window → IndieAI → AI Harness** shows `Connected — port 8787`.
2. In Cursor / Antigravity you ask: *"The sword clips the shield on parry. Run the `parry` scenario and fix it."*
3. The agent calls `unity_run_scenario` → gets a JSON report (heuristic violations, metrics, console errors), plus PNGs when something fails → edits C# → `unity_refresh` → re-runs the same seed → `unity_compare_baseline` / violation check before declaring done.

```text
Cursor / Antigravity
        | MCP stdio
        v
unity-ai-harness-mcp  --TCP 8787-->  Unity Editor (com.indieai.harness)
        ^                                    |
        +---- PNG paths + JSON reports <-----+
              AIHarness/runs/<runId>/
```

## Install into a Unity project

### 1. UPM package (git or local)

**Local path** (this repo):

1. Open the target Unity project.
2. **Window → Package Manager → + → Add package from disk…**
3. Select [`package/package.json`](package/package.json).

**Git URL** (public repo):

```
https://github.com/pieromontas/IndieAI-Engine-Harness.git?path=unity-ai-harness/package
```

Package name: `com.indieai.harness` (Unity 2021.3+).

### 2. Enter Play Mode Options (important)

**Edit → Project Settings → Editor → Enter Play Mode Options**

- Enable Enter Play Mode Options
- **Disable Reload Domain**
- (Recommended) Disable Reload Scene

Without this, each Play mode entry domain-reloads and deferred scenario callbacks are lost / slow (10–30s).

### 3. Tag actors + create a scenario

1. Add **IndieAI → Harness Probe** to characters / weapons / UI roots you care about.
2. **Assets → Create → IndieAI → Harness Scenario**
3. Set `scenarioId`, optional `sceneName`, `defaultSeed`, and beats:
   - `Wait` / `WaitFrames`
   - `Input` (action name + duration)
   - `Capture`

Example beat list for a parry check:

| Type | Duration | Action |
| --- | --- | --- |
| Wait | 0.5 | |
| Input | 0.2 | Attack |
| Wait | 0.3 | |
| Capture | | |

### 4. Wire gameplay input (optional)

From your player controller, poll harness input so scenarios can drive the game:

```csharp
using IndieAI.Harness;

if (HarnessInput.IsActive("Attack") || Input.GetButtonDown("Fire1"))
    DoAttack();

float move = Input.GetAxis("Horizontal");
if (HarnessInput.IsActive("MoveRight")) move = 1f;
```

### 5. MCP server for Cursor + Antigravity

```bash
cd unity-ai-harness/mcp-server
npm install
npm run build
```

**Cursor** — copy [`templates/.cursor/mcp.json`](templates/.cursor/mcp.json) into the Unity project’s `.cursor/mcp.json` (adjust the path to `dist/index.js`). Also copy [`templates/.cursor/rules/unity-harness.mdc`](templates/.cursor/rules/unity-harness.mdc).

**Antigravity** — copy [`templates/.agents/mcp_config.json`](templates/.agents/mcp_config.json) to the Unity project’s `.agents/mcp_config.json`, and the skill from [`templates/.agents/skills/unity-harness/`](templates/.agents/skills/unity-harness/). Global alternative: `~/.gemini/config/mcp_config.json`.

Env:

| Variable | Default | Meaning |
| --- | --- | --- |
| `UNITY_HARNESS_PORT` | `8787` | TCP port (must match Editor) |
| `UNITY_HARNESS_HOST` | `127.0.0.1` | Bridge host |
| `UNITY_HARNESS_IMAGE_WIDTH` | `768` | Downscale width sent to the model |
| `UNITY_HARNESS_SSIM_THRESHOLD` | `0.95` | Baseline pass threshold |

Port override in Editor: **Window → IndieAI → AI Harness** or `EditorPrefs` key `IndieAI.Harness.Port`.

Smoke-test the TCP client (Unity may be closed):

```bash
cd unity-ai-harness/mcp-server
npm run smoke
```

## MCP tools

| Tool | Purpose |
| --- | --- |
| `unity_status` | Connected? Playing? Compiling? Scene? |
| `unity_capture` | Screenshot + heuristics; image on failure, probes with `responseDetail: full` |
| `unity_run_scenario` | Seeded playbook → report, images on failure |
| `unity_list_scenarios` | Discover Scenario assets |
| `unity_scene_dump` | Hierarchy / probes, no pixels |
| `unity_console` | Log buffer |
| `unity_input` | Queue scripted input |
| `unity_refresh` | `AssetDatabase.Refresh` + compile wait |
| `unity_compare_baseline` | SSIM + pHash vs `AIHarness/baselines/` |

### Token optimization (MCP v0.2)

| Param / env | Default | Meaning |
| --- | --- | --- |
| `includeImages` / `HARNESS_INCLUDE_IMAGES` | `on-failure` | Embed PNGs only when violations, `ok: false`, or baseline fails |
| `responseDetail` / `HARNESS_RESPONSE_DETAIL` | `summary` | Omit `actors`, `console` and beat timing. Console errors are still counted and quoted, and beats keep their violation codes |
| `HARNESS_MAX_IMAGES` | `3` | Cap inline images. On failure, captures with violations come first |
| `includeImages: final-only` | — | Embed only the last capture, pass or fail. `compare_baseline` treats it as `on-failure` |
| `includeImages: always` / `never` | — | Always embed the most recent captures (up to `HARNESS_MAX_IMAGES`), or none |

Full reports stay at `AIHarness/runs/<runId>/`. Prefer `unity_scene_dump` before captures.

## Artifacts

```text
<UnityProject>/
  AIHarness/
    runs/<runId>/
      beat_00.png
      report.json
      capture.json
    baselines/
      parry.png
```

Add to `.gitignore` if you do not want run churn in git:

```gitignore
AIHarness/runs/
```

Keep selected baselines committed for regression.

## Worked agent session

```text
You: Sword clips shield on parry. Fix it.

Agent:
  unity_status            -> playing=false, connected=true
  unity_list_scenarios    -> [{ id: "parry", beats: 4 }]
  unity_run_scenario      -> violations (add includeImages: final-only to see a passing run)
  (edit PlayerParry.cs socket offset)
  unity_refresh           -> compiled, no errors
  unity_run_scenario      -> same seed
  unity_compare_baseline  -> ssim 0.98 vs baselines/parry.png -> passed
```

## Constraints

- Needs a **live Editor with GPU** — not `-batchmode -nographics`.
- Agents should not edit scene/prefab YAML by hand.
- Heuristics catch black screens, magenta shaders, NaNs, below-floor, off-screen critical probes, UI overlap, and slow frames; aesthetics still need a human/VLM look at escalated images.

## Layout

```text
unity-ai-harness/
  package/           UPM com.indieai.harness
    Runtime/         Capture, probes, scenarios, heuristics
    Editor/          TCP bridge, handlers, window
  mcp-server/        Node stdio MCP (Cursor + Antigravity)
  templates/         mcp.json, rules, skills, AGENTS.md snippet
  README.md
```

## License

Use freely in your indie projects.
