import { mkdtemp, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { TokenUsageStore, tokenUsageFileForPort } from "./token-usage-store.js";

const used = (inputTokens: number, usd?: number, model?: string) => ({
  model, inputTokens, cachedInputTokens: 10, outputTokens: 1, usd,
});

describe("TokenUsageStore", () => {
  let dir: string;
  let file: string;
  let now: Date;
  const open = () => new TokenUsageStore(file, () => now);

  beforeEach(async () => {
    dir = await mkdtemp(join(tmpdir(), "token-usage-"));
    file = join(dir, "sub", "usage.json");
    now = new Date(2026, 11, 31, 23, 59);
  });
  afterEach(() => rm(dir, { recursive: true, force: true }));

  it("adds up by local day and provider, and keeps it across restarts", async () => {
    const store = open();
    await Promise.all([
      store.add("codex", used(100, 0.5)),
      store.add("codex", used(100, 0.25)),
      store.add("claude", used(5, 1)),
    ]);
    now = new Date(2027, 0, 1, 0, 1);
    await store.add("codex", used(7, 0.1));
    const expected = {
      today: "2027-01-01",
      days: [
        {
          date: "2026-12-31",
          providers: {
            codex: { inputTokens: 200, cachedInputTokens: 20, outputTokens: 2, usd: 0.75 },
            claude: { inputTokens: 5, cachedInputTokens: 10, outputTokens: 1, usd: 1 },
          },
        },
        {
          date: "2027-01-01",
          providers: { codex: { inputTokens: 7, cachedInputTokens: 10, outputTokens: 1, usd: 0.1 } },
        },
      ],
    };
    expect(await store.recent(31)).toEqual(expected);
    expect(await open().recent(31)).toEqual(expected);
    expect((await open().recent(1)).days.map((day) => day.date)).toEqual(["2027-01-01"]);
    expect(await readdir(join(dir, "sub"))).toEqual(["usage.json"]);
  });

  it("marks a day with tokens of unknown price, and leaves out empty records", async () => {
    const store = open();
    await store.add("codex", used(1, 0.5));
    await store.add("codex", used(1));
    await store.add("claude", { inputTokens: 0, cachedInputTokens: 0, outputTokens: 0 });
    const [day] = (await store.recent(1)).days;
    expect(day.providers).toEqual({ codex: expect.objectContaining({ usd: 0.5, unpriced: true }) });
  });

  it("keeps the models of a provider apart, and what has none in the total only", async () => {
    await open().add("codex", used(1, 0.5));
    await open().add("codex", used(2, 0.25, "sol"));
    await open().add("codex", used(4, 0.25, "sol"));
    await open().add("codex", used(8, undefined, "luna"));
    await open().add("codex", used(16, 1));
    const { model: _, ...both } = used(7, 0.5);
    await open().add("claude", { ...both, models: [used(3, 0.25, "opus"), used(4, 0.125, "haiku")] });
    const [day] = (await open().recent(1)).days;
    expect(day.providers).toEqual({
      codex: {
        inputTokens: 31, cachedInputTokens: 50, outputTokens: 5, usd: 2, unpriced: true,
        models: {
          sol: { inputTokens: 6, cachedInputTokens: 20, outputTokens: 2, usd: 0.5 },
          luna: { inputTokens: 8, cachedInputTokens: 10, outputTokens: 1, usd: 0, unpriced: true },
        },
      },
      claude: {
        inputTokens: 7, cachedInputTokens: 10, outputTokens: 1, usd: 0.5,
        models: {
          opus: { inputTokens: 3, cachedInputTokens: 10, outputTokens: 1, usd: 0.25 },
          haiku: { inputTokens: 4, cachedInputTokens: 10, outputTokens: 1, usd: 0.125 },
        },
      },
    });
  });

  it("adds the past once, up to when it started to record", async () => {
    const started = now;
    const past = vi.fn(async (_before: Date, onUsed: (p: string, at: Date, r: ReturnType<typeof used>) => void) => {
      onUsed("codex", new Date(2026, 11, 30), used(50, 1));
      onUsed("codex", started, used(3, 1));
    });
    await open().add("codex", used(1, 1));
    // The first import failed; the Bridge starts again later.
    await expect(open().importPast(() => Promise.reject(new Error("stopped")))).rejects.toThrow();
    now = new Date(2027, 0, 1);
    await open().importPast(past);
    await open().importPast(past);
    expect(past).toHaveBeenCalledExactlyOnceWith(started, expect.any(Function));
    expect((await open().recent(31)).days.map((day) => [day.date, day.providers.codex.inputTokens]))
      .toEqual([["2026-12-30", 50], ["2026-12-31", 4]]);
  });

  it("puts a file it cannot read aside instead of replacing it", async () => {
    file = join(dir, "usage.json");
    await writeFile(file, "{ broken");
    await open().add("codex", used(1, 1));
    expect(await readFile(`${file}.broken`, "utf-8")).toBe("{ broken");
    expect((await open().recent(1)).days).toHaveLength(1);
  });

  it("does not share the file between Bridges on different ports", () => {
    expect(tokenUsageFileForPort(8765)).toMatch(/token-usage\.json$/);
    expect(tokenUsageFileForPort(8766)).toMatch(/token-usage-8766\.json$/);
  });
});
