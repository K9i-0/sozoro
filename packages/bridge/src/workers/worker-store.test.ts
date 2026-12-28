import { mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { BotStore } from "../bots/store.js";
import { WorkerStore, workersFile } from "./worker-store.js";

let dir: string;
let file: string;
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "sozoro-workers-"));
  file = join(dir, "sub", "workers.json");
});
afterEach(() => {
  vi.restoreAllMocks();
  rmSync(dir, { recursive: true, force: true });
});

const record = {
  provider: "claude" as const,
  conversationId: "c1",
  name: "App worker1",
  createdAt: 1,
  parent: { provider: "codex" as const, conversationId: "p1", name: "App" },
};
const settings = { model: "", effort: "", permissionMode: "" as const };

it("keeps the file apart from the production one", () => {
  expect(workersFile({ SOZORO_WORKERS_FILE: "/t/w.json", SOZORO_BOTS_DIR: "/t/bots" })).toBe("/t/w.json");
  expect(workersFile({ SOZORO_BOTS_DIR: "/t/bots" })).toBe("/t/bots/workers.json");
  expect(workersFile({})).toMatch(/\.ccpocket\/workers\.json$/);
});

it("remembers workers and settings across restarts in a private file", () => {
  const store = new WorkerStore(file);
  store.record(record);
  store.saveDefaults({ version: 0, codex: settings, antigravity: settings, autoCloseWorkers: false });
  expect(statSync(file).mode & 0o777).toBe(0o600);
  const again = new WorkerStore(file);
  expect(again.worker("claude", "c1")).toEqual(record);
  expect(again.worker("codex", "c1")).toBeUndefined();
  expect(again.defaults).toMatchObject({ version: 1, autoCloseWorkers: false, claude: settings });
  expect(() => again.saveDefaults({ version: 0, codex: settings, antigravity: settings })).toThrow("version_conflict");
  // An older app does not send the newer fields.
  again.saveDefaults({ version: 1, codex: settings, antigravity: settings });
  expect(again.defaults.autoCloseWorkers).toBe(false);
  again.move("claude", "c1", "c2");
  expect(new WorkerStore(file).worker("claude", "c2")?.parent).toEqual(record.parent);
});

it("does not replace a file it cannot read", () => {
  vi.spyOn(console, "error").mockImplementation(() => {});
  const damaged = join(dir, "workers.json");
  writeFileSync(damaged, "{");
  const store = new WorkerStore(damaged);
  expect(store.available).toBe(false);
  expect(() => store.record(record)).toThrow("invalid_store");
  expect(readFileSync(damaged, "utf8")).toBe("{");
});

it("takes the settings an older Bridge saved later, and hands its own down otherwise", () => {
  const bots = new BotStore(join(dir, "bots"));
  const codex = { model: "gpt", effort: "high", permissionMode: "default" as const };
  bots.saveWorkerDefaults({ version: 0, codex, antigravity: settings });
  const store = new WorkerStore(file);
  store.adoptBotDefaults(bots);
  expect(store.defaults).toMatchObject({ version: 1, codex, autoCloseWorkers: true });

  store.saveDefaults({ ...store.defaults, codex: settings, claude: { ...settings, model: "opus" } });
  store.adoptBotDefaults(bots);
  expect(bots.workerDefaults).toEqual({ version: 2, codex: settings, antigravity: settings });
  // An older Bridge can still read what is saved for it.
  bots.save();
  expect(new BotStore(join(dir, "bots")).available).toBe(true);
});

it("keeps Copilot where an older Bridge does not look", () => {
  const store = new WorkerStore(file);
  const ofCopilot = { ...record, provider: "copilot" as const };
  const byCopilot = { ...record, conversationId: "c2", parent: { provider: "copilot" as const, conversationId: "p2" } };
  store.record(record);
  store.record(ofCopilot);
  store.record(byCopilot);
  const copilot = { ...settings, model: "gpt", permissionMode: "default" as const };
  store.saveDefaults({ ...store.defaults, copilot });

  const saved = JSON.parse(readFileSync(file, "utf8"));
  expect(saved.workerDefaults).not.toHaveProperty("copilot");
  expect(saved.workers).toEqual([record]);
  const again = new WorkerStore(file);
  expect(again.defaults).toEqual(store.defaults);
  expect(again.worker("copilot", "c1")).toEqual(ofCopilot);
  expect(again.worker("claude", "c2")).toEqual(byCopilot);

  // As that Bridge writes the file back.
  delete saved.copilot;
  writeFileSync(file, JSON.stringify(saved));
  const older = new WorkerStore(file);
  expect(older.available).toBe(true);
  expect(older.defaults).toMatchObject({ version: 1, copilot: settings });
  // An app without Copilot workers leaves their settings out.
  again.saveDefaults({ version: 1, codex: settings, antigravity: settings, claude: settings });
  expect(again.defaults.copilot).toEqual(copilot);
});
