#!/usr/bin/env node
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import fs from "node:fs/promises";
import path from "node:path";
import { UnityClient } from "./unityClient.js";
import { compareImages } from "./compare.js";
import {
  compareImagePaths,
  compactCapturePayload,
  compactScenarioPayload,
  defaultMaxImages,
  formatJson,
  imagesFromPaths,
  resolveIncludeImages,
  resolveResponseDetail,
  selectImagePaths,
  shouldAttachImages,
  trimConsole,
  type IncludeImagesMode,
  type ResponseDetail,
} from "./response.js";
import type { ContentBlock } from "./types.js";

const client = new UnityClient();

const server = new McpServer({
  name: "unity-ai-harness",
  version: "0.2.0",
});

const includeImagesZ = z
  .enum(["never", "on-failure", "final-only", "always"])
  .optional()
  .describe(
    "When to embed PNGs. Default on-failure (HARNESS_INCLUDE_IMAGES env). final-only embeds the last capture, pass or fail. Use always for visual polish.",
  );

const responseDetailZ = z
  .enum(["summary", "full"])
  .optional()
  .describe("summary omits probe actors, raw console and beat timing, but keeps console error counts and messages. full returns everything the engine sent; scenarios have no probe actors, use scene_dump or capture for those.");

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

async function attachImages(
  paths: string[],
  mode: IncludeImagesMode,
  opts: {
    violations?: Array<{ severity?: string }>;
    ok?: boolean;
    passed?: boolean;
    beats?: unknown;
  },
): Promise<ContentBlock[]> {
  const attach = shouldAttachImages(mode, opts);
  const selected = selectImagePaths(paths, mode, attach, defaultMaxImages(), opts.beats);
  return imagesFromPaths(selected);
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
    limit: z
      .number()
      .int()
      .positive()
      .optional()
      .describe("Max entries to return. Default 20."),
  },
  async ({ severity, since, limit }) => {
    try {
      const result = await client.call("console", {
        severity: severity ?? "Warning",
        since: since ?? 0,
      });
      const cap = limit ?? 20;
      const trimmed = trimConsole(result, cap);
      return textResult(JSON.stringify(trimmed, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "unity_refresh",
  "Import changed files, wait for script compilation and reload, and return compile errors. Stops Play mode first. Call after editing C# files.",
  {},
  async () => {
    try {
      const result = await client.callAcrossReload("refresh", {}, 300_000);
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "unity_capture",
  "Capture a screenshot from the active (or named) camera plus probe state, metrics, and heuristic violations. By default the image is embedded only when there are violations, and probe state is left out: use includeImages: always and responseDetail: full to get them. consoleErrors comes from the recent console, so entries can predate this capture.",
  {
    width: z.number().int().positive().optional().describe("Optional render width."),
    height: z.number().int().positive().optional().describe("Optional render height."),
    camera: z.string().optional().describe("Camera GameObject name. Defaults to Camera.main."),
    includeImages: includeImagesZ,
    responseDetail: responseDetailZ,
  },
  async ({ width, height, camera, includeImages, responseDetail }) => {
    try {
      const imgMode = resolveIncludeImages(includeImages as IncludeImagesMode | undefined);
      const detail = resolveResponseDetail(responseDetail as ResponseDetail | undefined);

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

      const images = await attachImages([result.imagePath], imgMode, {
        violations: result.violations ?? [],
      });

      const payload = compactCapturePayload(
        { ...result, imagesAttached: images.length },
        detail,
      );

      return textResult(formatJson(payload, detail), images);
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
  "Enter Play mode if needed, run a seeded Scenario, and return the report. Images are embedded only on failure unless includeImages is set. Check consoleErrors: exceptions do not fail the run. Always re-run after code edits.",
  {
    scenario: z.string().describe("Scenario id, asset name, or display name."),
    seed: z.number().int().optional().describe("RNG seed. Defaults to the scenario's defaultSeed."),
    includeImages: includeImagesZ,
    responseDetail: responseDetailZ,
  },
  async ({ scenario, seed, includeImages, responseDetail }) => {
    try {
      const imgMode = resolveIncludeImages(includeImages as IncludeImagesMode | undefined);
      const detail = resolveResponseDetail(responseDetail as ResponseDetail | undefined);

      const params: Record<string, unknown> = { scenario };
      if (seed !== undefined) params.seed = seed;

      const result = await client.callAcrossReload<{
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

      const images = await attachImages(result.imagePaths ?? [], imgMode, {
        violations: result.violations ?? [],
        ok: result.ok,
        beats: result.beats,
      });

      const payload = {
        ...compactScenarioPayload(result as Record<string, unknown>, detail),
        imagesAttached: images.length,
      };

      return textResult(formatJson(payload, detail), images);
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
  "Compare a candidate capture PNG against a named baseline using SSIM + perceptual hash + the share of the picture that visibly changed (changedPercent). Optionally save the candidate as the new baseline.",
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
    maxChangedPercent: z
      .number()
      .min(0)
      .max(100)
      .optional()
      .describe(
        "Fail when more than this share of the picture visibly changed. Default 0.1. For scenes with particles or other random motion, raise it and lower ssimThreshold.",
      ),
    includeImages: includeImagesZ,
  },
  async ({ baseline, candidate, save, ssimThreshold, maxChangedPercent, includeImages }) => {
    try {
      const imgMode = resolveIncludeImages(includeImages as IncludeImagesMode | undefined);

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

      // The bridge does not say so when a missing candidate could not be saved.
      try {
        await fs.access(candidatePath);
      } catch {
        return errorResult(new Error(`Candidate image not found: ${candidatePath}`));
      }

      try {
        await fs.access(baselinePath);
      } catch {
        return errorResult(
          new Error(
            `Baseline not found at ${baselinePath}. ${save ? "The Editor could not save the candidate there." : "Re-run with save:true to create one."}`,
          ),
        );
      }

      const diffPath = path.join(
        path.dirname(candidatePath),
        `diff_vs_${baseline}.png`,
      );

      const cmp = await compareImages(baselinePath, candidatePath, diffPath, {
        ssimThreshold,
        maxChangedPercent,
      });

      const imagePaths = compareImagePaths(
        cmp.passed,
        imgMode,
        candidatePath,
        baselinePath,
        cmp.diffImagePath,
      );
      const images = await imagesFromPaths(imagePaths);

      return textResult(
        formatJson(
          { baselinePath, candidatePath, ...cmp, imagesAttached: images.length },
          "summary",
        ),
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
