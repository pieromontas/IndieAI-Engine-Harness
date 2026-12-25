import fs from "node:fs/promises";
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
