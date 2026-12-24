import fs from "node:fs";
import fsp from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const KIT_PATH = path.join(HERE, "..", "kit.json");

const ASSET_EXT = new Set([".glb", ".gltf", ".fbx", ".obj", ".tscn", ".tres", ".png", ".jpg", ".jpeg", ".webp"]);

export type Kit = {
  name: string;
  description: string;
  roles: Record<
    string,
    {
      pack: string;
      url: string;
      license: string;
      localDirs: string[];
      notes: string;
    }
  >;
  tuneDefaults: Record<string, unknown>;
  requiredRelativeDirs: string[];
};

export function loadKit(): Kit {
  return JSON.parse(fs.readFileSync(KIT_PATH, "utf8")) as Kit;
}

/** Project root: GODOT_PROJECT_ROOT or first existing candidate. */
export function resolveProjectRoot(): string {
  const env = process.env.GODOT_PROJECT_ROOT?.trim();
  if (env && fs.existsSync(env)) return path.resolve(env);

  const candidates = [
    "D:/AIDev/Godot/Kiyo/new-game-project",
    path.join(HERE, "..", "..", "..", "D:", "AIDev", "Godot", "Kiyo", "new-game-project"),
  ];
  for (const c of candidates) {
    if (fs.existsSync(path.join(c, "project.godot"))) return path.resolve(c);
  }
  // Fallback: cwd if it looks like a Godot project
  if (fs.existsSync(path.join(process.cwd(), "project.godot"))) {
    return path.resolve(process.cwd());
  }
  return env ? path.resolve(env) : "D:/AIDev/Godot/Kiyo/new-game-project";
}

export type AssetHit = {
  name: string;
  relativePath: string;
  absolutePath: string;
  resPath: string;
  ext: string;
  role?: string;
  bytes: number;
};

function walkSync(dir: string, root: string, out: AssetHit[], role?: string, depth = 0): void {
  if (depth > 12) return;
  let entries: fs.Dirent[];
  try {
    entries = fs.readdirSync(dir, { withFileTypes: true });
  } catch {
    return;
  }
  for (const ent of entries) {
    if (ent.name.startsWith(".")) continue;
    const full = path.join(dir, ent.name);
    if (ent.isDirectory()) {
      if (ent.name === ".godot" || ent.name === "node_modules") continue;
      walkSync(full, root, out, role, depth + 1);
      continue;
    }
    const ext = path.extname(ent.name).toLowerCase();
    if (!ASSET_EXT.has(ext)) continue;
    // Skip Godot import sidecars as primary hits
    if (ent.name.endsWith(".import")) continue;
    const rel = path.relative(root, full).replace(/\\/g, "/");
    let bytes = 0;
    try {
      bytes = fs.statSync(full).size;
    } catch {
      /* ignore */
    }
    out.push({
      name: ent.name,
      relativePath: rel,
      absolutePath: full.replace(/\\/g, "/"),
      resPath: `res://${rel}`,
      ext,
      role,
      bytes,
    });
  }
}

export function listAssets(opts: {
  projectRoot?: string;
  role?: string;
  query?: string;
  extensions?: string[];
  limit?: number;
}): { projectRoot: string; count: number; assets: AssetHit[]; missingDirs: string[] } {
  const projectRoot = opts.projectRoot ?? resolveProjectRoot();
  const kit = loadKit();
  const missingDirs: string[] = [];
  const hits: AssetHit[] = [];

  const roles = opts.role
    ? { [opts.role]: kit.roles[opts.role] }
    : kit.roles;

  for (const [roleName, role] of Object.entries(roles)) {
    if (!role) continue;
    for (const relDir of role.localDirs) {
      const abs = path.join(projectRoot, relDir);
      if (!fs.existsSync(abs)) {
        missingDirs.push(relDir.replace(/\\/g, "/"));
        continue;
      }
      walkSync(abs, projectRoot, hits, roleName);
    }
  }

  // Also scan generic assets/ for leftovers if no role filter
  if (!opts.role) {
    const generic = path.join(projectRoot, "assets");
    if (fs.existsSync(generic)) {
      walkSync(generic, projectRoot, hits, "other");
    }
  }

  // Dedupe by absolute path
  const seen = new Set<string>();
  let assets = hits.filter((h) => {
    if (seen.has(h.absolutePath)) return false;
    seen.add(h.absolutePath);
    return true;
  });

  if (opts.extensions?.length) {
    const allow = new Set(opts.extensions.map((e) => (e.startsWith(".") ? e : `.${e}`).toLowerCase()));
    assets = assets.filter((a) => allow.has(a.ext));
  }

  if (opts.query) {
    const q = opts.query.toLowerCase();
    assets = assets.filter(
      (a) => a.name.toLowerCase().includes(q) || a.relativePath.toLowerCase().includes(q),
    );
  }

  // Prefer mesh formats first
  const rank = (ext: string) => {
    if (ext === ".glb" || ext === ".gltf") return 0;
    if (ext === ".fbx") return 1;
    if (ext === ".tscn") return 2;
    return 3;
  };
  assets.sort((a, b) => rank(a.ext) - rank(b.ext) || a.relativePath.localeCompare(b.relativePath));

  const limit = opts.limit ?? 80;
  return {
    projectRoot: projectRoot.replace(/\\/g, "/"),
    count: assets.length,
    assets: assets.slice(0, limit),
    missingDirs: [...new Set(missingDirs)],
  };
}

export async function ensureKitDirs(projectRoot?: string): Promise<{
  projectRoot: string;
  created: string[];
  existed: string[];
}> {
  const root = projectRoot ?? resolveProjectRoot();
  const kit = loadKit();
  const created: string[] = [];
  const existed: string[] = [];
  for (const rel of kit.requiredRelativeDirs) {
    const abs = path.join(root, rel);
    if (fs.existsSync(abs)) {
      existed.push(rel);
    } else {
      await fsp.mkdir(abs, { recursive: true });
      created.push(rel);
    }
  }
  // CREDITS stub
  const credits = path.join(root, "CREDITS.md");
  if (!fs.existsSync(credits)) {
    await fsp.writeFile(
      credits,
      `# Credits\n\nCC0 kit for Kiyo:\n\n- KayKit Adventurers / Animations / Dungeon — Kay Lousberg\n- LowPoly Animated Monsters — Quaternius\n`,
      "utf8",
    );
    created.push("CREDITS.md");
  }
  // Seed project memory if missing
  const memoryPath = path.join(root, "AIHarness", "project.json");
  if (!fs.existsSync(memoryPath)) {
    await fsp.mkdir(path.dirname(memoryPath), { recursive: true });
    const template = path.join(HERE, "..", "..", "templates", "AIHarness", "project.json");
    if (fs.existsSync(template)) {
      await fsp.copyFile(template, memoryPath);
    } else {
      await fsp.writeFile(
        memoryPath,
        JSON.stringify(
          {
            version: 1,
            world: { mainScene: "res://scenes/world_3d.tscn", floorY: 0, snapToGround: true },
            tuning: { playerTargetHeight: 1.85, monsterScaleRange: [0.8, 1.2] },
            assets: {},
            animation: {
              playerNode: "Player",
              clipMap: { idle: "", walk: "", run: "", attack: "", dodge: "", hit: "", death: "" },
              defaults: { walkSpeedScale: 1, xfade: 0.12, attackHitNormalized: 0.35 },
            },
            lessons: [],
          },
          null,
          2,
        ),
        "utf8",
      );
    }
    created.push("AIHarness/project.json");
  }
  return { projectRoot: root.replace(/\\/g, "/"), created, existed };
}

export function kitStatus(projectRoot?: string) {
  const root = projectRoot ?? resolveProjectRoot();
  const kit = loadKit();
  const listed = listAssets({ projectRoot: root, extensions: [".glb", ".gltf", ".fbx"], limit: 200 });
  const byRole: Record<string, number> = {};
  for (const a of listed.assets) {
    const r = a.role ?? "other";
    byRole[r] = (byRole[r] ?? 0) + 1;
  }
  const roleReady: Record<string, { ready: boolean; count: number; dirs: string[]; url: string }> = {};
  for (const [name, role] of Object.entries(kit.roles)) {
    const count = byRole[name] ?? 0;
    roleReady[name] = {
      ready: count > 0,
      count,
      dirs: role.localDirs,
      url: role.url,
    };
  }
  return {
    kit: kit.name,
    description: kit.description,
    projectRoot: root.replace(/\\/g, "/"),
    tuneDefaults: kit.tuneDefaults,
    roles: roleReady,
    missingDirs: listed.missingDirs,
    totalMeshAssets: listed.count,
  };
}
