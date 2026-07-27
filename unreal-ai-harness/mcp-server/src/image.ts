import fs from "node:fs/promises";
import path from "node:path";
import sharp from "sharp";

const DEFAULT_MAX_WIDTH = Number(process.env.UNREAL_HARNESS_IMAGE_WIDTH ?? 768);

export type PixelViolation = {
  code: string;
  severity: string;
  message: string;
  implicatedAssets: string[];
};

export type PixelMetrics = {
  meanLuminance: number;
  magentaRatio: number;
  checkerRatio: number;
};

export async function loadAndDownscale(
  imagePath: string,
  maxWidth = DEFAULT_MAX_WIDTH,
): Promise<{ png: Buffer; width: number; height: number; base64: string } | null> {
  try {
    await fs.access(imagePath);
  } catch {
    return null;
  }

  const image = sharp(imagePath);
  const meta = await image.metadata();
  const width = meta.width ?? maxWidth;
  const resized =
    width > maxWidth
      ? image.resize({ width: maxWidth, withoutEnlargement: true })
      : image;

  const png = await resized.png().toBuffer();
  const outMeta = await sharp(png).metadata();
  return {
    png,
    width: outMeta.width ?? maxWidth,
    height: outMeta.height ?? 0,
    base64: png.toString("base64"),
  };
}

/** Pixel heuristics for Unreal (black screen + default checker material proxy). */
export async function analyzePixels(imagePath: string): Promise<{
  metrics: PixelMetrics;
  violations: PixelViolation[];
}> {
  const violations: PixelViolation[] = [];
  try {
    await fs.access(imagePath);
  } catch {
    return {
      metrics: { meanLuminance: 0, magentaRatio: 0, checkerRatio: 0 },
      violations: [
        {
          code: "missing_image",
          severity: "error",
          message: `Image not found: ${imagePath}`,
          implicatedAssets: [],
        },
      ],
    };
  }

  const { data, info } = await sharp(imagePath)
    .ensureAlpha()
    .raw()
    .toBuffer({ resolveWithObject: true });

  const channels = info.channels;
  const n = info.width * info.height;
  let lumAcc = 0;
  let magenta = 0;
  let checkerish = 0;
  const step = Math.max(1, Math.floor(n / 200000));
  let samples = 0;

  for (let i = 0; i < n; i += step) {
    const o = i * channels;
    const r = data[o] ?? 0;
    const g = data[o + 1] ?? 0;
    const b = data[o + 2] ?? 0;
    lumAcc += r * 0.3 + g * 0.59 + b * 0.11;
    // Unity-style magenta (kept for cross-engine assets)
    if (r > 200 && b > 200 && g < 40) magenta++;
    // Unreal WorldGridMaterial proxy: mid-gray checker-ish pixels
    const grayish = Math.abs(r - g) < 12 && Math.abs(g - b) < 12;
    const mid = r > 90 && r < 170;
    if (grayish && mid) checkerish++;
    samples++;
  }

  const meanLuminance = samples > 0 ? lumAcc / samples / 255 : 0;
  const magentaRatio = samples > 0 ? magenta / samples : 0;
  const checkerRatio = samples > 0 ? checkerish / samples : 0;

  if (meanLuminance < 0.02) {
    violations.push({
      code: "black_screen",
      severity: "error",
      message: `Mean luminance ${meanLuminance.toFixed(4)} below 0.02 — likely black screen / camera inside geometry.`,
      implicatedAssets: [],
    });
  }
  if (magentaRatio > 0.005) {
    violations.push({
      code: "magenta_pixels",
      severity: "error",
      message: `Magenta pixel ratio ${(magentaRatio * 100).toFixed(2)}% — missing shader/material.`,
      implicatedAssets: [],
    });
  }
  if (checkerRatio > 0.35 && meanLuminance > 0.2 && meanLuminance < 0.65) {
    violations.push({
      code: "default_material",
      severity: "warning",
      message: `High mid-gray checker-like ratio ${(checkerRatio * 100).toFixed(1)}% — possible default/WorldGrid material dominance.`,
      implicatedAssets: [],
    });
  }

  return {
    metrics: { meanLuminance, magentaRatio, checkerRatio },
    violations,
  };
}

export async function compareImages(
  baselinePath: string,
  candidatePath: string,
  diffOutPath?: string,
): Promise<{
  ssim: number;
  phashDistance: number;
  passed: boolean;
  ssimThreshold: number;
  diffImagePath: string;
}> {
  const threshold = Number(process.env.UNREAL_HARNESS_SSIM_THRESHOLD ?? 0.95);
  const size = 64;

  const [baseRaw, candRaw] = await Promise.all([
    sharp(baselinePath).grayscale().resize(size, size, { fit: "fill" }).raw().toBuffer(),
    sharp(candidatePath).grayscale().resize(size, size, { fit: "fill" }).raw().toBuffer(),
  ]);

  const ssim = approxSsim(baseRaw, candRaw);
  const phashDistance = hamming(phash(baseRaw, size), phash(candRaw, size));

  let diffImagePath = "";
  if (diffOutPath) {
    const diff = Buffer.alloc(size * size);
    for (let i = 0; i < size * size; i++) {
      diff[i] = Math.min(255, Math.abs(baseRaw[i] - candRaw[i]) * 4);
    }
    await fs.mkdir(path.dirname(diffOutPath), { recursive: true });
    await sharp(diff, { raw: { width: size, height: size, channels: 1 } })
      .png()
      .toFile(diffOutPath);
    diffImagePath = diffOutPath;
  }

  return {
    ssim,
    phashDistance,
    passed: ssim >= threshold && phashDistance <= 10,
    ssimThreshold: threshold,
    diffImagePath,
  };
}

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

  const c1 = 6.5025;
  const c2 = 58.5225;
  const num = (2 * meanA * meanB + c1) * (2 * cov + c2);
  const den = (meanA * meanA + meanB * meanB + c1) * (varA + varB + c2);
  return den === 0 ? 0 : Math.max(0, Math.min(1, num / den));
}

function phash(pixels: Buffer, size: number): bigint {
  const step = Math.max(1, Math.floor(size / 8));
  const samples: number[] = [];
  for (let y = 0; y < 8; y++) {
    for (let x = 0; x < 8; x++) {
      const idx = Math.min(size * size - 1, y * step * size + x * step);
      samples.push(pixels[idx] ?? 0);
    }
  }
  const avg = samples.reduce((s, v) => s + v, 0) / samples.length;
  let bits = 0n;
  for (let i = 0; i < 64; i++) {
    if (samples[i] >= avg) bits |= 1n << BigInt(i);
  }
  return bits;
}

function hamming(a: bigint, b: bigint): number {
  let x = a ^ b;
  let count = 0;
  while (x > 0n) {
    count += Number(x & 1n);
    x >>= 1n;
  }
  return count;
}
