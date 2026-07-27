#!/usr/bin/env node
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import { ensureKitDirs, kitStatus, listAssets, loadKit, resolveProjectRoot } from "./catalog.js";

const server = new McpServer({
  name: "godot-assets",
  version: "0.1.0",
});

function textResult(data: unknown) {
  return { content: [{ type: "text" as const, text: JSON.stringify(data, null, 2) }] };
}

function errorResult(err: unknown) {
  const message = err instanceof Error ? err.message : String(err);
  return { content: [{ type: "text" as const, text: `Error: ${message}` }], isError: true as const };
}

server.tool(
  "assets_kit_status",
  "Show locked KayKit/Quaternius kit status for the Godot project: which roles have local meshes, missing dirs, download URLs. Local-first — do not browse itch if roles are ready.",
  {
    projectRoot: z
      .string()
      .optional()
      .describe("Godot project root (folder with project.godot). Defaults to GODOT_PROJECT_ROOT or Kiyo."),
  },
  async ({ projectRoot }) => {
    try {
      return textResult(kitStatus(projectRoot));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "assets_ensure_dirs",
  "Create the locked kit folder layout under the Godot project (kaykit/quaternius + AIHarness/scenarios + CREDITS.md).",
  {
    projectRoot: z.string().optional(),
  },
  async ({ projectRoot }) => {
    try {
      return textResult(await ensureKitDirs(projectRoot));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "assets_list",
  "List local mesh/scene assets under kit folders. Prefer this over web search.",
  {
    projectRoot: z.string().optional(),
    role: z
      .enum(["player", "player_anims", "map", "monsters", "other"])
      .optional()
      .describe("Filter by kit role."),
    query: z.string().optional().describe("Substring filter on filename/path."),
    extensions: z
      .array(z.string())
      .optional()
      .describe("e.g. [\"glb\",\"gltf\"]. Default: all known asset extensions."),
    limit: z.number().int().positive().max(200).optional(),
  },
  async ({ projectRoot, role, query, extensions, limit }) => {
    try {
      return textResult(
        listAssets({
          projectRoot,
          role: role === "other" ? undefined : role,
          query,
          extensions,
          limit,
        }),
      );
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "assets_search",
  "Search local kit assets by query (same as assets_list with query). Does NOT search the internet.",
  {
    query: z.string().describe("Search string, e.g. knight, slime, floor."),
    role: z.enum(["player", "player_anims", "map", "monsters"]).optional(),
    projectRoot: z.string().optional(),
    limit: z.number().int().positive().max(100).optional(),
  },
  async ({ query, role, projectRoot, limit }) => {
    try {
      return textResult(
        listAssets({
          projectRoot,
          role,
          query,
          extensions: [".glb", ".gltf", ".fbx", ".tscn"],
          limit: limit ?? 40,
        }),
      );
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "assets_kit_guide",
  "Return the locked kit definition, tune defaults, and the required find→place→tune agent loop.",
  {},
  async () => {
    try {
      const kit = loadKit();
      return textResult({
        projectRoot: resolveProjectRoot().replace(/\\/g, "/"),
        kit,
        loop: [
          "1. assets_kit_status — if a role is empty, download ONLY that pack URL into its localDirs (manual itch $0 OK).",
          "2. assets_list / assets_search — pick res:// paths from local results.",
          "3. godot_place_asset / godot_set_node_props (godot-harness) — place or tune in the open edited scene.",
          "4. godot_refresh then godot_capture — one image; change ONE number per tune step.",
          "5. Do not open itch for a new style mid-session.",
        ],
      });
    } catch (err) {
      return errorResult(err);
    }
  },
);

async function main() {
  const transport = new StdioServerTransport();
  await server.connect(transport);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
