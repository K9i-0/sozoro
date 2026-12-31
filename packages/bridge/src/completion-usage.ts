import type { SharedStateValue } from "./shared-state-store.js";

/**
 * How often a composer completion is chosen (docs/completion-ranking.md).
 * Stored in the shared state as `completion_use/<kind>:<name>`.
 */
export const COMPLETION_KINDS = ["command", "app", "plugin"] as const;
export type CompletionKind = (typeof COMPLETION_KINDS)[number];

export const COMPLETION_NAME_MAX_LENGTH = 256;

/** The app decays with the same half-life (`completion_usage_store.dart`). */
export const COMPLETION_HALF_LIFE_MS = 30 * 24 * 60 * 60 * 1000;

export function completionUseKey(kind: CompletionKind, name: string): string {
  return `completion_use/${kind}:${name}`;
}

/** [previous] decayed to [now], plus one use. A malformed value counts as none. */
export function addCompletionUse(
  previous: SharedStateValue | null,
  now: number,
): { score: number; usedAt: number } {
  if (
    previous === null ||
    typeof previous !== "object" ||
    Array.isArray(previous) ||
    typeof previous.score !== "number" ||
    typeof previous.usedAt !== "number"
  ) {
    return { score: 1, usedAt: now };
  }
  const age = Math.max(0, now - previous.usedAt);
  return {
    score: previous.score * 0.5 ** (age / COMPLETION_HALF_LIFE_MS) + 1,
    usedAt: now,
  };
}
