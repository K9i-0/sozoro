/** Reset timestamps are milliseconds inside Bridge, seconds in provider events. */
export function futureResetAt(value: unknown): number | undefined {
  const timestamp = typeof value === "number"
    ? (value < 1e12 ? value * 1000 : value)
    : typeof value === "string" ? Date.parse(value) : NaN;
  return Number.isFinite(timestamp) && timestamp > Date.now() ? timestamp : undefined;
}

/** Undefined means confirmed available; zero means limited with an unknown reset. */
function exhaustedWindowReset(
  windows: Array<{ used: unknown; reset: unknown }>,
): number | undefined {
  if (windows.length === 0) throw new Error("Usage windows are unavailable");
  let latest: number | undefined;
  let unknownReset = false;
  for (const window of windows) {
    if (typeof window.used !== "number" || !Number.isFinite(window.used)) {
      throw new Error("Invalid usage window");
    }
    if (window.used < 100) continue;
    const reset = futureResetAt(window.reset);
    if (reset === undefined) unknownReset = true;
    else latest = Math.max(latest ?? 0, reset);
  }
  // A stale full window is not proof that usage has reset. Read again later.
  return unknownReset ? 0 : latest;
}

/** Only exhausted windows block input; the longer window wins if both are full. */
export function codexUsageResetAt(response: {
  rateLimits?: { primary?: unknown; secondary?: unknown };
  rateLimitsByLimitId?: Record<string, { primary?: unknown; secondary?: unknown }> | null;
}): number | undefined {
  const limits = response.rateLimitsByLimitId?.codex ?? response.rateLimits;
  return exhaustedWindowReset([limits?.primary, limits?.secondary].flatMap((value) => {
    if (!value || typeof value !== "object") return [];
    const window = value as { usedPercent?: unknown; resetsAt?: unknown };
    return [{ used: window.usedPercent, reset: window.resetsAt }];
  }));
}

/**
 * A Claude `rate_limit_event` blocks input only when nothing pays for the
 * request. Claude Code keeps `status: "rejected"` while extra usage (overage)
 * serves the turn and flags that with `isUsingOverage` / `overageInUse`; its
 * own "blocked" check is the same predicate.
 */
export function isHardClaudeUsageRejection(info: {
  status?: unknown;
  isUsingOverage?: unknown;
  overageInUse?: unknown;
}): boolean {
  return info.status === "rejected"
    && info.isUsingOverage !== true
    && info.overageInUse !== true;
}

/** Used only after a confirmed rejection, never to infer rejection from a warning. */
export function claudeUsageResetAt(response: unknown, model?: string): number | undefined {
  const limits = (response as { rate_limits?: Record<string, unknown> } | null)?.rate_limits;
  // Extra usage carries sends past a full plan window; is_enabled is false
  // while it cannot cover them.
  const extraUsage = limits?.extra_usage as { is_enabled?: unknown } | null | undefined;
  if (extraUsage?.is_enabled === true) return undefined;
  const keys = ["five_hour", "seven_day"];
  if (model?.includes("opus")) keys.push("seven_day_opus");
  if (model?.includes("sonnet")) keys.push("seven_day_sonnet");
  const windows: Array<{ used: unknown; reset: unknown }> = keys.flatMap((key) => {
    const value = limits?.[key];
    if (!value || typeof value !== "object") return [];
    const window = value as { utilization?: unknown; resets_at?: unknown };
    return [{ used: window.utilization, reset: window.resets_at }];
  });
  // Per-model weekly windows now live only in model_scoped (the legacy
  // seven_day_opus / seven_day_sonnet keys are null on current accounts).
  const modelName = model?.toLowerCase();
  const scoped = Array.isArray(limits?.model_scoped) ? limits.model_scoped : [];
  for (const row of scoped) {
    if (!row || typeof row !== "object") continue;
    const entry = row as { display_name?: unknown; utilization?: unknown; resets_at?: unknown };
    const label = typeof entry.display_name === "string" ? entry.display_name.toLowerCase() : "";
    if (modelName && label && !modelName.includes(label)) continue;
    windows.push({ used: entry.utilization, reset: entry.resets_at });
  }
  // The usage response types utilization as number | null; a window without a
  // reading says nothing about exhaustion.
  return exhaustedWindowReset(windows.filter((window) => window.used !== null));
}

/** `agy` cuts the remaining time to whole seconds; do not send just too early. */
const ANTIGRAVITY_RESET_MARGIN_MS = 5_000;
const DURATION_UNIT_MS: Record<string, number> = {
  d: 86_400_000,
  h: 3_600_000,
  m: 60_000,
  s: 1_000,
};

export interface AntigravityQuotaNotice {
  message: string;
  /** Omitted when the notice does not say when the quota resets. */
  retryAt?: number;
}

/**
 * ACP has no structured quota error: `agy` ends the turn with a normal
 * `end_turn` after one message chunk that holds nothing but the notice, e.g.
 * "\n⚠ Individual quota reached. … Resets in 1h23m48s.\n". Pass whole chunks,
 * so that a reply quoting the notice is not taken for one.
 */
export function parseAntigravityQuotaNotice(
  chunk: string,
): AntigravityQuotaNotice | undefined {
  const message = /^⚠\uFE0F?[ \t]+(\S.*)$/u.exec(chunk.trim())?.[1];
  if (!message || !/\b(?:quota|usage limit) reached\b/i.test(message)) return undefined;
  const duration = /\bResets in ((?:\d+[dhms])+)\.?$/i.exec(message)?.[1];
  let ms = 0;
  for (const [, amount, unit] of duration?.matchAll(/(\d+)([dhms])/gi) ?? []) {
    ms += Number(amount) * DURATION_UNIT_MS[unit.toLowerCase()];
  }
  return {
    message,
    ...(duration ? { retryAt: Date.now() + ms + ANTIGRAVITY_RESET_MARGIN_MS } : {}),
  };
}

/** Gemini models share one plan quota, Claude and GPT models another. */
export function antigravityQuotaGroup(model: string | undefined): "gemini" | "third_party" {
  return model && /^(?:claude|gpt)\b/i.test(model) ? "third_party" : "gemini";
}
