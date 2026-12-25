import fs from "node:fs/promises";
import sharp from "sharp";

const DEFAULT_MAX_WIDTH = Number(process.env.GODOT_HARNESS_IMAGE_WIDTH ?? 768);

export type PixelViolation = {
  code: string;
  severity: string;
  message: string;
  implicatedAssets: string[];
};

export type PixelMetrics = {
  meanLuminance: number;
  magentaRatio: number;
  errorMaterialRatio: number;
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

/** Pixel heuristics for Godot (black screen + magenta/error material proxy). */
export async function analyzePixels(imagePath: string): Promise<{
  metrics: PixelMetrics;
  violations: PixelViolation[];
}> {
  const violations: PixelViolation[] = [];
  try {
    await fs.access(imagePath);
  } catch {
    return {
      metrics: { meanLuminance: 0, magentaRatio: 0, errorMaterialRatio: 0 },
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
  let errorish = 0;
  const step = Math.max(1, Math.floor(n / 200000));
  let samples = 0;

  for (let i = 0; i < n; i += step) {
    const o = i * channels;
    const r = data[o] ?? 0;
    const g = data[o + 1] ?? 0;
    const b = data[o + 2] ?? 0;
    lumAcc += r * 0.3 + g * 0.59 + b * 0.11;
    if (r > 200 && b > 200 && g < 40) magenta++;
    // Godot error/pink-ish placeholder heuristic
    if (r > 180 && g < 80 && b > 120) errorish++;
    samples++;
  }

  const meanLuminance = samples > 0 ? lumAcc / samples / 255 : 0;
  const magentaRatio = samples > 0 ? magenta / samples : 0;
  const errorMaterialRatio = samples > 0 ? errorish / samples : 0;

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
  if (errorMaterialRatio > 0.02) {
    violations.push({
      code: "error_material",
      severity: "warning",
      message: `Error-material-like pixel ratio ${(errorMaterialRatio * 100).toFixed(2)}%.`,
      implicatedAssets: [],
    });
  }

  return {
    metrics: { meanLuminance, magentaRatio, errorMaterialRatio },
    violations,
  };
}
