import fs from "node:fs/promises";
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
