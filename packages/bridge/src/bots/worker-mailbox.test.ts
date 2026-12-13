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

  it("delivers an explicit reply in the same turn after reply_later without falling through or deferring", async () => {
    const { box, item } = fixture();
    const botId = "61a72b63-70b0-4aa8-bc20-994b1e808a2b";
    const first = {
      ...item(botId),
      from: { sessionId: botId, name: "サケクサ", provider: "codex" as const },
    };
    const normalCall = vi.fn(async () => ({
      text: `No session "${botId}" that you can address. A session of another project can be addressed after the user names it with @name in this conversation.`,
      isError: true,
    }));
    const tools = box.tools("worker", { definitions: [], call: normalCall });

    box.enqueue("worker", first);
    await tools.call("reply_later", {});

    const reply = await tools.call("send_message", {
      to: botId,
      message: "done in same turn",
    });
    expect(reply).toEqual({ text: "Reply delivered." });
    expect(normalCall).not.toHaveBeenCalled();
    expect(first.finish).toHaveBeenCalledExactlyOnceWith({ kind: "text", text: "done in same turn" });
    expect(box.waiting("worker", botId)).toBe(false);

    // Ending the turn afterwards must neither mark the request deferred nor finish twice.
    box.turnEnded("worker");
    expect(first.status).not.toHaveBeenCalledWith("deferred");
    expect(first.finish).toHaveBeenCalledTimes(1);

    const duplicate = await tools.call("send_message", { to: botId, message: "duplicate" });
    expect(duplicate.isError).toBe(true);
    expect(first.finish).toHaveBeenCalledTimes(1);
  });

  it("accepts an explicit reply during a normal turn without duplicating on turnEnded", async () => {
    const { box, item, deliver } = fixture();
    const first = item("bot-1");
    const next = item("bot-2");
    box.enqueue("worker", first);
    box.enqueue("worker", next);
    const tools = box.tools("worker");

    expect(box.expectsReport("worker")).toBe(true);
    const reply = await tools.call("send_message", { to: "bot-1", message: "explicit report" });
    expect(reply).toEqual({ text: "Reply delivered." });
    expect(box.expectsReport("worker")).toBe(false);
    expect(first.finish).toHaveBeenCalledExactlyOnceWith({ kind: "text", text: "explicit report" });

    box.turnEnded("worker");
    expect(first.finish).toHaveBeenCalledTimes(1);
    expect(deliver).toHaveBeenCalledTimes(2);
    expect(box.waiting("worker", "bot-2")).toBe(true);
  });

  it("resolves replies by name, @name, Name (id), and unique id prefix without duplicates", async () => {
    const { box, item } = fixture();
    const cases = [
      { id: "61a72b63-70b0-4aa8-bc20-994b1e808a2b", name: "サケクサ", to: "  @サケクサ  " },
      { id: "72b83c74-81c1-4bb9-cd31-005c2f919b3c", name: "Helper Bot", to: "Helper Bot (72b83c74-81c1-4bb9-cd31-005c2f919b3c)" },
      { id: "83c94d85-92d2-4cc0-de42-116d3a02ac4d", name: "UniquePrefix", to: "83c94d85" },
    ];
    for (const c of cases) {
      const req = {
        ...item(c.id),
        from: { sessionId: c.id, name: c.name, provider: "codex" as const },
      };
      box.enqueue("worker", req);
      const tools = box.tools("worker");
      await tools.call("reply_later", {});
      box.turnEnded("worker");

      const sent = await tools.call("send_message", { to: c.to, message: `ok:${c.id}` });
      expect(sent).toEqual({ text: "Reply delivered." });
      expect(req.finish).toHaveBeenCalledExactlyOnceWith({ kind: "text", text: `ok:${c.id}` });
      expect(box.waiting("worker", c.id)).toBe(false);

      const second = await tools.call("send_message", { to: c.to, message: "again" });
      expect(second.isError).toBe(true);
    }
  });

  it("reports ambiguity for duplicate pending bot names without falling through to normal messaging", async () => {
    const { box, item } = fixture();
    const normalCall = vi.fn(async () => ({ text: "normal fallback", isError: true }));
    const tools = box.tools("worker", { definitions: [], call: normalCall });

    const first = {
      ...item("bot-alpha-1111"),
      from: { sessionId: "bot-alpha-1111", name: "Helper", provider: "codex" as const },
    };
    const second = {
      ...item("bot-alpha-2222"),
      from: { sessionId: "bot-alpha-2222", name: "Helper", provider: "codex" as const },
    };
    box.enqueue("worker", first);
    await tools.call("reply_later", {});
    box.turnEnded("worker");
    box.enqueue("worker", second);
    await tools.call("reply_later", {});
    box.turnEnded("worker");

    const ambiguous = await tools.call("send_message", { to: "Helper", message: "which?" });
    expect(ambiguous.isError).toBe(true);
    expect(ambiguous.text).toContain("bot-alpha-1111");
    expect(ambiguous.text).toContain("bot-alpha-2222");
    expect(normalCall).not.toHaveBeenCalled();

    const exact = await tools.call("send_message", { to: "bot-alpha-2222", message: "for second" });
    expect(exact).toEqual({ text: "Reply delivered." });
    expect(second.finish).toHaveBeenCalledExactlyOnceWith({ kind: "text", text: "for second" });
    expect(first.finish).not.toHaveBeenCalled();
  });

  it("appends pending bot ids when normal send_message fails, while leaving normal sends untouched", async () => {
    const { box, item } = fixture();
    const botId = "61a72b63-70b0-4aa8-bc20-994b1e808a2b";
    const req = {
      ...item(botId),
      from: { sessionId: botId, name: "サケクサ", provider: "codex" as const },
    };
    const normalCall = vi.fn(async (_name: string, args: Record<string, unknown>) =>
      args.to === "Render"
        ? { text: 'Delivered to "Render"; it is reading it now.' }
        : { text: `No session "${args.to}" that you can address.`, isError: true },
    );
    const tools = box.tools("worker", { definitions: [], call: normalCall });
    box.enqueue("worker", req);
    await tools.call("reply_later", {});
    box.turnEnded("worker");

    const normalOk = await tools.call("send_message", { to: "Render", message: "status?" });
    expect(normalOk).toEqual({ text: 'Delivered to "Render"; it is reading it now.' });

    const typo = await tools.call("send_message", { to: "unknown-target", message: "done" });
    expect(typo.isError).toBe(true);
    expect(typo.text).toContain(botId);
    expect(typo.text).toContain("no user @mention is needed");
  });
});
