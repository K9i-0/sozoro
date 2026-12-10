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

  it("advertises both capabilities only while it is on", () => {
    const capabilities = (value: string): string[] => {
      process.env.BRIDGE_SESSION_MESSAGING = value;
      const bridge = new BridgeWebSocketServer({
        server: createServer(),
        allowedDirs: ["/tmp"],
      });
      try {
        return (
          bridge as unknown as { protocolCapabilities(): string[] }
        ).protocolCapabilities();
      } finally {
        bridge.close();
      }
    };
    expect(capabilities("1")).toEqual(
      expect.arrayContaining([
        "session_messaging_v1",
        "session_messaging_any_project_v1",
      ]),
    );
    const off = capabilities("0");
    expect(off).not.toContain("session_messaging_v1");
    expect(off).not.toContain("session_messaging_any_project_v1");
  });

  it("is on unless BRIDGE_SESSION_MESSAGING turns it off", () => {
    expect(startedWith(undefined)).toBe(true);
    expect(startedWith("1")).toBe(true);
    expect(startedWith("0")).toBe(false);
    expect(startedWith("false")).toBe(false);
  });
});
