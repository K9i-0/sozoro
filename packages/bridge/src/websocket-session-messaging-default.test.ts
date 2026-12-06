import { createServer } from "node:http";
import { afterEach, describe, expect, it } from "vitest";
import { BridgeWebSocketServer } from "./websocket.js";

describe("session messaging default", () => {
  const before = process.env.BRIDGE_SESSION_MESSAGING;
  afterEach(() => {
    if (before === undefined) delete process.env.BRIDGE_SESSION_MESSAGING;
    else process.env.BRIDGE_SESSION_MESSAGING = before;
  });

  function startedWith(value: string | undefined): boolean {
    if (value === undefined) delete process.env.BRIDGE_SESSION_MESSAGING;
    else process.env.BRIDGE_SESSION_MESSAGING = value;
    const bridge = new BridgeWebSocketServer({
      server: createServer(),
      allowedDirs: ["/tmp"],
    });
    try {
      return bridge.sessionManager.sessionMessenger !== null;
    } finally {
      bridge.close();
    }
  }

  it("is on unless BRIDGE_SESSION_MESSAGING turns it off", () => {
    expect(startedWith(undefined)).toBe(true);
    expect(startedWith("1")).toBe(true);
    expect(startedWith("0")).toBe(false);
    expect(startedWith("false")).toBe(false);
  });
});
