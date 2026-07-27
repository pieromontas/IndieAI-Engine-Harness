#!/usr/bin/env node
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import fs from "node:fs/promises";
import path from "node:path";
import { UnrealClient } from "./unrealClient.js";
import { analyzePixels, compareImages, loadAndDownscale } from "./image.js";

type ContentBlock =
  | { type: "text"; text: string }
  | { type: "image"; data: string; mimeType: string };

type Violation = { severity?: string; code?: string; message?: string };

const client = new UnrealClient();

const server = new McpServer({
  name: "unreal-ai-harness",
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

async function enrichWithPixelHeuristics<T extends {
  imagePath?: string;
  imagePaths?: string[];
  violations?: Violation[];
  metrics?: Record<string, unknown>;
  finalMetrics?: Record<string, unknown> | null;
}>(result: T): Promise<T> {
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
  "unreal_status",
  "Check Unreal Editor harness connection, PIE state, engine version, and current level.",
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
  "unreal_log",
  "Read recent Unreal log entries from Saved/Logs, filtered by severity.",
  {
    severity: z
      .enum(["Log", "Warning", "Error", "Fatal"])
      .optional()
      .describe("Minimum severity. Default Warning."),
    since: z.number().optional().describe("Unix timestamp (seconds)."),
  },
  async ({ severity, since }) => {
    try {
      const result = await client.call("log", {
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
  "unreal_console",
  "Execute a console command in the Unreal Editor / PIE (cheat manager, ce events, stat commands).",
  {
    command: z.string().describe("Console command, e.g. 'stat fps', 'ce Jump', 'God'."),
  },
  async ({ command }) => {
    try {
      const result = await client.call("console", { command });
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "unreal_refresh",
  "Reload harness Python modules (and optionally trigger LiveCoding.Compile). Call after editing Python or C++.",
  {
    liveCoding: z
      .boolean()
      .optional()
      .describe("If true, also run LiveCoding.Compile console command."),
  },
  async ({ liveCoding }) => {
    try {
      const result = await client.call("refresh", { liveCoding: !!liveCoding }, 130_000);
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "unreal_capture",
  "Capture a screenshot via SceneCapture2D plus HarnessProbe actor dump and heuristics.",
  {
    width: z.number().int().positive().optional(),
    height: z.number().int().positive().optional(),
    camera: z.string().optional().describe("Camera actor label/name."),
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
  "unreal_scene_dump",
  "Dump actors tagged HarnessProbe and a sample of level actors (no pixels).",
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
  "unreal_list_scenarios",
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
  "unreal_run_scenario",
  "Enter PIE if needed, run a seeded JSON scenario, return report + images. Always re-run after edits.",
  {
    scenario: z.string().describe("Scenario id (filename stem or id field)."),
    seed: z.number().int().optional(),
  },
  async ({ scenario, seed }) => {
    try {
      const params: Record<string, unknown> = { scenario };
      if (seed !== undefined) params.seed = seed;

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
  "unreal_compare_baseline",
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
