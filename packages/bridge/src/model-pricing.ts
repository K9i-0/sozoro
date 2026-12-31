/**
 * List prices of the providers' APIs, for an estimate of what a conversation
 * would cost there. Only for agents that do not report an amount themselves:
 * Claude and Copilot do. See docs/model-pricing.md for sources and updates.
 *
 * A model that is not listed has no estimate. Do not guess from a similar name.
 */

/** USD per 1M tokens. */
interface Rates {
  input: number;
  cachedInput: number;
  /** Where writing to the cache costs more than plain input. */
  cacheWrite?: number;
  /** Includes reasoning. */
  output: number;
}

interface ModelPrice extends Rates {
  /** Applies to a whole request whose input, cached or not, is larger than this. */
  long?: Rates & { above: number };
  /** Price of the fast service tier relative to the standard one. */
  fast?: number;
}

/** Tokens of one model request, or of several where no price depends on the size. */
export interface PricedTokens {
  /** Neither read from nor written to the cache. */
  input: number;
  cachedInput: number;
  cacheWrite: number;
  /** Includes reasoning. */
  output: number;
}

const OPENAI_LONG_CONTEXT = 272_000;

/** OpenAI: long requests cost 2x for input and 1.5x for output, Fast 2x. */
function openAi(input: number, cachedInput: number, cacheWrite: number, output: number): ModelPrice {
  return {
    input, cachedInput, cacheWrite, output,
    long: {
      above: OPENAI_LONG_CONTEXT,
      input: input * 2,
      cachedInput: cachedInput * 2,
      cacheWrite: cacheWrite * 2,
      output: output * 1.5,
    },
    fast: 2,
  };
}

/** Checked on 2026-12-31. */
const PRICES: Readonly<Record<string, ModelPrice>> = {
  // https://developers.openai.com/api/docs/pricing (cache write: 30 minutes)
  "gpt-6.3-astra": openAi(8, 0.4, 10, 40),
  "gpt-6.2-astra": openAi(8, 0.4, 10, 40),
  "gpt-6.2-sol": openAi(2, 0.1, 2.5, 10),
  "gpt-6.1-terra": openAi(1, 0.05, 1.25, 5),
  "gpt-6.1-sol": openAi(2, 0.1, 2.5, 10),
  "gpt-6-astra": openAi(10, 1, 12.5, 50),
  "gpt-6-sol": openAi(2, 0.2, 2.5, 10),
  "gpt-6-luna": openAi(0.1, 0.01, 0.125, 0.5),
  "gpt-5.6-sol": openAi(5, 0.5, 6.25, 30),
  "gpt-5.6-terra": openAi(2, 0.2, 2.5, 12),
  "gpt-5.6-luna": openAi(0.2, 0.02, 0.25, 1.2),

  // https://ai.google.dev/gemini-api/docs/pricing
  "gemini-4-carbon": { input: 4, cachedInput: 0.2, output: 20 },
  "gemini-4-neon": { input: 3, cachedInput: 0.15, output: 15 },
  "gemini-helium": { input: 1.5, cachedInput: 0.075, output: 7.5 },
  "gemini-4-hydrogen": { input: 1.5, cachedInput: 0.075, output: 7.5 },
  // From 2027-01-01; half of it before.
  "gemini-3.8-flash": { input: 1.5, cachedInput: 0.15, output: 7.5 },

  // https://platform.claude.com/docs/en/about-claude/pricing (in Antigravity;
  // cache write: 5 minutes)
  "claude-opus-5-5": { input: 4, cachedInput: 0.2, cacheWrite: 5, output: 20 },
  "claude-sonnet-5-5": { input: 2, cachedInput: 0.1, cacheWrite: 2.5, output: 10 },
};

/** Antigravity's model ids end in the thinking level, which has no price of its own. */
const THINKING_LEVEL = /-(?:minimal|low|medium|high|xhigh|max)$/;

function priceOf(model: string): ModelPrice | undefined {
  for (const id of [model, model.replace(THINKING_LEVEL, "")]) {
    if (Object.hasOwn(PRICES, id)) return PRICES[id];
  }
  return undefined;
}

/** In USD, or undefined when the price of the model is not known. */
export function estimateCostUsd(
  model: string,
  tokens: PricedTokens,
  options: {
    fast?: boolean;
    /** The tokens of several requests: whether one was long is not known. */
    aggregate?: boolean;
  } = {},
): number | undefined {
  const price = priceOf(model);
  if (!price || (options.fast && price.fast === undefined)) return undefined;
  const allInput = tokens.input + tokens.cachedInput + tokens.cacheWrite;
  const long = !options.aggregate && price.long && allInput > price.long.above;
  const rates = long ? price.long! : price;
  const usd =
    (tokens.input * rates.input +
      tokens.cachedInput * rates.cachedInput +
      tokens.cacheWrite * (rates.cacheWrite ?? rates.input) +
      tokens.output * rates.output) / 1_000_000;
  return options.fast ? usd * price.fast! : usd;
}
