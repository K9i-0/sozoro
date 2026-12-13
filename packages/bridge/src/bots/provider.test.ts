import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, expect, it, vi } from "vitest";
import { AntigravityProcess } from "../antigravity-process.js";
import type { BotRecord } from "./protocol.js";
import { ProviderAgent } from "./provider.js";

const cleanups: (() => void)[] = [];
afterEach(() => {
  cleanups.splice(0).forEach(cleanup => cleanup());
  vi.restoreAllMocks();
});

function fixture(overrides: Partial<BotRecord>) {
  const folder = mkdtempSync(join(tmpdir(), "bot-model-"));
  const bot: BotRecord = {
    provider: "antigravity", id: "bot", name: "Bot", version: 2, role: "", memory: "", projectIds: [],
    model: "flash", conversationId: "original", messages: [], watches: [], schedules: [], updatedAt: 0, ...overrides,
  };
  const ready = vi.fn();
  const agent = new ProviderAgent({ bot, folder, ready, limited: vi.fn() });
  const proto = AntigravityProcess.prototype;
  const start = vi.spyOn(proto, "start").mockImplementation(() => {});
  vi.spyOn(proto, "waitUntilReady").mockResolvedValue(undefined);
  vi.spyOn(proto, "sessionId", "get").mockReturnValue("original");
  vi.spyOn(proto, "isWaitingForInput", "get").mockReturnValue(true);
  vi.spyOn(proto, "settings", "get").mockReturnValue({
    baseModel: "flash", model: "flash-low", thoughtLevel: "low", thoughtLevels: ["low", "high"],
    models: [], modelOptions: [], permissionModes: [], authMode: "login",
  });
  const input = vi.spyOn(proto, "sendInput").mockImplementation(function (this: AntigravityProcess) {
    this.emit("message", { type: "result", subtype: "success", result: "ok" });
    return true;
  });
  cleanups.push(() => { agent.stop(); rmSync(folder, { recursive: true, force: true }); });
  return { start, input, ready, run: () => agent.run("test", { definitions: [], call: vi.fn() }) };
}

it("applies an explicit ACP thought level to the selected family", async () => {
  const { start, run } = fixture({ effort: "low" });
  await expect(run()).resolves.toBe("ok");
  expect(start.mock.calls[0][1]).toMatchObject({ model: "flash", thoughtLevel: "low", sessionId: "original" });
});

it("does not prompt a different ACP model when the requested family is unavailable", async () => {
  const { input, run } = fixture({ model: "missing" });
  await expect(run()).rejects.toThrow("agent_failed");
  expect(input).not.toHaveBeenCalled();
});

it("resumes a full model ID saved before the picker", async () => {
  await expect(fixture({ model: "flash-low" }).run()).resolves.toBe("ok");
});

it("does not send a prompt when ACP silently retained another effort", async () => {
  const { input, run, ready } = fixture({ effort: "high" });
  await expect(run()).rejects.toThrow("unsupported_effort");
  expect(ready).not.toHaveBeenCalled();
  expect(input).not.toHaveBeenCalled();
});

it("probes a fresh default without prompting and resumes the same ACP conversation", async () => {
  const { start, input, ready, run } = fixture({ restoreModelDefaults: true });
  await expect(run()).resolves.toBe("ok");
  expect(start.mock.calls[0][1]).toEqual({ model: "flash", permissionMode: "default" });
  expect(start.mock.calls[1][1]).toMatchObject({ sessionId: "original", model: "flash-low" });
  expect(ready).toHaveBeenCalledExactlyOnceWith("original");
  expect(input).toHaveBeenCalledOnce();
});
