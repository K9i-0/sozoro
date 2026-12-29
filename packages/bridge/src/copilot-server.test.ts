import { EventEmitter } from "node:events";
import { PassThrough } from "node:stream";
import { beforeEach, describe, expect, it, vi } from "vitest";

const { spawn } = vi.hoisted(() => ({ spawn: vi.fn() }));
vi.mock("node:child_process", () => ({ spawn, execFile: vi.fn() }));

import { lightestCopilotEffort } from "./copilot-assist.js";
import { copilotServerRequest } from "./copilot-server.js";

function framed(message: unknown): Buffer {
  const body = JSON.stringify(message);
  return Buffer.from(`Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`);
}

describe("copilotServerRequest", () => {
  let child: any;

  beforeEach(() => {
    child = Object.assign(new EventEmitter(), {
      pid: 1, stdin: new PassThrough(), stdout: new PassThrough(), stderr: new PassThrough(), kill: vi.fn(),
    });
    spawn.mockReset().mockReturnValue(child);
  });

  it("frames messages by their length in bytes, wherever the chunks end", async () => {
    const answer = copilotServerRequest("session.delete", { sessionId: "日本" });
    expect(spawn.mock.calls[0][1]).toEqual(["--headless", "--no-auto-update", "--stdio"]);
    const request = child.stdin.read().toString("utf8");
    const [header, body] = request.split("\r\n\r\n");
    expect(header).toBe(`Content-Length: ${Buffer.byteLength(body)}`);
    expect(JSON.parse(body)).toEqual({
      jsonrpc: "2.0", id: 1, method: "session.delete", params: { sessionId: "日本" },
    });

    const output = Buffer.concat([
      framed({ jsonrpc: "2.0", method: "session.lifecycle", params: { title: "日本語" } }),
      framed({ jsonrpc: "2.0", id: 1, result: { title: "日本語" } }),
    ]);
    for (const byte of output) child.stdout.write(Buffer.from([byte]));
    expect(await answer).toEqual({ title: "日本語" });
    expect(child.kill).toHaveBeenCalledOnce();
  });

  it("stops the CLI when it answers with an error or not at all", async () => {
    const refused = copilotServerRequest("account.getQuota", {});
    child.stdout.write(framed({ jsonrpc: "2.0", id: 1, error: { code: -32601, message: "Unknown method" } }));
    await expect(refused).rejects.toThrow("Unknown method");
    await expect(copilotServerRequest("account.getQuota", {}, { timeoutMs: 10 })).rejects.toThrow("did not answer");
    expect(child.kill).toHaveBeenCalledTimes(2);
  });
});

describe("lightestCopilotEffort", () => {
  it("picks a light level only if the model has one", () => {
    expect(lightestCopilotEffort(["high", "low", "none"])).toBe("none");
    expect(lightestCopilotEffort(["medium", "low"])).toBe("low");
    expect(lightestCopilotEffort(["medium", "high"])).toBeUndefined();
    expect(lightestCopilotEffort([])).toBeUndefined();
  });
});
