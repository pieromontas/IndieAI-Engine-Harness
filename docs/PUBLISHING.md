# Publishing to GitHub

This folder is a **standalone public repo** extracted from IndieAIDev. Use these steps to publish it.

## Prerequisites

- [GitHub CLI](https://cli.github.com/) (`gh`) optional but recommended
- Node.js 18+ (for building MCP servers before release tags)

## First-time publish

```powershell
cd C:\Users\piero\source\repos\pieromontas\IndieAI-Engine-Harness

# Initialize git (if not already)
git init
git branch -M main

# Build MCP servers (dist/ is gitignored — consumers build locally)
cd unity-ai-harness\mcp-server && npm install && npm run build && cd ..\..\..
cd unreal-ai-harness\mcp-server && npm install && npm run build && cd ..\..\..
cd godot-ai-harness\mcp-server && npm install && npm run build && cd ..\..\..
cd godot-ai-harness\assets-mcp && npm install && npm run build && cd ..\..

# Stage and commit
git add .
git commit -m "Initial public release: Unity, Unreal, and Godot AI harnesses"

# Create public repo and push
gh repo create IndieAI-Engine-Harness --public --source=. --remote=origin --push
```

Or create the repo manually on GitHub, then:

```powershell
git remote add origin https://github.com/pieromontas/IndieAI-Engine-Harness.git
git push -u origin main
```

## What is intentionally excluded

Root and per-engine `.gitignore` exclude:

- `node_modules/`
- `mcp-server/dist/` and `assets-mcp/dist/`
- Editor run artifacts (`.fake-aiharness/`, `.godot/`)
- `AIHarness/runs/` (documented for game projects, not this repo)

Consumers run `npm install && npm run build` in each MCP folder they use.

## Unity UPM from Git

After push, Unity projects can add the package via Git URL:

```text
https://github.com/pieromontas/IndieAI-Engine-Harness.git?path=unity-ai-harness/package
```

## Recommended repo settings

- **Description:** MCP harness plugins for Unity, Unreal, and Godot — live capture, scenarios, and baseline diffs for AI coding agents
- **Topics:** `unity`, `unreal-engine`, `godot`, `mcp`, `ai-agents`, `game-development`, `cursor`, `indie-games`
- **License:** MIT (see [LICENSE](../LICENSE))

## Updating from IndieAIDev monorepo

To refresh this standalone copy after harness changes in IndieAIDev:

```powershell
$src = "C:\Users\piero\source\repos\pieromontas\IndieAIDev"
$dest = "C:\Users\piero\source\repos\pieromontas\IndieAI-Engine-Harness"
$exclude = @('node_modules','dist','.fake-aiharness','.godot')
foreach ($h in @("unity-ai-harness","unreal-ai-harness","godot-ai-harness")) {
  Get-ChildItem "$src\$h" -Recurse -File | ForEach-Object {
    $rel = $_.FullName.Substring("$src\$h\".Length)
    $skip = $false
    foreach ($part in $exclude) { if ($rel -match "(\\|^)$([regex]::Escape($part))(\\|$)") { $skip = $true; break } }
    if ($skip) { return }
    $out = Join-Path "$dest\$h" $rel
    $dir = Split-Path $out -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    Copy-Item $_.FullName $out -Force
  }
}
```

Re-read root `README.md` and `docs/MCP.md` if new tools were added.
