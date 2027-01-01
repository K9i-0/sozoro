import { expect, it, vi } from "vitest";
import { WorkerApprovals } from "./worker-approvals.js";

it("fails closed without a reviewer and consumes one matching decision", async () => {
  expect(await new WorkerApprovals(() => false).ask({})).toBe("deny");
  const publish = vi.fn((_event: Record<string, unknown>) => true);
  const approvals = new WorkerApprovals(publish);
  const request = approvals.ask({kind: "policy"});
  const id = publish.mock.calls[0][0].id as string;
  approvals.decide("wrong", "once");
  approvals.decide(id, "always");
  approvals.decide(id, "once");
  expect(await request).toBe("deny");
  expect(publish).toHaveBeenCalledTimes(2);
});

it("expires unanswered requests", async () => {
  vi.useFakeTimers();
  try {
    const request = new WorkerApprovals(() => true).ask({});
    vi.advanceTimersByTime(120000);
    expect(await request).toBe("deny");
  } finally {
    vi.useRealTimers();
  }
});

it("treats unknown wire decisions as rejection", async () => {
  const { parseClientMessage } = await import("../parser.js");
  const id = "pending";
  for (const choice of [true, null, "allow", "yes", {}, undefined]) {
    expect(parseClientMessage(JSON.stringify({type: "worker_decision", id, choice})))
      .toEqual({type: "worker_decision", id, choice: "deny"});
  }
});
