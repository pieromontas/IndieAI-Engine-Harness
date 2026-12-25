# IndieAI Engine Harness

Open-source **AI agent harnesses** for **Unity**, **Unreal Engine**, and **Godot 4**. Each engine ships an editor plugin plus a Node.js **MCP server** so Cursor, Antigravity, and other MCP clients can see live play sessions: screenshots, probe state, logs, seeded scenarios, and baseline image diffs.

All three engines share the same wire protocol (TCP `127.0.0.1`, 4-byte big-endian length + JSON) on **separate ports** so you can run multiple editors at once.

| Engine | Port | Plugin location | MCP server |
| --- | --- | --- | --- |
| [Unity](unity-ai-harness/README.md) | **8787** | UPM `com.indieai.harness` | `unity-ai-harness/mcp-server/` |
| [Unreal](unreal-ai-harness/README.md) | **8788** | `Plugins/AIHarness` | `unreal-ai-harness/mcp-server/` |
| [Godot](godot-ai-harness/README.md) | **8789** (+ **8790** at runtime) | `addons/indieai_harness` | `godot-ai-harness/mcp-server/` |

Godot also includes a separate **local asset catalog** MCP (`godot-ai-harness/assets-mcp/`) for KayKit / Quaternius kit workflows — no running Godot required for search/list.

## Architecture

```text
Cursor / Antigravity / Claude Desktop
        | MCP stdio (JSON-RPC)
        v
  *-ai-harness/mcp-server   --TCP-->   Live Editor + Play session
        ^                                    |
        +---- PNG paths + JSON reports <-----+
              <GameProject>/AIHarness/runs/<runId>/
```

Typical agent loop:

1. `*_status` — editor connected? playing?
2. `*_run_scenario` or `*_capture` — get a report with violations and metrics, plus images on failure
3. Edit game code (not scene YAML by hand)
4. `*_refresh` — recompile / reload scripts
5. Re-run same seed → `*_compare_baseline` before declaring done

## Quick start

### 1. Clone and build MCP servers

Requires **Node.js 18+**.

```bash
git clone https://github.com/pieromontas/IndieAI-Engine-Harness.git
cd IndieAI-Engine-Harness

# Build all three (or only the engine you use)
cd unity-ai-harness/mcp-server && npm install && npm run build && cd ../..
cd unreal-ai-harness/mcp-server && npm install && npm run build && cd ../..
cd godot-ai-harness/mcp-server && npm install && npm run build && cd ../..
cd godot-ai-harness/assets-mcp && npm install && npm run build && cd ../..
```

### 2. Install the plugin into your game project

Follow the engine-specific README:

- [Unity install](unity-ai-harness/README.md#install-into-a-unity-project)
- [Unreal install](unreal-ai-harness/README.md#install-into-a-ue-project)
- [Godot install](godot-ai-harness/README.md#install-into-a-godot-4-project)

Use a **junction/symlink** from your game project to this repo’s plugin folder so harness updates stay in one place.

### 3. Wire MCP in your IDE

Copy templates from [`templates/`](templates/) into your **game project** workspace (not necessarily this repo):

- **Cursor:** `.cursor/mcp.json` — see [docs/MCP.md](docs/MCP.md)
- **Antigravity:** `.agents/mcp_config.json` or global `~/.gemini/config/mcp_config.json`

Use an **absolute path** to `dist/index.js` when your workspace root is the game project. Use **relative paths** when this harness repo *is* your workspace.

Reload MCP after config changes.

## Documentation

| Doc | Contents |
| --- | --- |
| [docs/MCP.md](docs/MCP.md) | All MCP tools, env vars, config examples |
| [docs/PUBLISHING.md](docs/PUBLISHING.md) | GitHub setup, release checklist |
| [unity-ai-harness/README.md](unity-ai-harness/README.md) | Unity UPM package, Play Mode options, probes |
| [unreal-ai-harness/README.md](unreal-ai-harness/README.md) | UE Python plugin, PIE, scenarios |
| [godot-ai-harness/README.md](godot-ai-harness/README.md) | Godot addon, runtime port 8790, asset tools |

Each engine folder also has `templates/` with ready-made `.cursor/mcp.json`, Antigravity configs, agent skills, and a smoke scenario.

## Offline testing

The Unreal and Godot MCP servers include fake-bridge e2e tests — no live editor required:

```bash
cd unity-ai-harness/mcp-server && npm run smoke   # connection check only, no fake bridge yet
cd unreal-ai-harness/mcp-server && npm run test:e2e
cd godot-ai-harness/mcp-server && npm run test:e2e
```

If a live editor already listens on the default port, set `*_HARNESS_PORT` to a free port for e2e.

## Repo layout

```text
IndieAI-Engine-Harness/
  unity-ai-harness/     UPM package + mcp-server + templates
  unreal-ai-harness/    UE plugin + mcp-server + templates
  godot-ai-harness/     Godot addon + mcp-server + assets-mcp + templates
  docs/                 Shared MCP and publishing docs
  templates/            Combined multi-engine MCP examples
  LICENSE
  README.md
```

## License

[MIT](LICENSE) — use freely in indie and commercial projects.

## Related

This repo was extracted from the private IndieAIDev monorepo (browser game + harness experiments). Game code stays there; harness plugins live here for public reuse.
