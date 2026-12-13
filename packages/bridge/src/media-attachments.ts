import {
  ANTIGRAVITY_MAX_MEDIA_ATTACHMENT_BYTES,
  ANTIGRAVITY_MAX_MEDIA_ATTACHMENTS,
  ANTIGRAVITY_MAX_MEDIA_TOTAL_BYTES,
  isSupportedAntigravityAttachmentMime,
  sanitizeMediaAttachmentName,
} from "./antigravity-process.js";
import type { MediaAttachmentInput, MediaAttachmentSummary } from "./parser.js";

function decodedBase64ByteLength(base64: string): number {
  const clean = base64.replace(/\s+/g, "");
  if (!clean) return 0;
  let padding = 0;
  if (clean.endsWith("==")) padding = 2;
  else if (clean.endsWith("=")) padding = 1;
  return Math.max(0, Math.floor((clean.length * 3) / 4) - padding);
}

export function summarizeMediaAttachments(attachments: MediaAttachmentInput[]):
  { summaries: MediaAttachmentSummary[] } | { error: string } {
  if (attachments.length > ANTIGRAVITY_MAX_MEDIA_ATTACHMENTS) {
    return {
      error: `Too many media attachments (maximum ${ANTIGRAVITY_MAX_MEDIA_ATTACHMENTS}).`,
    };
  }
  const summaries: MediaAttachmentSummary[] = [];
  let totalBytes = 0;
  for (let i = 0; i < attachments.length; i++) {
    const att = attachments[i];
    const mimeType = att.mimeType.split(";", 1)[0]?.trim().toLowerCase() ?? "";
    if (!isSupportedAntigravityAttachmentMime(mimeType)) {
      return {
        error: `Unsupported media attachment type: ${att.mimeType || "(empty)"} (supported: application/pdf, audio/*, video/*).`,
      };
    }
    const size = decodedBase64ByteLength(att.base64);
    if (size === 0) {
      return { error: "Media attachment is empty." };
    }
    if (size > ANTIGRAVITY_MAX_MEDIA_ATTACHMENT_BYTES) {
      return {
        error: `Media attachment exceeds the ${Math.round(ANTIGRAVITY_MAX_MEDIA_ATTACHMENT_BYTES / (1024 * 1024))} MB per-file limit.`,
      };
    }
    totalBytes += size;
    if (totalBytes > ANTIGRAVITY_MAX_MEDIA_TOTAL_BYTES) {
      return {
        error: `Total media attachments size exceeds the ${Math.round(ANTIGRAVITY_MAX_MEDIA_TOTAL_BYTES / (1024 * 1024))} MB limit.`,
      };
    }
    summaries.push({
      name: sanitizeMediaAttachmentName(att.name, mimeType, i),
      mimeType,
      size,
    });
  }
  return { summaries };
}
