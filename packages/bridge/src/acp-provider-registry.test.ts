import { describe, expect, it, vi } from "vitest";
import {
  acpProvider,
  applyAcpSettings,
  isAcpProcess,
  isAcpProvider,
} from "./acp-provider-registry.js";
import { CopilotProcess } from "./copilot-process.js";
import { isWorkerProvider } from "./bots/protocol.js";
import { isProvider, PROVIDERS } from "./providers.js";
import { AntigravityProcess } from "./antigravity-process.js";

describe("ACP provider registry", () => {
  it("registers every optional wire ID while keeping worker support opt-in", () => {
    for (const provider of PROVIDERS) {
      expect(isProvider(provider)).toBe(true);
      expect(isAcpProvider(provider)).toBe(provider !== "claude" && provider !== "codex");
    }
    expect(PROVIDERS.filter(isWorkerProvider).sort()).toEqual(["antigravity", "claude", "codex", "copilot"]);
    expect(isWorkerProvider("constructor")).toBe(false);
  });

  it("recognizes only registered optional providers and their processes", () => {
    expect(isAcpProvider("antigravity")).toBe(true);
    expect(isAcpProvider("claude")).toBe(false);
    expect(isAcpProvider("codex")).toBe(false);
    expect(isAcpProvider(undefined)).toBe(false);
    expect(isAcpProvider("constructor")).toBe(false);
    const process = new (acpProvider("antigravity").Process)();
    expect(process).toBeInstanceOf(AntigravityProcess);
    expect(isAcpProcess(process)).toBe(true);
    expect(isAcpProcess({ settings: {}, setModel() {} })).toBe(false);
    expect(new (acpProvider("copilot").Process)()).toBeInstanceOf(CopilotProcess);
  });

  it("waits for the model switch before selecting a dependent level", async () => {
    const process = new AntigravityProcess();
    const order: string[] = [];
    vi.spyOn(process, "setModel").mockImplementation(async (model) => {
      await Promise.resolve();
      order.push(model);
    });
    vi.spyOn(process, "setThoughtLevel").mockImplementation(async (level) => {
      order.push(level);
    });
    await applyAcpSettings(process, { model: " family ", thoughtLevel: " high " });
    expect(order).toEqual(["family", "high"]);
  });

  it("leaves the old model's level alone if the model switch fails", async () => {
    const process = new AntigravityProcess();
    vi.spyOn(process, "setModel").mockRejectedValue(new Error("unknown model"));
    const level = vi.spyOn(process, "setThoughtLevel");
    await expect(applyAcpSettings(process, {
      model: "unknown", thoughtLevel: "high",
    })).rejects.toThrow("unknown model");
    expect(level).not.toHaveBeenCalled();
  });
});
