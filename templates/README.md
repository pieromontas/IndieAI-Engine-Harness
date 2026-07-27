# MCP templates

Copy these into your **game project** or use as-is when this harness repo is your Cursor/Antigravity workspace.

## Files

| File | Use when |
| --- | --- |
| `.cursor/mcp-all-engines.json` | Cursor — all four MCP servers (3 engines + Godot assets). Rename to `mcp.json` in `.cursor/` |
| `.agents/mcp_config-all-engines.json` | Antigravity — merge into project `.agents/mcp_config.json` or global `~/.gemini/config/mcp_config.json` |

Per-engine minimal configs live under each engine’s own `templates/` folder.

## Before first use

1. Run `npm install && npm run build` in each `*/mcp-server/` (and `godot-ai-harness/assets-mcp/` if using asset tools).
2. Replace `C:/path/to/YourGodotProject` with your Godot project root if using `godot-assets`.
3. If your workspace is a **game project** (not this repo), change `args` paths to absolute paths pointing at this cloned harness repo.
4. Reload MCP in Cursor or restart Antigravity.

See [docs/MCP.md](../docs/MCP.md) for the full tool reference.
