/**
 * Dev smoke test: attempt unreal_status against a live Editor / fake bridge.
 */
import { UnrealClient } from "./unrealClient.js";

async function main() {
  const client = new UnrealClient();
  console.log(`Probing Unreal harness at ${client.address} ...`);
  try {
    const status = await client.call("status", {}, 5000);
    console.log("OK — Unreal responded:");
    console.log(JSON.stringify(status, null, 2));
  } catch (err) {
    console.log("Unreal not reachable (expected if Editor is closed):");
    console.log(err instanceof Error ? err.message : String(err));
    console.log("Start Unreal with AIHarness, or run: npm run fake-bridge");
  } finally {
    client.close();
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
