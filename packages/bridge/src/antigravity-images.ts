import { statSync } from "node:fs";
import { extname, isAbsolute, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { extractImagePathsFromText } from "./image-store.js";
import { extractMarkdownImages } from "./markdown-images.js";

const IMAGE_FILE_EXTENSIONS = new Set([".png", ".jpg", ".jpeg", ".gif", ".webp"]);
const FILE_URL_RE = /file:\/\/\/[^\s<>)"'`]+/gi;

export function defaultIsImageFile(filePath: string): boolean {
  try {
    return statSync(filePath).isFile();
  } catch {
    return false;
  }
}

export function formatAntigravityImageGenerationResult(
  status: string,
  prompt: string,
  savedPaths: readonly string[],
): string {
  const lines = [`status: ${status}`];
  if (prompt) lines.push(`revisedPrompt: ${prompt}`);
  for (const savedPath of savedPaths) {
    lines.push(`savedPath: ${savedPath}`);
  }
  return lines.join("\n");
}

/** The prompt may name several input images. Only the paths recorded by
 * the generator are outputs. A failed call may include arbitrary diagnostics. */
export function generatedImageResultPaths(content: string): string[] {
  if (!content.startsWith("status: completed\n")) return [];
  return content.split("\n")
    .filter((line) => line.startsWith("savedPath: "))
    .map((line) => line.slice("savedPath: ".length))
    .filter((path) => isAbsolute(path) && IMAGE_FILE_EXTENSIONS.has(extname(path).toLowerCase()));
}

/**
 * Extracts existing local image paths from an assistant reply that reports
 * `image-generator` output (markdown images, `file://` links, or bare paths).
 */
export function extractGeneratedImagePaths(
  text: string,
  cwd: string,
  isFile: (path: string) => boolean = defaultIsImageFile,
): string[] {
  const candidates: string[] = [];
  for (const image of extractMarkdownImages(text)) {
    if (!isAbsolute(image.path) && !cwd) continue;
    candidates.push(isAbsolute(image.path) ? resolve(image.path) : resolve(cwd, image.path));
  }
  for (const [rawUrl] of text.matchAll(FILE_URL_RE)) {
    const cleaned = rawUrl.replace(/[.,;:!?]+$/, "");
    try {
      const localPath = fileURLToPath(cleaned);
      if (IMAGE_FILE_EXTENSIONS.has(extname(localPath).toLowerCase())) {
        candidates.push(resolve(localPath));
      }
    } catch {
      // Ignore malformed file URLs.
    }
  }
  for (const rawPath of extractImagePathsFromText(text)) {
    candidates.push(resolve(rawPath));
  }

  const seen = new Set<string>();
  const existing: string[] = [];
  for (const candidate of candidates) {
    if (seen.has(candidate)) continue;
    seen.add(candidate);
    if (isFile(candidate)) existing.push(candidate);
  }
  return existing;
}
