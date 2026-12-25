import type { ContentBlock } from "./types.js";
import { analyzePixels, loadAndDownscale } from "./image.js";

export type IncludeImagesMode = "never" | "on-failure" | "final-only" | "always";
export type ResponseDetail = "summary" | "full";

export type Violation = { severity?: string; code?: string; message?: string };

export function defaultIncludeImages(): IncludeImagesMode {
  const v = (process.env.HARNESS_INCLUDE_IMAGES ?? "on-failure").toLowerCase();
  if (v === "never" || v === "always" || v === "final-only" || v === "on-failure") {
    return v;
  }
  return "on-failure";
}

export function defaultResponseDetail(): ResponseDetail {
  return process.env.HARNESS_RESPONSE_DETAIL === "full" ? "full" : "summary";
}

export function defaultMaxImages(): number {
  const n = Number(process.env.HARNESS_MAX_IMAGES ?? 3);
  return Number.isFinite(n) && n > 0 ? n : 3;
}

export function resolveIncludeImages(
  explicit: IncludeImagesMode | undefined,
): IncludeImagesMode {
  return explicit ?? defaultIncludeImages();
}

export function resolveResponseDetail(
  explicit: ResponseDetail | undefined,
): ResponseDetail {
  return explicit ?? defaultResponseDetail();
}

export function shouldAttachImages(
  mode: IncludeImagesMode,
  opts: { violations?: Violation[]; ok?: boolean; passed?: boolean },
): boolean {
  if (mode === "never") return false;
  if (mode === "always") return true;
  if (opts.passed === false) return true;
  if (opts.ok === false) return true;
  return (opts.violations?.length ?? 0) > 0;
}

export function selectImagePaths(
  paths: string[],
  mode: IncludeImagesMode,
  attach: boolean,
  maxImages: number,
): string[] {
  const filtered = paths.filter(Boolean);
  if (!attach && mode !== "always") return [];
  if (mode === "final-only") {
    const last = filtered.at(-1);
    return last ? [last] : [];
  }
  return filtered.slice(-maxImages);
}

export async function imagesFromPaths(
  paths: string[],
  maxImages = defaultMaxImages(),
): Promise<ContentBlock[]> {
  const blocks: ContentBlock[] = [];
  for (const p of paths.slice(0, maxImages)) {
    const img = await loadAndDownscale(p);
    if (!img) continue;
    blocks.push({
      type: "image",
      data: img.base64,
      mimeType: "image/png",
    });
  }
  return blocks;
}

export function formatJson(obj: unknown, detail: ResponseDetail): string {
  return JSON.stringify(obj, null, detail === "full" ? 2 : 0);
}

export function trimConsole(consoleData: unknown, limit = 20): unknown {
  if (Array.isArray(consoleData)) return consoleData.slice(-limit);
  if (consoleData && typeof consoleData === "object") {
    const rec = consoleData as Record<string, unknown>;
    if (Array.isArray(rec.entries)) {
      return { ...rec, entries: rec.entries.slice(-limit) };
    }
    if (Array.isArray(rec.lines)) {
      return { ...rec, lines: rec.lines.slice(-limit) };
    }
  }
  return consoleData;
}

export function compactCapturePayload(
  result: Record<string, unknown>,
  detail: ResponseDetail,
): Record<string, unknown> {
  if (detail === "full") {
    return {
      ...result,
      console: trimConsole(result.console),
    };
  }
  return {
    runId: result.runId,
    imagePath: result.imagePath,
    metrics: result.metrics,
    violations: result.violations,
    error: result.error ?? undefined,
    reportPath: result.reportPath,
  };
}

export function compactScenarioPayload(
  result: Record<string, unknown>,
  detail: ResponseDetail,
): Record<string, unknown> {
  if (detail === "full") {
    return {
      ...result,
      console: trimConsole(result.console),
    };
  }

  const beats = result.beats;
  const compactBeats = Array.isArray(beats)
    ? beats.map((b) => {
        if (typeof b !== "object" || !b) return b;
        const beat = b as Record<string, unknown>;
        return {
          index: beat.index,
          type: beat.type,
          detail: beat.detail,
          imagePath: beat.imagePath,
        };
      })
    : beats;

  return {
    runId: result.runId,
    ran: result.ran ?? result.ok,
    passed: result.passed ?? result.ok,
    ok: result.ok,
    verdict: result.verdict,
    checks: result.checks,
    error: result.error,
    scenarioId: result.scenarioId,
    scenarioName: result.scenarioName,
    seed: result.seed,
    seedApplied: result.seedApplied,
    gameErrors: result.gameErrors,
    durationSeconds: result.durationSeconds,
    reportPath: result.reportPath,
    imagePaths: result.imagePaths,
    violations: result.violations,
    finalMetrics: result.finalMetrics,
    beats: compactBeats,
    stoppedPlay: result.stoppedPlay,
    keepPlaying: result.keepPlaying,
  };
}

export function compareImagePaths(
  passed: boolean,
  mode: IncludeImagesMode,
  candidatePath: string,
  baselinePath: string,
  diffPath: string,
): string[] {
  if (mode === "never") return [];
  if (mode === "always") {
    return [candidatePath, baselinePath, diffPath].filter(Boolean);
  }
  if (passed) return [];
  return [candidatePath, diffPath].filter(Boolean);
}

/** Pixel heuristics on the last capture only (engine metrics may be placeholders). */
export async function enrichWithPixelHeuristics<
  T extends {
    imagePath?: string;
    imagePaths?: string[];
    violations?: Violation[];
    metrics?: Record<string, unknown>;
    finalMetrics?: Record<string, unknown> | null;
  },
>(result: T): Promise<T> {
  if (process.env.HARNESS_PIXEL_HEURISTICS === "false") {
    return result;
  }

  const paths = [
    ...(result.imagePaths ?? []),
    ...(result.imagePath ? [result.imagePath] : []),
  ].filter(Boolean);

  const lastPath = paths.at(-1);
  if (!lastPath) return result;

  const existing = (result.metrics ?? result.finalMetrics ?? {}) as Record<
    string,
    unknown
  >;
  if (
    typeof existing.meanLuminance === "number" &&
    existing.meanLuminance >= 0
  ) {
    return result;
  }

  const { metrics, violations } = await analyzePixels(lastPath);
  return {
    ...result,
    violations: [...(result.violations ?? []), ...violations],
    metrics: { ...existing, ...metrics },
    finalMetrics: { ...(result.finalMetrics ?? {}), ...metrics },
  };
}
