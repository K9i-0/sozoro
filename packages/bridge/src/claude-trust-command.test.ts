import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { isClaudeProjectTrusted } from "./claude-project-trust.js";
import { runTrustClaudeProjectCommand } from "./claude-trust-command.js";

describe("runTrustClaudeProjectCommand", () => {
  let root: string;
  let trustFile: string;
  let project: string;
  let output: string[];
  let errors: string[];

  const run = (directories: string[], flags: { revoke?: boolean; list?: boolean } = {}) =>
    runTrustClaudeProjectCommand(
      { directories, revoke: flags.revoke === true, list: flags.list === true },
      trustFile,
    );

  beforeEach(() => {
    root = realpathSync(mkdtempSync(join(tmpdir(), "claude-trust-command-")));
    trustFile = join(root, "state", "claude-project-trust.json");
    project = join(root, "project");
    mkdirSync(join(project, ".claude"), { recursive: true });
    writeFileSync(join(project, ".claude", "settings.json"), "{}");
    writeFileSync(join(project, ".mcp.json"), "{}");
    vi.stubEnv("CLAUDE_CONFIG_DIR", join(root, "claude-config"));
    output = [];
    errors = [];
    vi.spyOn(console, "log").mockImplementation((line) => void output.push(String(line)));
    vi.spyOn(console, "error").mockImplementation((line) => void errors.push(String(line)));
  });

  afterEach(() => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
    rmSync(root, { recursive: true, force: true });
  });

  it("trusts a directory and says what that allows", () => {
    expect(run([project])).toBe(0);

    expect(isClaudeProjectTrusted(project, trustFile)).toBe(true);
    expect(output.join("\n")).toContain(`Trusted for Claude project settings: ${project}`);
    expect(output.join("\n")).toContain("Present now: .claude/settings.json, .mcp.json");
    expect(output.join("\n")).toContain("run commands on this machine");
  });

  it("revokes and lists", () => {
    run([project]);
    output.length = 0;

    expect(run([], { list: true })).toBe(0);
    expect(output.join("\n")).toContain(project);

    expect(run([project], { revoke: true })).toBe(0);
    expect(isClaudeProjectTrusted(project, trustFile)).toBe(false);

    output.length = 0;
    expect(run([], { list: true })).toBe(0);
    expect(output.join("\n")).toContain("No directory is trusted");
  });

  it("refuses anything but one existing directory", () => {
    expect(run([])).toBe(1);
    expect(run([project, root])).toBe(1);
    expect(run([join(root, "missing")])).toBe(1);
    expect(run([join(project, ".mcp.json")])).toBe(1);
    expect(run([project], { revoke: true })).toBe(1);

    expect(isClaudeProjectTrusted(project, trustFile)).toBe(false);
    expect(errors).toHaveLength(5);
  });
});
