import { describe, expect, it, vi } from "vitest";
import { type SessionMessengerHost } from "../session-messaging.js";
import { WorkerMailbox } from "./worker-mailbox.js";

function fixture() {
  const deliver = vi.fn(() => 3);
  const steerNow = vi.fn<NonNullable<SessionMessengerHost["steerNow"]>>(async () => ({ ok: true }));
  const host: SessionMessengerHost = {
    get: () => undefined, peers: () => [], recent: () => [],
    canDeliver: () => true, deliver, steer: () => false, steerNow,
    replySince: () => ({ kind: "text", text: "report" }),
  };
  const box = new WorkerMailbox(host);
  const item = (bot = "assistant") => ({
    from: { sessionId: bot, name: "Helper", provider: "codex" as const },
    operationId: "request-" + bot, text: "question", status: vi.fn(), finish: vi.fn(), allowed: () => true,
  });
  return { box, host, deliver, steerNow, item };
}

describe("confirmed worker turns", () => {
  it("steers a notice while waiting without replacing the automatic reply or starting another turn", async () => {
    const { box, item, deliver, steerNow } = fixture();
    const first = item();
    box.enqueue("worker", first);
    expect(() => box.enqueue("worker", item())).toThrow("awaiting_reply");
    expect(deliver).toHaveBeenCalledWith("worker", expect.stringContaining("bot-operation=request-assistant]"));
    await box.supplement("worker", first.from, "detail", "detail-id");
    expect(steerNow).toHaveBeenCalledWith("worker", expect.stringContaining("bot-operation=detail-id]"));
    expect(steerNow).toHaveBeenCalledWith("worker", expect.stringContaining("detail"));
    expect(box.waiting("worker", "assistant")).toBe(true);
    expect(first.finish).not.toHaveBeenCalled();
    box.turnEnded("worker");
    box.turnEnded("worker");
    expect(deliver).toHaveBeenCalledTimes(1);
    expect(first.finish).toHaveBeenCalledExactlyOnceWith({ kind: "text", text: "report" });
  });

  it("neither queues nor retries a refused steer", async () => {
    const { box, item, deliver, steerNow } = fixture();
    steerNow.mockResolvedValueOnce({ ok: false, error: "ended" });
    await expect(box.supplement("worker", item().from, "detail", "refused")).rejects.toThrow("supplement_refused");
    box.turnEnded("worker");
    expect(deliver).not.toHaveBeenCalled();
  });

  it("resolves deferred replies by exact sender id once with normal messaging off", async () => {
    const { box, item, deliver } = fixture();
    const first = item();
    const other = item("another");
    box.enqueue("worker", first);
    box.enqueue("worker", other);
    const tools = box.tools("worker");
    expect(tools.definitions.map(d => d.name).sort()).toEqual(["reply_later", "send_message"]);
    await tools.call("reply_later", {});
    box.turnEnded("worker");
    expect(first.status).toHaveBeenLastCalledWith("deferred");
    expect(deliver).toHaveBeenCalledTimes(2);
    await box.supplement("worker", first.from, "now", "again");
    await tools.call("send_message", { to: "assistant", message: "ready" });
    const duplicate = await tools.call("send_message", { to: "assistant", message: "duplicate" });
    expect(duplicate.isError).toBe(true);
    expect(first.finish).toHaveBeenCalledExactlyOnceWith({ kind: "text", text: "ready" });
    box.interrupt("worker");
    box.turnEnded("worker");
    expect(other.finish).toHaveBeenCalledExactlyOnceWith({ kind: "interrupted" });
    expect(box.waiting("worker")).toBe(false);
  });

  it("clears disallowed deferred, queued and active replies without dropping another bot", async () => {
    const { box, item } = fixture();
    let allowed = true;
    const requests = ["1", "2", "3"].map(() => ({ ...item(), allowed: () => allowed }));
    box.enqueue("1", requests[0]);
    const tools = box.tools("1");
    await tools.call("reply_later", {});
    box.turnEnded("1");
    box.enqueue("2", requests[1]);
    box.enqueue("3", item("unrelated"));
    box.enqueue("3", requests[2]);
    allowed = false;
    expect((await tools.call("send_message", { to: "assistant", message: "ignored" })).isError).toBe(true);
    for (const request of requests) expect(request.finish).toHaveBeenCalledExactlyOnceWith({ kind: "error" });
    expect(box.waiting("3", "unrelated")).toBe(true);
    expect(box.waiting("1")).toBe(false);
  });
});
