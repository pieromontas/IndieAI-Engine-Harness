/**
 * Dev smoke test: attempt godot_status against a live Editor / fake bridge.
 */
import { GodotClient } from "./godotClient.js";

async function main() {
  const client = new GodotClient();
  console.log(`Probing Godot harness at ${client.address} ...`);
  try {
    const status = await client.call("status", {}, 5000);
    console.log("OK — Godot responded:");
    console.log(JSON.stringify(status, null, 2));
  } catch (err) {
    console.log("Godot not reachable (expected if Editor is closed):");
    console.log(err instanceof Error ? err.message : String(err));
    console.log("Start Godot with indieai_harness, or run: npm run fake-bridge");
  } finally {
    client.close();
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
