import { join } from "node:path";
import { describe, expect, it } from "vitest";
import {
  codexAppServerTokenPath,
  codexCliJoinTarget,
  codexCliRemoteCommand,
  resolveCodexSharedAppServerUrl,
} from "./codex-app-server-config.js";

describe("codex app-server config", () => {
  it("builds a session-specific Codex CLI join command in managed mode", () => {
    const env = {
      BRIDGE_CODEX_APP_SERVER_MODE: "managed",
      BRIDGE_CODEX_SHARED_APP_SERVER_URL: "ws://127.0.0.1:8767",
    };

    // The managed app-server requires its token; the command reads it from
    // the token file and never contains it.
    const tokenPath = join(
      "/home/me",
      ".ccpocket",
      "codex-app-server-token-8767",
    );
    expect(codexCliJoinTarget("thr_123", env, "linux", "/home/me")).toEqual({
      url: "ws://127.0.0.1:8767",
      command: `CODEX_REMOTE_TOKEN="$(cat '${tokenPath}')" codex resume thr_123 --remote ws://127.0.0.1:8767 --remote-auth-token-env CODEX_REMOTE_TOKEN`,
    });
  });

  it("quotes the token file path in the join command", () => {
    const command = codexCliRemoteCommand(
      "resume --all",
      "managed",
      "ws://127.0.0.1:8767",
      "darwin",
      "/Users/o'neil $(id)",
    );

    // Single quotes keep the shell from expanding anything in the path.
    expect(command).toContain("$(cat '/Users/o'\\''neil $(id)");
    expect(command).toContain(
      " codex resume --all --remote ws://127.0.0.1:8767 --remote-auth-token-env CODEX_REMOTE_TOKEN",
    );
  });

  it("builds a PowerShell join command on Windows", () => {
    expect(
      codexCliRemoteCommand(
        "resume thr_123",
        "managed",
        "ws://127.0.0.1:8767",
        "win32",
        "C:\\Users\\me",
      ),
    ).toBe(
      `$env:CODEX_REMOTE_TOKEN = (Get-Content -Raw '${codexAppServerTokenPath("ws://127.0.0.1:8767", "C:\\Users\\me")}').Trim(); codex resume thr_123 --remote ws://127.0.0.1:8767 --remote-auth-token-env CODEX_REMOTE_TOKEN`,
    );
  });

  it("keeps the plain join command for an external app-server", () => {
    const env = {
      BRIDGE_CODEX_APP_SERVER_MODE: "external",
      BRIDGE_CODEX_SHARED_APP_SERVER_URL: "ws://127.0.0.1:9000",
    };

    expect(codexCliJoinTarget("thr_123", env, "linux", "/home/me")).toEqual({
      url: "ws://127.0.0.1:9000",
      command: "codex resume thr_123 --remote ws://127.0.0.1:9000",
    });
  });

  it("names the token file after the app-server port", () => {
    expect(codexAppServerTokenPath("ws://127.0.0.1:8768", "/home/me")).toBe(
      join("/home/me", ".ccpocket", "codex-app-server-token-8768"),
    );
    expect(codexAppServerTokenPath("not a url/../x", "/home/me")).toBe(
      join("/home/me", ".ccpocket", "codex-app-server-token-default"),
    );
  });

  it("does not expose a join target for private mode", () => {
    expect(codexCliJoinTarget("thr_123", {})).toBeUndefined();
  });

  it("uses the managed default URL when no explicit URL is set", () => {
    expect(
      resolveCodexSharedAppServerUrl("managed", { BRIDGE_PORT: "8767" }),
    ).toBe("ws://127.0.0.1:8768");
  });
});
