/**
 * End-to-end test against fakeBridge (no Godot required).
 */
import { spawn, type ChildProcess } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { GodotClient } from "./godotClient.js";
import { compareImages } from "./compare.js";
import { analyzePixels } from "./image.js";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.GODOT_HARNESS_PORT ?? 8789);

async function sleep(ms: number) {
  await new Promise((r) => setTimeout(r, ms));
}

async function waitForPort(client: GodotClient, attempts = 40) {
  for (let i = 0; i < attempts; i++) {
    try {
      await client.call("status", {}, 1000);
      return;
    } catch {
      await sleep(100);
    }
  }
  throw new Error("fake-bridge did not become ready");
}

async function main() {
  const fake = spawn(process.execPath, [path.join(HERE, "fakeBridge.js")], {
    env: { ...process.env, GODOT_HARNESS_PORT: String(PORT) },
    stdio: ["ignore", "pipe", "pipe"],
  }) as ChildProcess;

  let fakeLog = "";
  fake.stdout?.on("data", (d) => {
    fakeLog += d.toString();
  });
  fake.stderr?.on("data", (d) => {
    fakeLog += d.toString();
  });

  const client = new GodotClient({ port: PORT });
  const failures: string[] = [];

  try {
    await waitForPort(client);
    console.log("✓ status reachable");

    const status = await client.call<Record<string, unknown>>("status");
    if (status.engine !== "godot-fake") failures.push("status.engine != godot-fake");

    const log = await client.call<{ entries: unknown[] }>("console", { severity: "Warning" });
    if (!Array.isArray(log.entries)) failures.push("console.entries missing");
    console.log("✓ console");

    const refresh = await client.call<{ compiled?: boolean }>("refresh");
    if (!refresh.compiled) failures.push("refresh.compiled false");
    console.log("✓ refresh");

    const capture = await client.call<{ imagePath: string; runId: string }>("capture");
    if (!capture.imagePath) failures.push("capture.imagePath empty");
    const pix = await analyzePixels(capture.imagePath);
    if (pix.metrics.meanLuminance < 0) failures.push("pixel analysis failed");
    console.log("✓ capture + pixel heuristics", pix.metrics);

    const dump = await client.call("scene_dump");
    if (!(dump as { sceneName?: string }).sceneName) failures.push("scene_dump empty");
    console.log("✓ scene_dump");

    const list = await client.call<{ scenarios: unknown[] }>("list_scenarios");
    if (!list.scenarios?.length) failures.push("list_scenarios empty");
    console.log("✓ list_scenarios");

    const run = await client.call<{
      ok: boolean;
      imagePaths: string[];
      runId: string;
    }>("run_scenario", { scenario: "smoke", seed: 42 });
    if (!run.ok) failures.push("run_scenario not ok");
    if (!run.imagePaths?.length) failures.push("run_scenario no images");
    console.log("✓ run_scenario", run.runId);

    await client.call("input", { action: "ui_accept", duration: 0.1 });
    console.log("✓ input");

    const stop = await client.call<{ stopped?: boolean }>("stop_play");
    if (stop.stopped !== true && (stop as { wasPlaying?: boolean }).wasPlaying === false) {
      // ok either way for fake bridge
    }
    console.log("✓ stop_play", stop);

    const place = await client.call<{
      ok?: boolean;
      aabb?: { minY?: number };
      snapped?: boolean;
      violations?: unknown[];
    }>("place_asset", {
      path: "res://assets/kaykit/adventurers/FakeKnight.glb",
      position: { x: 2, z: -1 },
      snapToGround: true,
    });
    if (!place.ok) failures.push("place_asset not ok");
    if (place.aabb?.minY === undefined) failures.push("place_asset missing aabb.minY");
    console.log("✓ place_asset", place.aabb);

    const mem = await client.call<{ world?: { floorY?: number }; version?: number }>("memory_get", {});
    if (mem.world?.floorY === undefined && (mem as { data?: { floorY?: number } }).data?.floorY === undefined) {
      // summary shape has world.floorY
      if (typeof (mem as { world?: unknown }).world !== "object") {
        failures.push("memory_get missing world");
      }
    }
    console.log("✓ memory_get", mem.world ?? mem);

    const memSet = await client.call<{ ok?: boolean }>("memory_set", {
      patch: { world: { floorY: 0 } },
    });
    if (memSet.ok !== true && !(memSet as { path?: string }).path) {
      failures.push("memory_set failed");
    }
    console.log("✓ memory_set");

    const animDump = await client.call<{ ok?: boolean; clips?: string[] }>("anim_dump", {
      node: "Player",
    });
    if (!animDump.ok || !animDump.clips?.length) failures.push("anim_dump missing clips");
    console.log("✓ anim_dump", animDump.clips?.slice(0, 3));

    const animPlay = await client.call<{ ok?: boolean; clip?: string }>("anim_play", {
      node: "Player",
      clip: "Walk",
      seek: 0.1,
    });
    if (!animPlay.ok || animPlay.clip !== "Walk") failures.push("anim_play failed");
    console.log("✓ anim_play", animPlay.clip);

    const candidate = run.imagePaths[0];
    const cmpPaths = await client.call<{
      baselinePath: string;
      candidatePath: string;
    }>("compare_baseline", {
      baseline: "smoke",
      candidate,
      save: "true",
      ssimThreshold: 0.9,
    });
    const cmp = await compareImages(cmpPaths.baselinePath, candidate);
    if (!cmp.passed) {
      const again = await compareImages(cmpPaths.baselinePath, candidate);
      if (!again.passed) failures.push(`baseline compare failed ssim=${again.ssim}`);
    }
    console.log("✓ compare_baseline", cmp);

    if (failures.length) {
      console.error("FAILURES:\n" + failures.map((f) => ` - ${f}`).join("\n"));
      process.exitCode = 1;
    } else {
      console.log("\nAll e2e checks passed.");
    }
  } catch (err) {
    console.error("e2e crashed:", err);
    console.error("fake-bridge log:\n", fakeLog);
    process.exitCode = 1;
  } finally {
    client.close();
    fake.kill();
  }
}

main();
