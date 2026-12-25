import type { ContentBlock } from "./types.js";
import { analyzePixels, loadAndDownscale } from "./image.js";

export type IncludeImagesMode = "never" | "on-failure" | "final-only" | "always";
export type ResponseDetail = "summary" | "full";

export type Violation = { severity?: string; code?: string; message?: string };
type Beat = { imagePath?: string; violations?: Violation[] } & Record<string, unknown>;

const MAX_SUMMARY_ERRORS = 3;
const MAX_ERROR_CHARS = 300;

export function defaultIncludeImages(): IncludeImagesMode {
  const v = (process.env.HARNESS_INCLUDE_IMAGES ?? "on-failure").toLowerCase();
  if (v === "never" || v === "always" || v === "final-only" || v === "on-failure") {
    return v;
  }
  return "on-failure";
}

export function defaultResponseDetail(): ResponseDetail {
  return (process.env.HARNESS_RESPONSE_DETAIL ?? "").toLowerCase() === "full" ? "full" : "summary";
}

export function defaultMaxImages(): number {
  const n = Number(process.env.HARNESS_MAX_IMAGES?.trim() || 3);
  return Number.isFinite(n) && n >= 0 ? Math.floor(n) : 3;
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
  if (mode === "always" || mode === "final-only") return true;
  if (opts.passed === false) return true;
  if (opts.ok === false) return true;
  return (opts.violations?.length ?? 0) > 0;
}

/** Images of beats with violations, the ones with errors first. */
function flaggedImages(beats: unknown): string[] {
  if (!Array.isArray(beats)) return [];
  const flagged = (beats as Beat[]).filter((b) => b?.imagePath && b.violations?.length);
  const hasError = (b: Beat) => b.violations!.some((v) => v.severity === "error");
  return [...flagged.filter(hasError), ...flagged.filter((b) => !hasError(b))].map(
    (b) => b.imagePath!,
  );
}

export function selectImagePaths(
  paths: string[],
  mode: IncludeImagesMode,
  attach: boolean,
  maxImages: number,
  beats?: unknown,
): string[] {
  const available = paths.filter(Boolean);
  if (!attach || maxImages === 0) return [];
  if (mode === "final-only") return available.slice(-1);
  if (mode === "always") return available.slice(-maxImages);

  // on-failure: show what failed, then fill up with the most recent captures.
  const wanted = [
    ...flaggedImages(beats).filter((p) => available.includes(p)),
    ...[...available].reverse(),
  ];
  const picked = new Set([...new Set(wanted)].slice(0, maxImages));
  return available.filter((p) => picked.has(p));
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

function isErrorEntry(entry: unknown): entry is { message?: string } {
  const type = (entry as { type?: unknown } | null)?.type;
  return typeof type === "string" && /^(error|assert|exception|fatal|critical)$/i.test(type);
}

/** Newest `limit` entries, saying how many older ones were left out. */
export function trimConsole(result: unknown, limit: number): unknown {
  const entries = (result as { entries?: unknown } | null)?.entries;
  if (!Array.isArray(entries) || entries.length <= limit) return result;
  const omitted = entries.slice(0, -limit);
  return {
    ...(result as Record<string, unknown>),
    entries: entries.slice(-limit),
    omitted: omitted.length,
    omittedErrors: omitted.filter(isErrorEntry).length,
  };
}

/** Summaries drop the console, but must not hide that something was thrown. */
function consoleErrors(entries: unknown): Record<string, unknown> {
  // The addon logs a repeating error again at 10, 100, ... occurrences: count it once.
  const errors = Array.isArray(entries)
    ? entries.filter(isErrorEntry).filter((e) => !(Number((e as { count?: unknown }).count) > 1))
    : [];
  if (errors.length === 0) return {};
  const messages = new Set(
    errors.map((e) => String(e.message ?? "").slice(0, MAX_ERROR_CHARS)).reverse(),
  );
  return {
    consoleErrorCount: errors.length,
    consoleErrors: [...messages].slice(0, MAX_SUMMARY_ERRORS),
  };
}

export function compactCapturePayload(
  result: Record<string, unknown>,
  detail: ResponseDetail,
): Record<string, unknown> {
  // Captures are written next to their image; the engines do not return that path.
  const reportPath =
    result.reportPath ??
    (typeof result.imagePath === "string" && result.imagePath !== ""
      ? result.imagePath.replace(/[^\\/]+$/, "capture.json")
      : undefined);
  if (detail === "full") return { ...result, reportPath };
  return {
    runId: result.runId,
    imagePath: result.imagePath,
    cameraName: result.cameraName,
    metrics: result.metrics,
    violations: result.violations,
    ...consoleErrors(result.console),
    error: result.error ?? undefined,
    reportPath,
    imagesAttached: result.imagesAttached,
  };
}

export function compactScenarioPayload(
  result: Record<string, unknown>,
  detail: ResponseDetail,
): Record<string, unknown> {
  if (detail === "full") return result;

  const beats = result.beats;
  const compactBeats = Array.isArray(beats)
    ? beats.map((b) => {
        if (typeof b !== "object" || !b) return b;
        const beat = b as Beat;
        return {
          index: beat.index,
          type: beat.type,
          detail: beat.detail,
          imagePath: beat.imagePath,
          ...(beat.violations?.length
            ? { violations: [...new Set(beat.violations.map((v) => v.code))] }
            : {}),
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
    ...consoleErrors(result.console),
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

/**
 * The engine does no pixel checks, so look at every capture here. Error-level findings
 * (black screen, missing shader) fail the run, as they do in the Unity harness.
 */
export async function enrichWithPixelHeuristics<
  T extends {
    ok?: boolean;
    passed?: boolean;
    verdict?: string;
    error?: string;
    imagePath?: string;
    imagePaths?: string[];
    beats?: unknown;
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
  if (paths.length === 0) return result;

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

  const found = new Map<string, Violation[]>();
  let metrics: Record<string, unknown> = {};
  for (const p of new Set(paths)) {
    const analysis = await analyzePixels(p);
    // This process may not see the engine's files (remote host): that says nothing about the run.
    if (analysis.violations.some((v) => v.code === "missing_image")) {
      found.set(p, [{ code: "missing_image", severity: "warning", message: `Not checked, file not readable: ${p}` }]);
      continue;
    }
    metrics = { ...analysis.metrics };
    const name = p.split(/[\\/]/).pop();
    found.set(
      p,
      analysis.violations.map((v) => ({ ...v, message: `${name}: ${v.message}` })),
    );
  }

  const added = [...found.values()].flat();
  const enriched: T = {
    ...result,
    violations: [...(result.violations ?? []), ...added],
    metrics: { ...existing, ...metrics },
    finalMetrics: { ...(result.finalMetrics ?? {}), ...metrics },
  };
  if (Array.isArray(result.beats)) {
    enriched.beats = result.beats.map((b: Beat) => {
      const extra = found.get(b?.imagePath ?? "") ?? [];
      return extra.length > 0 ? { ...b, violations: [...(b.violations ?? []), ...extra] } : b;
    });
  }

  const failure = added.find((v) => v.severity === "error");
  if (failure && typeof result.ok === "boolean") {
    enriched.ok = false;
    enriched.error = result.error || failure.message;
    if (typeof result.passed === "boolean") enriched.passed = false;
    if (typeof result.verdict === "string" && result.ok) {
      enriched.verdict = `FAIL — ${failure.message}`;
    }
  }
  return enriched;
}
