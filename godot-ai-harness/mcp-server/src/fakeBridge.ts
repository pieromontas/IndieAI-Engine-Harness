/**
 * Standalone TCP bridge that speaks the Godot harness protocol without Godot.
 * Used for offline e2e verification of the MCP client + tools.
 */
import net from "node:net";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import sharp from "sharp";

const PORT = Number(process.env.GODOT_HARNESS_PORT ?? 8789);
const HERE = path.dirname(fileURLToPath(import.meta.url));
const TMP = path.join(HERE, "..", ".fake-aiharness");
const RUNS = path.join(TMP, "runs");
const SCENARIOS = path.join(TMP, "scenarios");
const BASELINES = path.join(TMP, "baselines");

fs.mkdirSync(SCENARIOS, { recursive: true });
fs.mkdirSync(RUNS, { recursive: true });
fs.mkdirSync(BASELINES, { recursive: true });

const smokePath = path.join(SCENARIOS, "smoke.json");
if (!fs.existsSync(smokePath)) {
  fs.writeFileSync(
    smokePath,
    JSON.stringify(
      {
        id: "smoke",
        displayName: "Smoke Capture",
        defaultSeed: 42,
        beats: [
          { type: "wait", duration: 0.01, label: "settle" },
          { type: "capture", label: "capture" },
        ],
      },
      null,
      2,
    ),
  );
}

async function makePng(file: string, color: { r: number; g: number; b: number }) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  await sharp({
    create: {
      width: 64,
      height: 64,
      channels: 3,
      background: color,
    },
  })
    .png()
    .toFile(file);
}

function writeFrame(socket: net.Socket, obj: unknown) {
  const body = Buffer.from(JSON.stringify(obj), "utf8");
  const header = Buffer.alloc(4);
  header.writeUInt32BE(body.length, 0);
  socket.write(Buffer.concat([header, body]));
}

async function handle(method: string, params: Record<string, unknown>) {
  switch (method) {
    case "status":
      return {
        connected: true,
        engine: "godot-fake",
        engineVersion: "fake-4.3",
        godotVersion: "fake-4.3",
        unityVersion: "fake-4.3",
        isPlaying: true,
        isPaused: false,
        isCompiling: false,
        currentScene: "FakeScene.tscn",
        port: PORT,
        clientCount: 1,
        lastRunId: "",
      };
    case "log":
    case "console":
    case "console_log":
      return {
        entries: [
          {
            type: "Warning",
            message: "AIHarness: fake bridge warning",
            stackTrace: "",
            timestamp: Date.now() / 1000,
          },
        ],
      };
    case "refresh":
      return {
        compiled: true,
        hasErrors: false,
        errors: [],
        reloaded: ["filesystem_scan"],
        waitSeconds: 0.01,
      };
    case "capture": {
      const runId = `fake-${Date.now().toString(36)}`;
      const dir = path.join(RUNS, runId);
      fs.mkdirSync(dir, { recursive: true });
      const imagePath = path.join(dir, "capture.png");
      await makePng(imagePath, { r: 40, g: 180, b: 80 });
      return {
        runId,
        imagePath: imagePath.replace(/\\/g, "/"),
        cameraName: "FakeCamera",
        width: 64,
        height: 64,
        actors: [
          {
            name: "Player",
            path: "/root/Player",
            position: { x: 0, y: 0, z: 0 },
            rotationEuler: { x: 0, y: 0, z: 0 },
            screenRect: { x: 10, y: 10, width: 40, height: 40 },
            animState: "Idle",
            animNormalizedTime: 0,
            visible: true,
            hasNaN: false,
            tags: ["HarnessProbe"],
          },
        ],
        metrics: {
          meanLuminance: -1,
          magentaRatio: -1,
          frameTimeMs: 8,
          drawCalls: 10,
          triangles: 1000,
          probeCount: 1,
          visibleProbes: 1,
        },
        violations: [],
        console: [],
      };
    }
    case "scene_dump":
      return {
        sceneName: "FakeScene.tscn",
        actors: [],
        rootNames: ["Player", "Floor"],
      };
    case "list_scenarios":
      return {
        scenarios: [
          {
            id: "smoke",
            name: "Smoke Capture",
            scene: "",
            beatCount: 2,
            assetPath: smokePath.replace(/\\/g, "/"),
          },
        ],
      };
    case "run_scenario": {
      const runId = `fake-run-${Date.now().toString(36)}`;
      const dir = path.join(RUNS, runId);
      fs.mkdirSync(dir, { recursive: true });
      const imagePath = path.join(dir, "beat_01.png");
      await makePng(imagePath, { r: 50, g: 160, b: 90 });
      const report = {
        runId,
        scenarioId: String(params.scenario || "smoke"),
        scenarioName: "Smoke Capture",
        seed: Number(params.seed ?? 42),
        ok: true,
        error: "",
        startedAt: new Date().toISOString(),
        finishedAt: new Date().toISOString(),
        durationSeconds: 0.05,
        beats: [
          {
            index: 0,
            type: "wait",
            detail: "settle",
            elapsedSeconds: 0.01,
            imagePath: "",
            violations: [],
          },
          {
            index: 1,
            type: "capture",
            detail: "capture",
            elapsedSeconds: 0.02,
            imagePath: imagePath.replace(/\\/g, "/"),
            violations: [],
          },
        ],
        finalMetrics: {
          meanLuminance: -1,
          magentaRatio: -1,
          frameTimeMs: 8,
          drawCalls: 10,
          triangles: 1000,
          probeCount: 1,
          visibleProbes: 1,
        },
        violations: [],
        imagePaths: [imagePath.replace(/\\/g, "/")],
        implicatedAssets: [],
        console: [],
        reportPath: path.join(dir, "report.json").replace(/\\/g, "/"),
        keepPlaying: Boolean(params.keepPlaying),
        stoppedPlay: !Boolean(params.keepPlaying),
        startedPlay: true,
      };
      fs.writeFileSync(path.join(dir, "report.json"), JSON.stringify(report, null, 2));
      return report;
    }
    case "input":
      return {
        queued: true,
        action: params.action ?? "",
        duration: Number(params.duration ?? 0.2),
      };
    case "stop_play":
      return { stopped: true, wasPlaying: true };
    case "list_assets":
      return {
        count: 1,
        assets: [{ name: "FakeKnight.glb", resPath: "res://assets/kaykit/adventurers/FakeKnight.glb", ext: "glb" }],
        roots: ["res://assets/kaykit"],
      };
    case "place_asset":
      return {
        ok: true,
        nodePath: "/root/Edited/FakePlaced",
        name: "FakePlaced",
        parent: "/root/Edited",
        resPath: String(params.path || ""),
        position: {
          x: Number((params.position as { x?: number })?.x ?? 0),
          y: Number((params.position as { y?: number })?.y ?? 0),
          z: Number((params.position as { z?: number })?.z ?? 0),
        },
        aabb: { minY: 0, maxY: 1.85, size: { x: 1, y: 1.85, z: 1 } },
        groundHit: { y: 0, normal: { x: 0, y: 1, z: 0 }, source: "floorY" },
        snapped: params.snapToGround !== false && (params.position as { y?: number })?.y === undefined,
        autoProbe: params.autoProbe !== false,
        floorY: 0,
        violations: [],
      };
    case "set_node_props":
      return {
        ok: true,
        nodePath: String(params.node || ""),
        applied: Object.keys((params.props as object) || {}),
        skipped: [],
      };
    case "memory_get": {
      const memPath = path.join(TMP, "project.json");
      if (!fs.existsSync(memPath)) {
        fs.writeFileSync(
          memPath,
          JSON.stringify(
            {
              version: 1,
              world: { mainScene: "", floorY: 0, snapToGround: true },
              tuning: { playerTargetHeight: 1.85, monsterScaleRange: [0.8, 1.2] },
              assets: {},
              animation: {
                playerNode: "Player",
                clipMap: { idle: "Idle", walk: "Walk", run: "Run", attack: "", dodge: "", hit: "", death: "" },
                defaults: { walkSpeedScale: 1, xfade: 0.12, attackHitNormalized: 0.35 },
              },
              lessons: [],
            },
            null,
            2,
          ),
        );
      }
      const data = JSON.parse(fs.readFileSync(memPath, "utf8"));
      const section = String(params.section || "");
      if (section && data[section] !== undefined) {
        return { ok: true, section, data: data[section] };
      }
      return {
        path: memPath.replace(/\\/g, "/"),
        version: data.version ?? 1,
        world: data.world,
        tuning: data.tuning,
        animation: data.animation,
        assetCount: Object.keys(data.assets || {}).length,
        lessonCount: (data.lessons || []).length,
        hotLessons: (data.lessons || []).filter((l: { seenCount?: number }) => (l.seenCount ?? 0) >= 2),
        lessons: data.lessons || [],
      };
    }
    case "memory_set": {
      const memPath = path.join(TMP, "project.json");
      let data: Record<string, unknown> = {};
      if (fs.existsSync(memPath)) {
        data = JSON.parse(fs.readFileSync(memPath, "utf8"));
      }
      const patch = (params.patch as Record<string, unknown>) || {};
      data = deepMerge(data, patch);
      fs.writeFileSync(memPath, JSON.stringify(data, null, 2));
      return { ok: true, path: memPath.replace(/\\/g, "/"), data };
    }
    case "anim_dump":
      return {
        ok: true,
        node: String(params.node || "Player"),
        animPlayerPath: "/root/Player/AnimationPlayer",
        animTreePath: "",
        treePlayback: "",
        clips: ["Idle", "Walk", "Run", "Sword_Attack", "Roll"],
        clipCount: 5,
        lengths: { Idle: 1.2, Walk: 0.8, Run: 0.6, Sword_Attack: 0.9, Roll: 0.7 },
        current: "Idle",
        normalizedTime: 0.1,
        speedScale: 1,
        length: 1.2,
        feet: { minY: 0, floorY: 0, delta: 0 },
        note: "fake",
      };
    case "anim_play":
      return {
        ok: true,
        node: String(params.node || "Player"),
        clip: String(params.clip || "Idle"),
        seek: Number(params.seek ?? 0),
        speedScale: Number(params.speedScale ?? 1),
        normalizedTime: Number(params.seek ?? 0) > 0 ? 0.2 : 0,
        length: 1.0,
        animPlayerPath: "/root/Player/AnimationPlayer",
        treeDisabled: false,
        treeWasActive: false,
        note: "fake",
      };
    case "compare_baseline": {
      const baselineName = String(params.baseline || "default");
      const candidate = String(params.candidate || "");
      const baselinePath = path.join(BASELINES, `${baselineName}.png`);
      if (String(params.save) === "true" && candidate && fs.existsSync(candidate)) {
        fs.copyFileSync(candidate, baselinePath);
      }
      return {
        baselinePath: baselinePath.replace(/\\/g, "/"),
        candidatePath: candidate.replace(/\\/g, "/"),
        ssim: -1,
        phashDistance: -1,
        passed: false,
        ssimThreshold: Number(params.ssimThreshold ?? 0.95),
        diffImagePath: "",
      };
    }
    default:
      throw new Error(`Unknown method '${method}'`);
  }
}

function deepMerge(base: Record<string, unknown>, patch: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = { ...base };
  for (const [k, v] of Object.entries(patch)) {
    if (
      v &&
      typeof v === "object" &&
      !Array.isArray(v) &&
      out[k] &&
      typeof out[k] === "object" &&
      !Array.isArray(out[k])
    ) {
      out[k] = deepMerge(out[k] as Record<string, unknown>, v as Record<string, unknown>);
    } else {
      out[k] = v;
    }
  }
  return out;
}

const server = net.createServer((socket) => {
  let buffer = Buffer.alloc(0);
  socket.on("data", async (chunk) => {
    buffer = Buffer.concat([buffer, chunk]);
    while (buffer.length >= 4) {
      const len = buffer.readUInt32BE(0);
      if (buffer.length < 4 + len) break;
      const body = buffer.subarray(4, 4 + len);
      buffer = buffer.subarray(4 + len);
      let req: { id?: string; method?: string; paramsJson?: string };
      try {
        req = JSON.parse(body.toString("utf8"));
      } catch (err) {
        writeFrame(socket, {
          id: "",
          ok: false,
          error: String(err),
          resultJson: "{}",
        });
        continue;
      }
      try {
        const params = JSON.parse(req.paramsJson || "{}");
        const result = await handle(req.method || "", params);
        writeFrame(socket, {
          id: req.id || "",
          ok: true,
          error: "",
          resultJson: JSON.stringify(result),
        });
      } catch (err) {
        writeFrame(socket, {
          id: req.id || "",
          ok: false,
          error: err instanceof Error ? err.message : String(err),
          resultJson: "{}",
        });
      }
    }
  });
});

server.listen(PORT, "127.0.0.1", () => {
  console.log(`[fake-bridge] Listening on 127.0.0.1:${PORT}`);
  console.log(`[fake-bridge] Artifact root: ${TMP}`);
});
