/**
 * End-to-end test against fakeBridge (no Unreal required).
 * Spawns fake bridge, exercises all core methods, exits non-zero on failure.
 */
import { spawn, type ChildProcess } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { UnrealClient } from "./unrealClient.js";
import { compareImages } from "./compare.js";
import { analyzePixels } from "./image.js";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const PORT = Number(process.env.UNREAL_HARNESS_PORT ?? 8788);

async function sleep(ms: number) {
  await new Promise((r) => setTimeout(r, ms));
}

async function waitForPort(client: UnrealClient, attempts = 40) {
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
    env: { ...process.env, UNREAL_HARNESS_PORT: String(PORT) },
    stdio: ["ignore", "pipe", "pipe"],
  }) as ChildProcess;

  let fakeLog = "";
  fake.stdout?.on("data", (d) => {
    fakeLog += d.toString();
  });
  fake.stderr?.on("data", (d) => {
    fakeLog += d.toString();
  });

  const client = new UnrealClient({ port: PORT });
  const failures: string[] = [];

  try {
    await waitForPort(client);
    console.log("✓ status reachable");

    const status = await client.call<Record<string, unknown>>("status");
    if (!status.connected && status.engine !== "unreal-fake") {
      // connected may be true; engine should be unreal-fake
    }
    if (status.engine !== "unreal-fake") failures.push("status.engine != unreal-fake");

    const log = await client.call<{ entries: unknown[] }>("log", { severity: "Warning" });
    if (!Array.isArray(log.entries)) failures.push("log.entries missing");
    console.log("✓ log");

    const cons = await client.call("console", { command: "stat fps" });
    if (!(cons as { queued?: boolean }).queued) failures.push("console not queued");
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

    await client.call("input", { action: "ce Jump", duration: 0.1 });
    console.log("✓ input");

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
      // first save then compare against itself should pass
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
