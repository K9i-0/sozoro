import { estimateCostUsd } from "./model-pricing.js";
import type { SessionCost, SessionUsage } from "./parser.js";
import type { TokenUsageRecord } from "./token-usage-store.js";

interface Tokens {
  /** Codex counts cached input in it. */
  input: number;
  cachedInput: number;
  cacheWrite: number;
  /** Includes reasoning. */
  output: number;
  reasoning: number;
}

const NONE: Tokens = { input: 0, cachedInput: 0, cacheWrite: 0, output: 0, reasoning: 0 };
const KEYS = Object.keys(NONE) as Array<keyof Tokens>;

function breakdown(value: unknown): (Tokens & { all: number }) | undefined {
  if (typeof value !== "object" || value === null) return undefined;
  const raw = value as Record<string, unknown>;
  const count = (key: string) => {
    const n = raw[key];
    return typeof n === "number" && Number.isFinite(n) && n > 0 ? n : 0;
  };
  return {
    input: count("inputTokens"),
    cachedInput: count("cachedInputTokens"),
    cacheWrite: count("cacheWriteInputTokens"),
    output: count("outputTokens"),
    reasoning: count("reasoningOutputTokens"),
    all: count("totalTokens"),
  };
}

/**
 * Follows `thread/tokenUsage/updated`: Codex sends the totals of the thread
 * after every model request, and once when a thread is resumed. It reports no
 * amount of money, so that is estimated from the list prices of the API.
 */
export class CodexUsageTracker {
  private total: Tokens = NONE;
  private turn: Tokens | undefined;
  private contextUsage: SessionUsage["contextUsage"];
  /** Undefined once something could not be priced: a sum would be too low. */
  private usd: number | undefined = 0;

  /** `resumed`: the first totals contain earlier turns, which `onUsed` does not get. */
  constructor(
    private resumed: boolean,
    private readonly onUsed?: (record: TokenUsageRecord) => void,
  ) {}

  update(params: unknown, model: string | undefined, fast: boolean): SessionUsage | undefined {
    const usage = (params as { tokenUsage?: Record<string, unknown> } | undefined)?.tokenUsage;
    const total = breakdown(usage?.total);
    if (!usage || !total) return undefined;

    const before = this.total;
    this.total = total;
    // Repeated totals add nothing, and a thread that was rolled back has less.
    const added = { ...NONE };
    for (const key of KEYS) added[key] = Math.max(0, total[key] - before[key]);
    // Several requests at once say nothing about the size of each.
    const aggregate = this.resumed;
    if (!aggregate) {
      const turn = { ...(this.turn ?? NONE) };
      for (const key of KEYS) turn[key] += added[key];
      this.turn = turn;
    }
    this.resumed = false;
    if (added.input > 0 || added.output > 0) {
      const cost = model === undefined ? undefined : estimateCostUsd(
        model,
        {
          input: Math.max(0, added.input - added.cachedInput - added.cacheWrite),
          cachedInput: added.cachedInput,
          cacheWrite: added.cacheWrite,
          output: added.output,
        },
        // The speed of earlier turns is not known.
        { aggregate, fast: fast && !aggregate },
      );
      this.usd = cost === undefined || this.usd === undefined ? undefined : this.usd + cost;
      if (!aggregate) {
        this.onUsed?.({
          model,
          inputTokens: Math.max(0, added.input - added.cachedInput),
          cachedInputTokens: added.cachedInput,
          outputTokens: added.output,
          usd: cost,
        });
      }
    }

    const used = breakdown(usage.last)?.all ?? 0;
    const size = usage.modelContextWindow;
    if (used > 0 && typeof size === "number" && size > 0) this.contextUsage = { used, size };

    const cost: SessionCost | undefined =
      this.usd ? { usd: this.usd, estimated: true } : undefined;
    return {
      ...(this.contextUsage ? { contextUsage: this.contextUsage } : {}),
      ...(cost ? { cost } : {}),
    };
  }

  startTurn(): void {
    this.turn = undefined;
  }

  /** For the result of a turn. Clients add cached input to the input. */
  takeTurn(): {
    inputTokens?: number;
    cachedInputTokens?: number;
    outputTokens?: number;
    thoughtTokens?: number;
  } {
    const turn = this.turn;
    this.turn = undefined;
    if (!turn) return {};
    return {
      inputTokens: Math.max(0, turn.input - turn.cachedInput),
      cachedInputTokens: turn.cachedInput,
      outputTokens: turn.output,
      ...(turn.reasoning > 0 ? { thoughtTokens: turn.reasoning } : {}),
    };
  }
}
