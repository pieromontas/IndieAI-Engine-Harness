import fs from "node:fs/promises";
import path from "node:path";
import sharp from "sharp";

export type CompareResult = {
  ssim: number;
  phashDistance: number;
  /** Share of the picture, in percent, where something visibly changed. */
  changedPercent: number;
  passed: boolean;
  ssimThreshold: number;
  maxChangedPercent: number;
  diffImagePath: string;
};

export type CompareOptions = {
  ssimThreshold?: number;
  maxChangedPercent?: number;
};

const GRAY_SIZE = 64;
const MAX_PHASH_DISTANCE = 10;
/** In gray levels out of 255. */
const MIN_HASH_CHANGE = 8;
const COLOR_WIDTH = 640;
const CELL = 8;

/**
 * Compare a capture with a baseline. SSIM and the hash judge the picture as a whole, so a
 * small object can vanish without moving them; changedPercent catches those local changes.
 */
export async function compareImages(
  baselinePath: string,
  candidatePath: string,
  diffOutPath?: string,
  opts: CompareOptions = {},
): Promise<CompareResult> {
  const ssimThreshold = opts.ssimThreshold ?? envNumber("UNITY_HARNESS_SSIM_THRESHOLD", 0.95);
  const maxChangedPercent =
    opts.maxChangedPercent ?? envNumber("UNITY_HARNESS_MAX_CHANGED_PERCENT", 0.1);

  const meta = await sharp(baselinePath).metadata();
  const height = Math.max(
    CELL,
    Math.round((COLOR_WIDTH * (meta.height ?? 1)) / Math.max(1, meta.width ?? 1)),
  );

  const [base, cand] = await Promise.all([loadOpaque(baselinePath), loadOpaque(candidatePath)]);
  const [baseGray, candGray, baseColor, candColor] = await Promise.all([
    base.clone().grayscale().resize(GRAY_SIZE, GRAY_SIZE, { fit: "fill" }).raw().toBuffer(),
    cand.clone().grayscale().resize(GRAY_SIZE, GRAY_SIZE, { fit: "fill" }).raw().toBuffer(),
    base.clone().resize(COLOR_WIDTH, height, { fit: "fill" }).raw().toBuffer(),
    cand.clone().resize(COLOR_WIDTH, height, { fit: "fill" }).raw().toBuffer(),
  ]);

  const ssim = approxSsim(baseGray, candGray);
  const phashDistance = hashDistance(baseGray, candGray, GRAY_SIZE);
  const { changedPercent, diff } = compareColor(baseColor, candColor, COLOR_WIDTH, height);

  let diffImagePath = "";
  if (diffOutPath) {
    await fs.mkdir(path.dirname(diffOutPath), { recursive: true });
    await sharp(diff, { raw: { width: COLOR_WIDTH, height, channels: 3 } })
      .png()
      .toFile(diffOutPath);
    diffImagePath = diffOutPath;
  }

  return {
    ssim,
    phashDistance,
    changedPercent,
    passed:
      ssim >= ssimThreshold &&
      phashDistance <= MAX_PHASH_DISTANCE &&
      changedPercent <= maxChangedPercent,
    ssimThreshold,
    maxChangedPercent,
    diffImagePath,
  };
}

function envNumber(name: string, fallback: number): number {
  const raw = process.env[name]?.trim();
  const value = raw ? Number(raw) : NaN;
  return Number.isFinite(value) ? value : fallback;
}

/**
 * Decode to 8-bit RGB. Alpha is dropped before anything is resized: engines can save a
 * background with alpha 0, and resizing would turn its colour into black.
 */
async function loadOpaque(imagePath: string): Promise<sharp.Sharp> {
  const { data, info } = await sharp(imagePath)
    .removeAlpha()
    .toColourspace("srgb")
    .raw()
    .toBuffer({ resolveWithObject: true });
  return sharp(data, {
    raw: { width: info.width, height: info.height, channels: info.channels },
  }).toColourspace("srgb");
}

/**
 * Split both pictures into small cells and count a cell as changed when at least half of its
 * pixels differ. Noise and slightly shifted edges touch only a few pixels per cell. A thin
 * object lying across a cell border would do the same, so try four grid positions and keep
 * the one that finds the most.
 */
function compareColor(
  a: Buffer,
  b: Buffer,
  width: number,
  height: number,
): { changedPercent: number; diff: Buffer } {
  const diff = Buffer.alloc(width * height * 3);
  const changed = new Uint8Array(width * height);
  for (let i = 0; i < changed.length; i++) {
    const o = i * 3;
    let delta = 0;
    let brightest = 0;
    for (let c = 0; c < 3; c++) {
      delta = Math.max(delta, Math.abs(a[o + c] - b[o + c]));
      brightest = Math.max(brightest, a[o + c], b[o + c]);
    }
    // Dark scenes need a lower limit than bright ones for the same visible change.
    if (delta > 10 + brightest * 0.1) changed[i] = 1;
    diff.fill(Math.min(255, delta * 4), o, o + 3);
  }

  let best: Area[] = [];
  let bestArea = 0;
  for (const [offX, offY] of [[0, 0], [CELL / 2, 0], [0, CELL / 2], [CELL / 2, CELL / 2]]) {
    const cells = changedCells(changed, width, height, offX, offY);
    const area = cells.reduce((sum, c) => sum + (c.x1 - c.x0) * (c.y1 - c.y0), 0);
    if (area > bestArea) {
      best = cells;
      bestArea = area;
    }
  }

  for (const cell of best)
    for (let y = cell.y0; y < cell.y1; y++)
      for (let x = cell.x0; x < cell.x1; x++) diff[(y * width + x) * 3] = 255; // red

  return { changedPercent: Math.round((bestArea / changed.length) * 10000) / 100, diff };
}

type Area = { x0: number; y0: number; x1: number; y1: number };

function changedCells(
  changed: Uint8Array,
  width: number,
  height: number,
  offX: number,
  offY: number,
): Area[] {
  const out: Area[] = [];
  for (let cy = offY ? offY - CELL : 0; cy < height; cy += CELL) {
    for (let cx = offX ? offX - CELL : 0; cx < width; cx += CELL) {
      const cell = {
        x0: Math.max(0, cx),
        y0: Math.max(0, cy),
        x1: Math.min(width, cx + CELL),
        y1: Math.min(height, cy + CELL),
      };
      let count = 0;
      for (let y = cell.y0; y < cell.y1; y++)
        for (let x = cell.x0; x < cell.x1; x++) count += changed[y * width + x];
      if (count > 0 && count * 2 >= (cell.x1 - cell.x0) * (cell.y1 - cell.y0)) out.push(cell);
    }
  }
  return out;
}

/** Very small SSIM approximation on downscaled grayscale luma. */
function approxSsim(a: Buffer, b: Buffer): number {
  const n = Math.min(a.length, b.length);
  if (n === 0) return 0;
  let meanA = 0;
  let meanB = 0;
  for (let i = 0; i < n; i++) {
    meanA += a[i];
    meanB += b[i];
  }
  meanA /= n;
  meanB /= n;

  let varA = 0;
  let varB = 0;
  let cov = 0;
  for (let i = 0; i < n; i++) {
    const da = a[i] - meanA;
    const db = b[i] - meanB;
    varA += da * da;
    varB += db * db;
    cov += da * db;
  }
  varA /= n;
  varB /= n;
  cov /= n;

  const c1 = 6.5025; // (0.01*255)^2
  const c2 = 58.5225; // (0.03*255)^2
  const num = (2 * meanA * meanB + c1) * (2 * cov + c2);
  const den = (meanA * meanA + meanB * meanB + c1) * (varA + varB + c2);
  return den === 0 ? 0 : Math.max(0, Math.min(1, num / den));
}

/**
 * Perceptual hash distance over an 8x8 grid: how many points went from the darker to the
 * lighter side of the picture's average, or back. A point only counts when its own brightness
 * changed too; on a flat background the average alone would flip nearly all of them.
 */
function hashDistance(a: Buffer, b: Buffer, size: number): number {
  const pa = hashSamples(a, size);
  const pb = hashSamples(b, size);
  const avgA = average(pa);
  const avgB = average(pb);
  let count = 0;
  for (let i = 0; i < pa.length; i++) {
    const flipped = pa[i] >= avgA !== pb[i] >= avgB;
    if (flipped && Math.abs(pa[i] - pb[i]) > MIN_HASH_CHANGE) count++;
  }
  return count;
}

function hashSamples(pixels: Buffer, size: number): number[] {
  const step = Math.floor(size / 8);
  const samples: number[] = [];
  for (let y = 0; y < 8; y++)
    for (let x = 0; x < 8; x++) samples.push(pixels[y * step * size + x * step]);
  return samples;
}

function average(values: number[]): number {
  return values.reduce((sum, v) => sum + v, 0) / values.length;
}
