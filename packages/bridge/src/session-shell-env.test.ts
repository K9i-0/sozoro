import { chmodSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { delimiter, join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import {
  createSessionEnvResolver,
  isSessionShellEnvEnabled,
  mergeSessionEnv,
  parseShellEnvOutput,
  resolveBridgeCommand,
  sessionShell,
  type ShellCapture,
} from "./session-shell-env.js";

const MARKER = "__MARK__";

function shellOutput(env: Record<string, string>, noise = ""): Buffer {
  const body = Object.entries(env)
    .map(([k, v]) => `${k}=${v}\0`)
    .join("");
  return Buffer.from(`${noise}${MARKER}${body}${MARKER}`);
}

function resolverWith(options: {
  env?: NodeJS.ProcessEnv;
  platform?: NodeJS.Platform;
  capture: () => ShellCapture;
}) {
  let now = 1_000;
  const capture = vi.fn(options.capture);
  const warn = vi.fn();
  const env = options.env ?? { SHELL: "/bin/zsh", PATH: "/stale/bin" };
  const resolve = createSessionEnvResolver({
    env,
    platform: options.platform ?? "darwin",
    now: () => now,
    capture,
    marker: () => MARKER,
    log: () => {},
    warn,
  });
  return {
    resolve,
    capture,
    warn,
    env,
    advance: (ms: number) => {
      now += ms;
    },
  };
}

describe("parseShellEnvOutput", () => {
  it("reads the variables between the markers and ignores rc file output", () => {
    const out = shellOutput(
      { PATH: "/fresh/bin", MULTI: "a\nb", EQ: "x=y" },
      "Welcome back!\n",
    );
    expect(parseShellEnvOutput(out, MARKER)).toEqual({
      PATH: "/fresh/bin",
      MULTI: "a\nb",
      EQ: "x=y",
    });
  });

  it("returns undefined when a marker is missing", () => {
    expect(parseShellEnvOutput(Buffer.from("PATH=/x\0"), MARKER)).toBeUndefined();
    expect(
      parseShellEnvOutput(Buffer.from(`${MARKER}PATH=/x\0`), MARKER),
    ).toBeUndefined();
  });
});

describe("mergeSessionEnv", () => {
  it("takes the shell's values except for the pinned variables", () => {
    const merged = mergeSessionEnv(
      {
        PATH: "/fresh/bin",
        JAVA_HOME: "/fresh/java",
        // The rc files export these now; the Bridge started without them.
        ANTHROPIC_API_KEY: "from-rc",
        GEMINI_API_KEY: "from-rc",
        COPILOT_GITHUB_TOKEN: "from-rc",
        BRIDGE_PORT: "9999",
        SHLVL: "3",
      },
      {
        PATH: "/stale/bin",
        ONLY_IN_BRIDGE: "1",
        BRIDGE_PORT: "8765",
        CCPOCKET_BRIDGE_SUPERVISED: "1",
        OPENAI_API_KEY: "bridge-key",
        SHLVL: "1",
      },
    );
    expect(merged).toEqual({
      PATH: "/fresh/bin",
      JAVA_HOME: "/fresh/java",
      BRIDGE_PORT: "8765",
      CCPOCKET_BRIDGE_SUPERVISED: "1",
      OPENAI_API_KEY: "bridge-key",
      SHLVL: "1",
    });
  });
});

describe("createSessionEnvResolver", () => {
  it("returns the shell environment for the project directory", () => {
    const r = resolverWith({
      capture: () => ({ stdout: shellOutput({ PATH: "/fresh/bin" }) }),
    });
    expect(r.resolve("/p").PATH).toBe("/fresh/bin");
    expect(r.capture).toHaveBeenCalledWith(
      "/bin/zsh",
      expect.stringContaining("/usr/bin/env -0"),
      "/p",
      r.env,
    );
  });

  it("asks again once the short cache has expired, and per directory", () => {
    const r = resolverWith({
      capture: () => ({ stdout: shellOutput({ PATH: "/fresh/bin" }) }),
    });
    r.resolve("/p");
    r.resolve("/p");
    expect(r.capture).toHaveBeenCalledTimes(1);
    r.resolve("/q");
    expect(r.capture).toHaveBeenCalledTimes(2);
    r.advance(6_000);
    r.resolve("/p");
    expect(r.capture).toHaveBeenCalledTimes(3);
  });

  it("falls back to the Bridge environment itself when the shell fails, and backs off", () => {
    const r = resolverWith({
      capture: () => ({ stdout: null, error: "spawnSync /bin/zsh ETIMEDOUT" }),
    });
    expect(r.resolve("/p")).toBe(r.env);
    expect(r.warn).toHaveBeenCalledTimes(1);
    r.advance(30_000);
    expect(r.resolve("/p")).toBe(r.env);
    expect(r.capture).toHaveBeenCalledTimes(1);
    r.advance(31_000);
    r.resolve("/p");
    expect(r.capture).toHaveBeenCalledTimes(2);
  });

  it("uses a complete environment even when the shell was killed at the timeout", () => {
    const r = resolverWith({
      capture: () => ({
        stdout: shellOutput({ PATH: "/fresh/bin" }),
        error: "spawnSync /bin/zsh ETIMEDOUT",
      }),
    });
    expect(r.resolve("/p").PATH).toBe("/fresh/bin");
  });

  it("falls back when the output holds no environment or the capture throws", () => {
    const empty = resolverWith({ capture: () => ({ stdout: Buffer.from("oops") }) });
    expect(empty.resolve("/p")).toBe(empty.env);
    const thrown = resolverWith({
      capture: () => {
        throw new Error("boom");
      },
    });
    expect(thrown.resolve("/p")).toBe(thrown.env);
  });

  it("does not start a shell when turned off, on Windows, or for an unknown shell", () => {
    const capture = () => ({ stdout: shellOutput({ PATH: "/fresh/bin" }) });
    for (const options of [
      { env: { SHELL: "/bin/zsh", BRIDGE_SESSION_SHELL_ENV: "0" } },
      { env: { SHELL: "/bin/zsh" }, platform: "win32" as const },
      { env: { SHELL: "/opt/homebrew/bin/nu" } },
    ]) {
      const r = resolverWith({ ...options, capture });
      expect(r.resolve("/p")).toBe(r.env);
      expect(r.capture).not.toHaveBeenCalled();
    }
  });
});

describe("isSessionShellEnvEnabled / sessionShell", () => {
  it("is on by default outside Windows", () => {
    expect(isSessionShellEnvEnabled({}, "darwin")).toBe(true);
    expect(isSessionShellEnvEnabled({}, "linux")).toBe(true);
    expect(isSessionShellEnvEnabled({}, "win32")).toBe(false);
    expect(isSessionShellEnvEnabled({ BRIDGE_SESSION_SHELL_ENV: "false" }, "linux")).toBe(false);
    expect(isSessionShellEnvEnabled({ BRIDGE_SESSION_SHELL_ENV: "1" }, "linux")).toBe(true);
  });

  it("defaults the shell per platform when SHELL is unset", () => {
    expect(sessionShell({}, "darwin")).toBe("/bin/zsh");
    expect(sessionShell({}, "linux")).toBe("/bin/bash");
    expect(sessionShell({ SHELL: "/usr/bin/fish" }, "linux")).toBe("/usr/bin/fish");
  });
});

describe("resolveBridgeCommand", () => {
  let dir: string | undefined;
  afterEach(() => {
    if (dir) rmSync(dir, { recursive: true, force: true });
    dir = undefined;
  });

  // Executable bits and the session environment are POSIX-only here.
  it.skipIf(process.platform === "win32")("finds a bare command on the given PATH and leaves paths alone", () => {
    dir = mkdtempSync(join(tmpdir(), "bridge-cmd-"));
    const bin = join(dir, "agy");
    writeFileSync(bin, "#!/bin/sh\n");
    chmodSync(bin, 0o755);
    writeFileSync(join(dir, "plain"), "");
    const env = { PATH: ["/nonexistent", dir].join(delimiter) };
    expect(resolveBridgeCommand("agy", env)).toBe(bin);
    expect(resolveBridgeCommand("plain", env)).toBe("plain");
    expect(resolveBridgeCommand("missing", env)).toBe("missing");
    expect(resolveBridgeCommand("/opt/agy", env)).toBe("/opt/agy");
  });
});
