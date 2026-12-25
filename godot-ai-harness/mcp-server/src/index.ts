#!/usr/bin/env node
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import fs from "node:fs/promises";
import path from "node:path";
import { GodotClient } from "./godotClient.js";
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

const client = new GodotClient();

const server = new McpServer({
  name: "godot-ai-harness",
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
  "Read recent errors, warnings and prints from the editor and the running (or last run) game, filtered by severity. Entries have source editor|game. Needs Godot 4.5+.",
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
      const result = await client.call("console", {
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
  "Capture a screenshot (Play runtime viewport or editor 3D viewport) plus HarnessProbe dump and heuristics. By default the image is embedded only when there are violations, and probe state is left out: use includeImages: always and responseDetail: full to get them.",
  {
    width: z.number().int().positive().optional(),
    height: z.number().int().positive().optional(),
    camera: z.string().optional().describe("Camera node name."),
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
  "Enter Play if needed, run a seeded JSON scenario, return the report. Images are embedded only on failure unless includeImages is set. Check passed/verdict/checks — ok alone is not visual proof. Script errors in the game fail the run; seedApplied must be 'startup' for a reproducible run. Stops Play when finished unless keepPlaying is true.",
  {
    scenario: z.string().describe("Scenario id (filename stem or id field)."),
    seed: z.number().int().optional(),
    keepPlaying: z
      .boolean()
      .optional()
      .describe("If true, leave Play running after the scenario. Default false (auto-stop)."),
    includeImages: includeImagesZ,
    responseDetail: responseDetailZ,
  },
  async ({ scenario, seed, keepPlaying, includeImages, responseDetail }) => {
    try {
      const imgMode = resolveIncludeImages(includeImages as IncludeImagesMode | undefined);
      const detail = resolveResponseDetail(responseDetail as ResponseDetail | undefined);

      const params: Record<string, unknown> = { scenario };
      if (seed !== undefined) params.seed = seed;
      if (keepPlaying !== undefined) params.keepPlaying = keepPlaying;

      let result = await client.call<{
        runId: string;
        ok: boolean;
        ran?: boolean;
        passed?: boolean;
        verdict?: string;
        checks?: unknown;
        error?: string;
        imagePaths?: string[];
        violations?: Array<{ severity?: string }>;
        reportPath?: string;
        finalMetrics?: Record<string, unknown> | null;
        beats?: unknown;
        console?: unknown;
        stoppedPlay?: boolean;
        keepPlaying?: boolean;
      }>("run_scenario", params, 200_000);

      result = await enrichWithPixelHeuristics(result);

      const images = await attachImages(result.imagePaths ?? [], imgMode, {
        violations: result.violations ?? [],
        ok: result.ok,
        beats: result.beats,
        passed: result.passed,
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
        limit: limit ?? 20,
      });
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_place_asset",
  "Instance a res:// PackedScene/GLB into the currently edited scene. Snaps to ground by default when Y is omitted (AABB feet on floor). Returns position, aabb, groundHit, violations. Open world_3d.tscn first.",
  {
    path: z.string().describe("res:// path to .glb/.gltf/.tscn"),
    parent: z.string().optional().describe("Parent NodePath relative to edited scene root."),
    name: z.string().optional(),
    position: z
      .object({ x: z.number(), y: z.number().optional(), z: z.number() })
      .optional()
      .describe("XZ required for placement; omit Y to snap. Explicit Y disables snap unless snapToGround:true."),
    rotationDegrees: z
      .object({ x: z.number(), y: z.number(), z: z.number() })
      .optional(),
    scale: z.union([z.number(), z.object({ x: z.number(), y: z.number(), z: z.number() })]).optional(),
    snapToGround: z
      .boolean()
      .optional()
      .describe("Default true when Y omitted (or project.json world.snapToGround). False when Y explicit."),
    groundMask: z.number().int().optional().describe("Physics collision mask for ground raycast."),
    autoProbe: z
      .boolean()
      .optional()
      .describe("Add placed node to HarnessProbe group. Default true."),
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
  "godot_measure",
  "Measure a node's AABB / aspect / height_m / screen coverage. Prefer before and after landmark edits. Works in edited scene or Play.",
  {
    node: z.string().describe("NodePath or name (e.g. Landmarks/HeroMountainNorth)."),
  },
  async ({ node }) => {
    try {
      const result = await client.call("measure", { node });
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_look_at",
  "Rotate a Node3D yaw to face a target node or world position (for framing landmark captures).",
  {
    node: z.string().optional().describe("Node to rotate. Default Player."),
    target: z.string().optional().describe("Target node path/name."),
    position: z
      .object({ x: z.number(), y: z.number(), z: z.number() })
      .optional()
      .describe("World point to face if target omitted."),
    pitch: z.number().optional().describe("Optional CameraPivot pitch degrees."),
  },
  async (args) => {
    try {
      const result = await client.call("look_at", args as Record<string, unknown>);
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_set_pose",
  "Teleport / set yaw on a Node3D (Player proof angles). Prefer scenario set_pose beats for reproducibility.",
  {
    node: z.string().optional().describe("Node path/name. Default Player."),
    position: z
      .object({ x: z.number(), y: z.number(), z: z.number() })
      .optional(),
    yaw: z.number().optional().describe("Yaw degrees (Y rotation)."),
    rotationDegrees: z
      .object({ x: z.number(), y: z.number(), z: z.number() })
      .optional(),
  },
  async (args) => {
    try {
      const result = await client.call("set_pose", args as Record<string, unknown>);
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_memory_get",
  "Read AIHarness/project.json (floorY, snap defaults, clipMap, lessons). Call after godot_status. Omit section for summary.",
  {
    section: z
      .enum(["world", "tuning", "probes", "assets", "animation", "lessons", "summary"])
      .optional()
      .describe("Optional section. Default summary."),
  },
  async ({ section }) => {
    try {
      const result = await client.call("memory_get", {
        section: section && section !== "summary" ? section : "",
      });
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_memory_set",
  "Deep-merge a patch into AIHarness/project.json (world, tuning, animation.clipMap, lessons). Prefer small patches.",
  {
    patch: z.record(z.unknown()).describe("Partial project.json object to deep-merge."),
  },
  async ({ patch }) => {
    try {
      const result = await client.call("memory_set", { patch });
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_anim_dump",
  "List AnimationPlayer clips + current state for a node (AnimationTree-aware). Cheap — prefer before captures.",
  {
    node: z.string().describe("NodePath or node name under edited/play scene (e.g. Player)."),
  },
  async ({ node }) => {
    try {
      const result = await client.call("anim_dump", { node });
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_anim_play",
  "Force-play a clip on AnimationPlayer (disables AnimationTree for the check). Use seek + wait + scene_dump for timing.",
  {
    node: z.string().describe("NodePath or node name (e.g. Player)."),
    clip: z.string().describe("Exact clip name from godot_anim_dump."),
    seek: z.number().optional().describe("Seek seconds into the clip. Default 0."),
    speedScale: z.number().optional().describe("Playback speed. Default 1."),
  },
  async ({ node, clip, seek, speedScale }) => {
    try {
      const result = await client.call("anim_play", {
        node,
        clip,
        seek: seek ?? 0,
        speedScale: speedScale ?? 1,
      });
      return textResult(JSON.stringify(result, null, 2));
    } catch (err) {
      return errorResult(err);
    }
  },
);

server.tool(
  "godot_compare_baseline",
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
