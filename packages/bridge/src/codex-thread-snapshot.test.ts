import { describe, expect, it, vi } from "vitest";
import type { CodexThreadSummary } from "./codex-process.js";
import { CodexThreadSnapshot, type CodexThreadLoader } from "./codex-thread-snapshot.js";

function thread(id: string, updatedAt: number): CodexThreadSummary {
  return {
    id,
    preview: `preview ${id}`,
    createdAt: updatedAt,
    updatedAt,
    cwd: "/repo",
    agentNickname: null,
    agentRole: null,
    gitBranch: null,
    name: null,
  };
}

function pagedLoader(pages: CodexThreadSummary[][]): CodexThreadLoader {
  return async (onPage) => {
    for (let i = 0; i < pages.length; i++) {
      onPage({ data: pages[i], nextCursor: i + 1 < pages.length ? `c${i}` : null });
    }
  };
}

describe("CodexThreadSnapshot", () => {
  it("collects every page sorted newest first", async () => {
    const snapshot = new CodexThreadSnapshot(
      pagedLoader([[thread("b", 2), thread("c", 3)], [thread("a", 1)]]),
    );
    expect(snapshot.isReady).toBe(false);
    const threads = await snapshot.get();
    expect(threads.map((t) => t.id)).toEqual(["c", "b", "a"]);
    expect(snapshot.isReady).toBe(true);
  });

  it("keeps the newest entry of a thread listed twice", async () => {
    const snapshot = new CodexThreadSnapshot(
      pagedLoader([[thread("a", 3), thread("b", 2)], [thread("a", 1)]]),
    );
    const threads = await snapshot.get();
    expect(threads.map((t) => [t.id, t.updatedAt])).toEqual([
      ["a", 3],
      ["b", 2],
    ]);
  });

  it("shares one load between concurrent callers", async () => {
    const loader = vi.fn(pagedLoader([[thread("a", 1)]]));
    const snapshot = new CodexThreadSnapshot(loader);
    snapshot.warm();
    await Promise.all([snapshot.get(), snapshot.get(), snapshot.get()]);
    expect(loader).toHaveBeenCalledTimes(1);
  });

  it("serves the stale snapshot while refreshing in the background", async () => {
    let now = 0;
    let generation = 0;
    const loader = vi.fn<CodexThreadLoader>(async (onPage) => {
      generation += 1;
      onPage({ data: [thread(`g${generation}`, generation)], nextCursor: null });
    });
    const snapshot = new CodexThreadSnapshot(loader, {
      ttlMs: 1000,
      now: () => now,
    });
    expect((await snapshot.get()).map((t) => t.id)).toEqual(["g1"]);

    now = 500;
    expect((await snapshot.get()).map((t) => t.id)).toEqual(["g1"]);
    expect(loader).toHaveBeenCalledTimes(1);

    now = 2000;
    // Stale: answered from the old copy, refreshed behind it.
    expect((await snapshot.get()).map((t) => t.id)).toEqual(["g1"]);
    await vi.waitFor(() => expect(loader).toHaveBeenCalledTimes(2));
    await vi.waitFor(async () =>
      expect((await snapshot.get()).map((t) => t.id)).toEqual(["g2"]),
    );
  });

  it("answers empty during the failure backoff, then retries", async () => {
    let now = 0;
    let fail = true;
    const loader = vi.fn<CodexThreadLoader>(async (onPage) => {
      if (fail) throw new Error("app-server down");
      onPage({ data: [thread("a", 1)], nextCursor: null });
    });
    const snapshot = new CodexThreadSnapshot(loader, {
      failureBackoffMs: 1000,
      now: () => now,
    });
    expect(await snapshot.get()).toEqual([]);
    fail = false;
    now = 500;
    snapshot.warm();
    expect(await snapshot.get()).toEqual([]);
    expect(loader).toHaveBeenCalledTimes(1);

    now = 1500;
    expect((await snapshot.get()).map((t) => t.id)).toEqual(["a"]);
    expect(loader).toHaveBeenCalledTimes(2);
  });
});

describe("Codex thread recency", () => {
  it("keeps resumed threads in place and promotes new prompts before the full refresh", async () => {
    let now = 100_000;
    let recencyAt = 10;
    const loader = vi.fn<CodexThreadLoader>(async (onPage) => {
      onPage({ data: [{ ...thread("a", 90), recencyAt }, thread("b", 50)], nextCursor: null });
    });
    const snapshot = new CodexThreadSnapshot(loader, { now: () => now });
    expect((await snapshot.get()).map(t => t.id)).toEqual(["b", "a"]);
    const iso = (seconds: number) => new Date(seconds * 1000).toISOString();
    const entries = [{ sessionId: "a", modified: iso(101) }, { sessionId: "b", modified: iso(50) }];
    now = 102_000;
    await snapshot.applyRecency(entries);
    expect(entries.map(e => e.modified)).toEqual([iso(10), iso(50)]);
    expect(loader.mock.calls[1][1]).toBe(100_000);
    entries[0].modified = iso(101);
    await snapshot.applyRecency(entries);
    expect(loader).toHaveBeenCalledTimes(2);
    entries[0].modified = iso(103);
    recencyAt = 103;
    now = 104_000;
    await snapshot.applyRecency(entries);
    expect(entries[0].modified).toBe(iso(103));
  });
});

it("uses recent updates before the full snapshot and drops stale recency on null", async () => {
  let now = 100_000;
  const snapshot = new CodexThreadSnapshot(async (onPage) => {
    const latest = thread("a", 99);
    onPage({
      data: [now === 100_000 ? { ...latest, recencyAt: 5 } : latest,
        { ...thread("a", 10), recencyAt: 2 }],
      nextCursor: null,
    });
  }, { now: () => now });
  const entry = { sessionId: "a", modified: new Date(99_000).toISOString() };
  await snapshot.applyRecency([entry]);
  expect(entry.modified).toBe(new Date(5_000).toISOString());
  now = 102_000;
  entry.modified = new Date(101_000).toISOString();
  await snapshot.applyRecency([entry]);
  expect(entry.modified).toBe(new Date(101_000).toISOString());
});
