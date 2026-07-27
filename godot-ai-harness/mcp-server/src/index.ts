#!/usr/bin/env node
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import fs from "node:fs/promises";
import path from "node:path";
import { GodotClient } from "./godotClient.js";
import { analyzePixels, compareImages, loadAndDownscale } from "./image.js";

type ContentBlock =
  | { type: "text"; text: string }
  | { type: "image"; data: string; mimeType: string };

type Violation = { severity?: string; code?: string; message?: string };

const client = new GodotClient();

const server = new McpServer({
  name: "godot-ai-harness",
  version: "0.1.0",
});

function textResult(text: string, extra: ContentBlock[] = []) {
  return { content: [{ type: "text" as const, text }, ...extra] };
}

function errorResult(err: unknown) {
  const message = err instanceof Error ? err.message : String(err);
  return {
    content: [{ type: "text" as const, text: `Error: ${message}` }],
    isError: true as const,
  };
}

async function imagesFromPaths(paths: string[]): Promise<ContentBlock[]> {
  const blocks: ContentBlock[] = [];
  for (const p of paths.filter(Boolean).slice(0, 6)) {
    const img = await loadAndDownscale(p);
    if (!img) continue;
    blocks.push({ type: "image", data: img.base64, mimeType: "image/png" });
  }
  return blocks;
}

async function enrichWithPixelHeuristics<
  T extends {
    imagePath?: string;
    imagePaths?: string[];
    violations?: Violation[];
    metrics?: Record<string, unknown>;
    finalMetrics?: Record<string, unknown> | null;
  },
>(result: T): Promise<T> {
  const paths = [
    ...(result.imagePaths ?? []),
    ...(result.imagePath ? [result.imagePath] : []),
  ].filter(Boolean);

  const allViolations = [...(result.violations ?? [])];
  let lastMetrics: Record<string, unknown> | null = null;

  for (const p of paths.slice(0, 3)) {
    const { metrics, violations } = await analyzePixels(p);
    lastMetrics = { ...(result.metrics ?? result.finalMetrics ?? {}), ...metrics };
    allViolations.push(...violations);
  }

  return {
    ...result,
    violations: allViolations,
    metrics: lastMetrics ?? result.metrics,
    finalMetrics: lastMetrics ?? result.finalMetrics,
  };
}

server.tool(
  "godot_status",
  "Check Godot Editor harness connection, Play state, engine version, and current scene.",
  {},
  async () => {
    try {
      const status = await client.call("status");
      return textResult(JSON.stringify(status, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_console",
  "Read recent Godot harness console buffer entries, filtered by severity.",
  {
    severity: z
      .enum(["Log", "Warning", "Error", "Fatal"])
      .optional()
      .describe("Minimum severity. Default Warning."),
    since: z.number().optional().describe("Unix timestamp (seconds)."),
  },
  async ({ severity, since }) => {
    try {
      const result = await client.call("console", {
        severity: severity ?? "Warning",
        since: since ?? 0,
      });
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_refresh",
  "Scan the Godot resource filesystem after editing .gd / .tscn / JSON. Call before re-running a scenario.",
  {},
  async () => {
    try {
      const result = await client.call("refresh", {}, 60_000);
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_capture",
  "Capture a screenshot (Play runtime viewport or editor 3D viewport) plus HarnessProbe dump and heuristics.",
  {
    width: z.number().int().positive().optional(),
    height: z.number().int().positive().optional(),
    camera: z.string().optional().describe("Camera node name."),
  },
  async ({ width, height, camera }) => {
    try {
      let result = await client.call<{
        runId: string;
        imagePath: string;
        violations?: Violation[];
        metrics?: Record<string, unknown>;
        actors?: unknown;
        console?: unknown;
      }>("capture", {
        width: width ?? 1280,
        height: height ?? 720,
        camera: camera ?? "",
      });

      result = await enrichWithPixelHeuristics(result);
      const images = await imagesFromPaths([result.imagePath]);
      return textResult(JSON.stringify(result, null, 2), images);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_scene_dump",
  "Dump nodes in group HarnessProbe and edited-scene roots (no pixels).",
  {},
  async () => {
    try {
      const result = await client.call("scene_dump");
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_list_scenarios",
  "List JSON scenarios under <Project>/AIHarness/scenarios/.",
  {},
  async () => {
    try {
      const result = await client.call("list_scenarios");
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_run_scenario",
  "Enter Play if needed, run a seeded JSON scenario, return report + images. Stops Play when finished unless keepPlaying is true.",
  {
    scenario: z.string().describe("Scenario id (filename stem or id field)."),
    seed: z.number().int().optional(),
    keepPlaying: z
      .boolean()
      .optional()
      .describe("If true, leave Play running after the scenario. Default false (auto-stop)."),
  },
  async ({ scenario, seed, keepPlaying }) => {
    try {
      const params: Record<string, unknown> = { scenario };
      if (seed !== undefined) params.seed = seed;
      if (keepPlaying !== undefined) params.keepPlaying = keepPlaying;

      let result = await client.call<{
        runId: string;
        ok: boolean;
        error?: string;
        imagePaths?: string[];
        violations?: Violation[];
        reportPath?: string;
        finalMetrics?: Record<string, unknown> | null;
        beats?: unknown;
        console?: unknown;
        stoppedPlay?: boolean;
        keepPlaying?: boolean;
      }>("run_scenario", params, 200_000);

      result = await enrichWithPixelHeuristics(result);
      const images = await imagesFromPaths(result.imagePaths ?? []);
      return textResult(JSON.stringify(result, null, 2), images);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_stop_play",
  "Stop Godot Editor Play mode if it is currently running. Use after captures that left Play open, or to reset the editor.",
  {},
  async () => {
    try {
      const result = await client.call("stop_play");
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_input",
  "Queue an InputMap action or key while Play is active (proxied to runtime autoload).",
  {
    action: z.string().describe("InputMap action name or key (e.g. ui_accept, SPACE, A)."),
    duration: z.number().optional().describe("Hold duration in seconds. Default 0.2."),
    value: z.number().optional().describe("Strength 0..1. Default 1."),
  },
  async ({ action, duration, value }) => {
    try {
      const result = await client.call("input", {
        action,
        duration: duration ?? 0.2,
        value: value ?? 1,
      });
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_list_assets",
  "List imported .glb/.gltf/.fbx/.tscn under res://assets (KayKit/Quaternius kit folders). Prefer local paths over web search.",
  {
    role: z.enum(["player", "player_anims", "map", "monsters", ""]).optional(),
    query: z.string().optional(),
    limit: z.number().int().positive().optional(),
  },
  async ({ role, query, limit }) => {
    try {
      const result = await client.call("list_assets", {
        role: role ?? "",
        query: query ?? "",
        limit: limit ?? 80,
      });
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_place_asset",
  "Instance a res:// PackedScene/GLB into the currently edited scene. Open world_3d.tscn or player_3d.tscn first. Then godot_capture to verify.",
  {
    path: z.string().describe("res:// path to .glb/.gltf/.tscn"),
    parent: z.string().optional().describe("Parent NodePath relative to edited scene root."),
    name: z.string().optional(),
    position: z
      .object({ x: z.number(), y: z.number(), z: z.number() })
      .optional(),
    rotationDegrees: z
      .object({ x: z.number(), y: z.number(), z: z.number() })
      .optional(),
    scale: z.union([z.number(), z.object({ x: z.number(), y: z.number(), z: z.number() })]).optional(),
  },
  async (args) => {
    try {
      const result = await client.call("place_asset", args as Record<string, unknown>);
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_set_node_props",
  "Set properties/exports on a node in the edited scene (e.g. target_height, spring_length). Change ONE tune value per step, then godot_capture.",
  {
    node: z.string().describe("NodePath relative to edited scene root."),
    props: z.record(z.unknown()).describe("Property map, e.g. { target_height: 1.85 }"),
  },
  async ({ node, props }) => {
    try {
      const result = await client.call("set_node_props", { node, props });
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_compare_baseline",
  "Compare a candidate PNG against AIHarness/baselines/<name>.png using SSIM + pHash.",
  {
    baseline: z.string().describe("Baseline name."),
    candidate: z.string().describe("Absolute path to candidate PNG."),
    save: z.boolean().optional().describe("Copy candidate over baseline."),
    ssimThreshold: z.number().min(0).max(1).optional(),
  },
  async ({ baseline, candidate, save, ssimThreshold }) => {
    try {
      const resolved = await client.call<{
        baselinePath: string;
        candidatePath: string;
        ssimThreshold: number;
      }>("compare_baseline", {
        baseline,
        candidate,
        save: save ? "true" : "false",
        ssimThreshold: ssimThreshold ?? 0.95,
      });

      const baselinePath = resolved.baselinePath;
      const candidatePath = resolved.candidatePath || candidate;

      try {
        await fs.access(baselinePath);
      } catch {
        if (save) {
          return textResult(
            JSON.stringify(
              {
                baselinePath,
                candidatePath,
                saved: true,
                passed: true,
                message: "No prior baseline; candidate saved as new baseline.",
              },
              null,
              2,
            ),
          );
        }
        return errorResult(
          new Error(`Baseline not found at ${baselinePath}. Re-run with save:true to create one.`),
        );
      }

      await fs.access(candidatePath);
      const diffPath = path.join(path.dirname(candidatePath), `diff_vs_${baseline}.png`);
      const cmp = await compareImages(baselinePath, candidatePath, diffPath);
      if (ssimThreshold !== undefined) {
        cmp.ssimThreshold = ssimThreshold;
        cmp.passed = cmp.ssim >= ssimThreshold && cmp.phashDistance <= 10;
      }

      const images = await imagesFromPaths(
        [candidatePath, baselinePath, cmp.diffImagePath].filter(Boolean),
      );
      return textResult(
        JSON.stringify({ baselinePath, candidatePath, ...cmp }, null, 2),
        images,
      );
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
