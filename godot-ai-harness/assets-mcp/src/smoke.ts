import { ensureKitDirs, kitStatus, listAssets, resolveProjectRoot } from "./catalog.js";

async function main() {
  const root = resolveProjectRoot();
  console.log("projectRoot:", root);
  const ensured = await ensureKitDirs(root);
  console.log("ensure:", ensured);
  const status = kitStatus(root);
  console.log("kitStatus:", JSON.stringify(status, null, 2));
  const listed = listAssets({ projectRoot: root, extensions: [".glb", ".gltf"], limit: 10 });
  console.log("sample assets:", listed.count, listed.missingDirs);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
