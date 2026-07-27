#!/usr/bin/env node
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import fs from "node:fs/promises";
import path from "node:path";
import { UnityClient } from "./unityClient.js";
import { compareImages, loadAndDownscale } from "./image.js";

type ContentBlock =
  | { type: "text"; text: string }
  | { type: "image"; data: string; mimeType: string };

const client = new UnityClient();

const server = new McpServer({
  name: "unity-ai-harness",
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

async function imagesFromPaths(
  paths: string[],
  escalateAll = false,
  violations: Array<{ severity?: string }> = [],
): Promise<ContentBlock[]> {
  const hasError = violations.some((v) => v.severity === "error");
  const shouldAttach = escalateAll || hasError || violations.length > 0;
  if (!shouldAttach && paths.length > 0) {
    // Still attach one thumbnail when there are warning-level or no violations? Plan says
    // escalate on violations. Always attach up to 3 for scenario/capture usefulness.
  }

  const blocks: ContentBlock[] = [];
  const limited = paths.filter(Boolean).slice(0, 6);
  for (const p of limited) {
    const img = await loadAndDownscale(p);
    if (!img) continue;
    blocks.push({
      type: "image",
      data: img.base64,
      mimeType: "image/png",
    });
  }
  return blocks;
}

server.tool(
  "unity_status",
  "Check Unity Editor harness connection, play mode, compile state, and current scene.",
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
  "unity_console",
  "Read recent Unity console log entries, optionally filtered by severity and timestamp.",
  {
    severity: z
      .enum(["Log", "Warning", "Error", "Exception"])
      .optional()
      .describe("Minimum severity to return. Default Warning."),
    since: z
      .number()
      .optional()
      .describe("Unix timestamp (seconds); only return entries after this."),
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
  "unity_refresh",
  "Trigger AssetDatabase.Refresh(), wait for script compile, and return compile errors. Call after editing C# files.",
  {},
  async () => {
    try {
      const result = await client.call("refresh", {}, 130_000);
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "unity_capture",
  "Capture a screenshot from the active (or named) camera plus probe state, metrics, and heuristic violations.",
  {
    width: z.number().int().positive().optional().describe("Optional render width."),
    height: z.number().int().positive().optional().describe("Optional render height."),
    camera: z.string().optional().describe("Camera GameObject name. Defaults to Camera.main."),
  },
  async ({ width, height, camera }) => {
    try {
      const result = await client.call<{
        runId: string;
        imagePath: string;
        violations?: Array<{ severity?: string; code?: string; message?: string }>;
        metrics?: unknown;
        actors?: unknown;
        console?: unknown;
      }>("capture", {
        width: width ?? 0,
        height: height ?? 0,
        camera: camera ?? "",
      });

      const images = await imagesFromPaths(
        [result.imagePath],
        true,
        result.violations ?? [],
      );

      return textResult(
        JSON.stringify(
          {
            runId: result.runId,
            imagePath: result.imagePath,
            metrics: result.metrics,
            actors: result.actors,
            violations: result.violations,
            console: result.console,
          },
          null,
          2,
        ),
        images,
      );
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "unity_scene_dump",
  "Dump active scene root objects and HarnessProbe actor states as JSON (no pixels).",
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
  "unity_list_scenarios",
  "List Scenario ScriptableObjects available in the open Unity project.",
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
  "unity_run_scenario",
  "Enter Play mode if needed, run a seeded Scenario, and return the report plus capture images. Always re-run after code edits.",
  {
    scenario: z.string().describe("Scenario id, asset name, or display name."),
    seed: z.number().int().optional().describe("RNG seed. Defaults to the scenario's defaultSeed."),
  },
  async ({ scenario, seed }) => {
    try {
      const params: Record<string, unknown> = { scenario };
      if (seed !== undefined) params.seed = seed;

      const result = await client.call<{
        runId: string;
        ok: boolean;
        error?: string;
        imagePaths?: string[];
        violations?: Array<{ severity?: string }>;
        reportPath?: string;
        implicatedAssets?: string[];
        beats?: unknown;
        finalMetrics?: unknown;
        console?: unknown;
        scenarioId?: string;
        scenarioName?: string;
        seed?: number;
        durationSeconds?: number;
      }>("run_scenario", params, 200_000);

      const images = await imagesFromPaths(
        result.imagePaths ?? [],
        true,
        result.violations ?? [],
      );

      return textResult(JSON.stringify(result, null, 2), images);
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "unity_input",
  "Queue a scripted input action against the live Play mode session (polled via HarnessInput).",
  {
    action: z.string().describe("Action name, e.g. Attack, MoveForward, Jump."),
    duration: z.number().optional().describe("Hold duration in seconds. Default 0.2."),
    value: z.number().optional().describe("Axis value. Default 1."),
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
  "unity_compare_baseline",
  "Compare a candidate capture PNG against a named baseline using SSIM + perceptual hash. Optionally save the candidate as the new baseline.",
  {
    baseline: z
      .string()
      .describe("Baseline name (stored under AIHarness/baselines/<name>.png)."),
    candidate: z.string().describe("Absolute path to the candidate PNG."),
    save: z
      .boolean()
      .optional()
      .describe("If true, copy candidate over the baseline after resolving paths."),
    ssimThreshold: z.number().min(0).max(1).optional().describe("Default 0.95."),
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
          new Error(
            `Baseline not found at ${baselinePath}. Re-run with save:true to create one.`,
          ),
        );
      }

      await fs.access(candidatePath);
      const diffPath = path.join(
        path.dirname(candidatePath),
        `diff_vs_${baseline}.png`,
      );

      const cmp = await compareImages(baselinePath, candidatePath, diffPath);
      if (ssimThreshold !== undefined) {
        cmp.ssimThreshold = ssimThreshold;
        cmp.passed = cmp.ssim >= ssimThreshold && cmp.phashDistance <= 10;
      }

      const images = await imagesFromPaths(
        [candidatePath, baselinePath, cmp.diffImagePath].filter(Boolean),
        true,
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
