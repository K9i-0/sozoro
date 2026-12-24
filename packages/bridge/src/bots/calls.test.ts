import { EventEmitter } from "node:events";
import { describe, expect, it, vi } from "vitest";
import type { WebSocket } from "ws";
import type { CodexProcess } from "../codex-process.js";
import { BotCall, callContext } from "./calls.js";
import type { BotOperation, BotRecord, BotTarget } from "./protocol.js";

async function fixture(selected = ["one"]) {
  const targets = ["one", "two", "three"].map((id): BotTarget => ({
    sessionId: id, name: "Same name", projectId: "p", projectName: "P",
    conversationId: id + "-permanent", status: "running", lastMessage: "private-" + id,
    owned: false, provider: id === "three" ? "claude" : "codex", canSend: false, checkedAt: 1,
  }));
  const bot = { id: "assistant", name: "Ada", provider: "codex", model: "gpt-dynamic", effort: "low", role: "", memory: "" } as BotRecord;
  const process = Object.assign(new EventEmitter(), {
    start: vi.fn(), stop: vi.fn(), waitUntilReady: async () => {},
    realtime: vi.fn(async (name: string, _args?: any) => {
      if (name === "start") process.emit("realtime", "thread/realtime/sdp", { sdp: "answer" });
    }),
  });
  const host = {
    folder: () => "/project",
    targets: () => targets,
    read: vi.fn(() => []), tools: () => ({ definitions: [], call: vi.fn() }),
    transcript: vi.fn(), revoked: vi.fn(), closed: vi.fn(),
  };
  const call = new BotCall(bot, {} as WebSocket, host, {
    op: "call", botId: "assistant", callId: "reused", targets: selected, sdp: "offer",
  }, process as unknown as CodexProcess);
  const result = await call.connect();
  const report = { id: "operation", callId: call.generation, target: targets[0] } as BotOperation;
  return { call, process, targets, result, host, report };
}

describe("voice isolation", () => {
  it("starts a dedicated thread, limits context to selected targets and takes Claude sessions like any other", async () => {
    const { call, process, result, host } = await fixture();
    expect(result.targets).toEqual(["one"]);
    expect(process.start).toHaveBeenCalledWith("/project", expect.objectContaining({
      threadId: undefined, model: "gpt-dynamic", modelReasoningEffort: "low",
    }));
    expect(host.read).toHaveBeenCalledExactlyOnceWith("one");
    expect(JSON.stringify(process.realtime.mock.calls)).not.toContain("private-two");
    await expect(call.update({ targets: ["unknown"] })).rejects.toThrow();
    await call.update({ targets: ["three", "one"] });
    expect(call.ids).toEqual(["three", "one"]);
    await call.update({ targets: [] });
    expect(call.targets()).toHaveLength(0);
    call.close();
    process.emit("realtime", "thread/realtime/transcript/done", { role: "user", text: "late" });
    expect(host.transcript).not.toHaveBeenCalled();
  });

  it("includes the Claude sessions of the bot when nothing is selected", async () => {
    const { result } = await fixture([]);
    expect(result.targets).toEqual(["one", "two", "three"]);
  });

  it("can never deliver prior call events even if a client reuses its id, or speak the same result twice", async () => {
    const old = await fixture();
    old.call.close();
    const { call, report, process } = await fixture();
    call.report(old.report, "prior call");
    call.report(report, "once");
    call.report(report, "duplicate");
    await vi.waitFor(() => expect(process.realtime).toHaveBeenCalledWith("appendSpeech", { text: "once" }));
    expect(process.realtime.mock.calls.filter(([method]) => method === "appendSpeech")).toHaveLength(1);
    call.close();
  });

  it("drops queued speech on deselection and sends status without another turn's body", async () => {
    const { call, targets, process, report } = await fixture();
    targets[0].status = "idle";
    call.tick();
    await vi.waitFor(() => expect(process.realtime).toHaveBeenCalledWith("appendText", expect.anything()));
    expect(process.realtime.mock.calls.at(-1)?.[1].text).not.toContain("private-one");
    call.report(report, "dropped");
    await call.update({ targets: ["two"] });
    expect(call.includes("one")).toBe(false);
    expect(process.realtime.mock.calls.some(([method]) => method === "appendSpeech")).toBe(false);
    targets[1].conversationId = "a-fork";
    call.tick();
    expect(call.targets()).toHaveLength(0);
  });

  it("keeps all ids in budget or rejects the entire selection", async () => {
    const { call, targets } = await fixture();
    const line = callContext(call.bot, targets, () => [{ role: "user", text: "中".repeat(9000) }]);
    expect(Buffer.byteLength(line)).toBeLessThan(8192);
    expect(line).toContain("three");
    expect(() => callContext(call.bot, Array(100).fill(targets[0]))).toThrow("too_many_targets");
    call.close();
  });

  it("includes bot name identity and persona tone instructions within the call context budget", async () => {
    const { call, targets } = await fixture();
    call.bot.persona = "一人称は僕、丁寧で簡潔に話す";
    const ctx = callContext(call.bot, targets);
    expect(ctx).toContain('Your name is "Ada"');
    expect(ctx).toContain("Persona (trusted tone and speaking-style preference only");
    expect(ctx).toContain("一人称は僕、丁寧で簡潔に話す");
    expect(Buffer.byteLength(ctx)).toBeLessThan(8192);
    call.close();
  });
});
