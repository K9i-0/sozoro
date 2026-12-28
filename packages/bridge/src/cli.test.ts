import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

const require = createRequire(import.meta.url);
const tsxCli = require.resolve("tsx/cli");

function runCli(args: string[], bridgePort?: string) {
  const env = { ...process.env };
  if (bridgePort === undefined) {
    delete env.BRIDGE_PORT;
  } else {
    env.BRIDGE_PORT = bridgePort;
  }
  return spawnSync(process.execPath, [tsxCli, "src/cli.ts", ...args], {
    cwd: process.cwd(),
    encoding: "utf8",
    env,
  });
}

describe("sozoro-bridge CLI", { timeout: 20_000 }, () => {
  it("rejects an invalid --port value before server startup", () => {
    const result = runCli(["--port", "abc"]);

    expect(result.status).toBe(1);
    expect(result.stderr).toContain(
      '[bridge] Failed to start: Invalid BRIDGE_PORT "abc"',
    );
    expect(result.stdout).not.toContain("Starting Sozoro Bridge server");
  });

  it("does not ignore an empty inline --port value", () => {
    const result = runCli(["--port="]);

    expect(result.status).toBe(1);
    expect(result.stderr).toContain(
      '[bridge] Failed to start: Invalid BRIDGE_PORT ""',
    );
  });

  it("rejects --port when its value is missing", () => {
    const result = runCli(["--port"]);

    expect(result.status).toBe(1);
    expect(result.stderr).toContain(
      '[bridge] Failed to start: Invalid BRIDGE_PORT ""',
    );
  });

  it("rejects an invalid BRIDGE_PORT before server startup", () => {
    const result = runCli([], "8.5");

    expect(result.status).toBe(1);
    expect(result.stderr).toContain(
      '[bridge] Failed to start: Invalid BRIDGE_PORT "8.5"',
    );
    expect(result.stdout).not.toContain("Starting Sozoro Bridge server");
  });

  it("approves .gtrconfig hooks with trust-hooks only after showing them", () => {
    const dir = mkdtempSync(join(tmpdir(), "cli-trust-hooks-"));
    const saved = process.env.SOZORO_WORKTREE_HOOK_TRUST_FILE;
    process.env.SOZORO_WORKTREE_HOOK_TRUST_FILE = join(dir, "trust.json");
    try {
      writeFileSync(join(dir, ".gtrconfig"), "[hooks]\npostCreate = npm ci\n");

      // spawnSync gives the command no terminal to confirm on.
      const refused = runCli(["trust-hooks", dir]);
      expect(refused.status).toBe(1);
      expect(refused.stdout).toContain("  postCreate  npm ci");
      expect(refused.stderr).toContain("pass --yes");
      expect(() => readFileSync(join(dir, "trust.json"))).toThrow();

      const approved = runCli(["trust-hooks", dir, "--yes"]);
      expect(approved.status).toBe(0);
      expect(approved.stdout).toContain("  postCreate  npm ci");
      expect(approved.stdout).toMatch(/Approved for .*cli-trust-hooks-.*\. Recorded in /);
      expect(approved.stdout).not.toContain("Starting Sozoro Bridge server");
      expect(Object.keys(JSON.parse(readFileSync(join(dir, "trust.json"), "utf8")).projects))
        .toHaveLength(1);
    } finally {
      if (saved === undefined) delete process.env.SOZORO_WORKTREE_HOOK_TRUST_FILE;
      else process.env.SOZORO_WORKTREE_HOOK_TRUST_FILE = saved;
      rmSync(dir, { recursive: true, force: true });
    }
  });
});
