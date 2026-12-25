#!/usr/bin/env node
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import fs from "node:fs/promises";
import path from "node:path";
import { UnrealClient } from "./unrealClient.js";
import { compareImages } from "./compare.js";
import {
  compareImagePaths,
  compactCapturePayload,
  compactScenarioPayload,
  defaultMaxImages,
  enrichWithPixelHeuristics,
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

const client = new UnrealClient();

const server = new McpServer({
  name: "unreal-ai-harness",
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
  .describe("summary omits probe actors, raw console and beat timing, but keeps console error counts and messages. full returns everything the engine sent; scenarios have no probe actors, use scene_dump or capture for those. Pixel-check results exist only in this response, not in the file at reportPath.");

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
    limit: z.number().int().positive().optional().describe("Max entries. Default 20."),
  },
  async ({ severity, since, limit }) => {
    try {
      const result = await client.call("log", {
        severity: severity ?? "Warning",
        since: since ?? 0,
      });
      return textResult(JSON.stringify(trimConsole(result, limit ?? 20), null, 2));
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
  "Capture a screenshot via SceneCapture2D plus HarnessProbe actor dump and heuristics. By default the image is embedded only when there are violations, and probe state is left out: use includeImages: always and responseDetail: full to get them. consoleErrors comes from the recent console, so entries can predate this capture.",
  {
    width: z.number().int().positive().optional(),
    height: z.number().int().positive().optional(),
    camera: z.string().optional().describe("Camera actor label/name."),
    includeImages: includeImagesZ,
    responseDetail: responseDetailZ,
  },
  async ({ width, height, camera, includeImages, responseDetail }) => {
    try {
      const imgMode = resolveIncludeImages(includeImages as IncludeImagesMode | undefined);
      const detail = resolveResponseDetail(responseDetail as ResponseDetail | undefined);

      let result = await client.call<{
        runId: string;
        imagePath: string;
        violations?: Array<{ severity?: string; code?: string; message?: string }>;
        metrics?: Record<string, unknown>;
        actors?: unknown;
        console?: unknown;
      }>("capture", {
        width: width ?? 1280,
        height: height ?? 720,
        camera: camera ?? "",
      });

      result = await enrichWithPixelHeuristics(result);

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
  "Enter PIE if needed, run a seeded JSON scenario, return the report. Images are embedded only on failure unless includeImages is set. Check consoleErrors: log errors do not fail the run, and they come from the end of the editor log, so some can predate it. Always re-run after edits.",
  {
    scenario: z.string().describe("Scenario id (filename stem or id field)."),
    seed: z.number().int().optional(),
    includeImages: includeImagesZ,
    responseDetail: responseDetailZ,
  },
  async ({ scenario, seed, includeImages, responseDetail }) => {
    try {
      const imgMode = resolveIncludeImages(includeImages as IncludeImagesMode | undefined);
      const detail = resolveResponseDetail(responseDetail as ResponseDetail | undefined);

      const params: Record<string, unknown> = { scenario };
      if (seed !== undefined) params.seed = seed;

      let result = await client.call<{
        runId: string;
        ok: boolean;
        error?: string;
        imagePaths?: string[];
        violations?: Array<{ severity?: string }>;
        reportPath?: string;
        finalMetrics?: Record<string, unknown> | null;
        beats?: unknown;
        console?: unknown;
      }>("run_scenario", params, 200_000);

      result = await enrichWithPixelHeuristics(result);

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
  "unreal_compare_baseline",
  "Compare a candidate PNG against AIHarness/baselines/<name>.png using SSIM + pHash + the share of the picture that visibly changed (changedPercent).",
  {
    baseline: z.string().describe("Baseline name."),
    candidate: z.string().describe("Absolute path to candidate PNG."),
    save: z.boolean().optional().describe("Copy candidate over baseline."),
    ssimThreshold: z.number().min(0).max(1).optional(),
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
          new Error(`Baseline not found at ${baselinePath}. ${save ? "The Editor could not save the candidate there." : "Re-run with save:true to create one."}`),
        );
      }

      const diffPath = path.join(path.dirname(candidatePath), `diff_vs_${baseline}.png`);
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
