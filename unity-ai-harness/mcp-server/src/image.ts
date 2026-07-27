import fs from "node:fs/promises";
import path from "node:path";
import sharp from "sharp";

const DEFAULT_MAX_WIDTH = Number(process.env.UNITY_HARNESS_IMAGE_WIDTH ?? 768);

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

/** Very small SSIM approximation on downscaled grayscale luma. */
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
  const threshold = Number(process.env.UNITY_HARNESS_SSIM_THRESHOLD ?? 0.95);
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

  const c1 = 6.5025; // (0.01*255)^2
  const c2 = 58.5225; // (0.03*255)^2
  const num = (2 * meanA * meanB + c1) * (2 * cov + c2);
  const den = (meanA * meanA + meanB * meanB + c1) * (varA + varB + c2);
  return den === 0 ? 0 : Math.max(0, Math.min(1, num / den));
}

/** 64-bit perceptual hash from 8x8 DCT-ish average (simplified aHash). */
function phash(pixels: Buffer, size: number): bigint {
  // average hash on 8x8 subsample
  const step = Math.max(1, Math.floor(size / 8));
  const samples: number[] = [];
  for (let y = 0; y < 8; y++) {
    for (let x = 0; x < 8; x++) {
      const idx = Math.min(size * size - 1, (y * step) * size + x * step);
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
