/**
 * Dev smoke test: attempt unity_status against a live Editor.
 * Exit 0 even when Unity is down (prints guidance); exit 1 on unexpected crashes.
 */
import { UnityClient } from "./unityClient.js";

async function main() {
  const client = new UnityClient();
  console.log(`Probing Unity harness at ${client.address} ...`);
  try {
    const status = await client.call("status", {}, 5000);
    console.log("OK — Unity responded:");
    console.log(JSON.stringify(status, null, 2));
  } catch (err) {
    console.log("Unity not reachable (expected if Editor is closed):");
    console.log(err instanceof Error ? err.message : String(err));
    console.log(
      "Start Unity with com.indieai.harness installed, then re-run: npm run smoke",
    );
  } finally {
    client.close();
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
