import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { execFileSync } from "node:child_process";
import {
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { devNull, tmpdir } from "node:os";
import { join } from "node:path";
import {
  claudeProjectSettings,
  claudeProjectTrustFile,
  claudeProjectUntrustedNotice,
  findClaudeProjectConfig,
  isClaudeProjectTrusted,
  listTrustedClaudeProjects,
  reviewClaudeProject,
  revokeClaudeProjectTrust,
  shellQuote,
  trustClaudeProject,
  trustReviewedClaudeProject,
} from "./claude-project-trust.js";

const FULL = ["user", "project", "local"];
const USER_ONLY = ["user"];

describe("Claude project trust", () => {
  let root: string;
  let trustFile: string;
  let claudeConfigDir: string;
  let project: string;

  function git(cwd: string, ...args: string[]): void {
    execFileSync("git", args, {
      cwd,
      stdio: "pipe",
      env: {
        ...process.env,
        GIT_CONFIG_GLOBAL: devNull,
        GIT_CONFIG_NOSYSTEM: "1",
      },
    });
  }

  function writeClaudeCodeConfig(projects: Record<string, unknown>): void {
    writeFileSync(
      join(claudeConfigDir, ".claude.json"),
      JSON.stringify({ projects }),
    );
  }

  beforeEach(() => {
    root = realpathSync(mkdtempSync(join(tmpdir(), "claude-trust-test-")));
    trustFile = join(root, "state", "claude-project-trust.json");
    claudeConfigDir = join(root, "claude-config");
    project = join(root, "project");
    mkdirSync(claudeConfigDir);
    mkdirSync(join(project, ".claude"), { recursive: true });
    writeFileSync(join(project, ".claude", "settings.json"), "{}");
    vi.stubEnv("SOZORO_CLAUDE_PROJECT_TRUST_FILE", trustFile);
    vi.stubEnv("CLAUDE_CONFIG_DIR", claudeConfigDir);
  });

  afterEach(() => {
    vi.unstubAllEnvs();
    vi.restoreAllMocks();
    rmSync(root, { recursive: true, force: true });
  });

  describe("claudeProjectTrustFile", () => {
    it("defaults to the Bridge's own directory, outside every project", () => {
      expect(claudeProjectTrustFile({})).toMatch(
        /[\\/]\.ccpocket[\\/]claude-project-trust\.json$/,
      );
    });

    it("follows the override", () => {
      expect(claudeProjectTrustFile()).toBe(trustFile);
    });
  });

  describe("claudeProjectSettings", () => {
    it("gives an unknown directory user-level settings only", () => {
      const settings = claudeProjectSettings(project);

      expect(settings.trusted).toBe(false);
      expect(settings.settingSources).toEqual(USER_ONLY);
      expect(settings.untrusted).toEqual([project]);
      expect(settings.toTrust).toEqual([project]);
      expect(settings.skipped).toEqual([
        { directory: project, found: [".claude/settings.json"] },
      ]);
    });

    it("gives an approved directory every setting source", () => {
      trustClaudeProject(project);

      const settings = claudeProjectSettings(project);

      expect(settings.trusted).toBe(true);
      expect(settings.settingSources).toEqual(FULL);
      expect(settings.skipped).toEqual([]);
    });

    it("does not let files inside the project grant trust", () => {
      // Look-alikes of both records, placed where a repository can put them.
      mkdirSync(join(project, ".ccpocket"));
      writeFileSync(
        join(project, ".ccpocket", "claude-project-trust.json"),
        JSON.stringify({ version: 1, projects: { [project]: { trustedAt: "x" } } }),
      );
      writeFileSync(
        join(project, ".claude.json"),
        JSON.stringify({ projects: { [project]: { hasTrustDialogAccepted: true } } }),
      );
      writeFileSync(
        join(project, ".claude", "settings.json"),
        JSON.stringify({ hasTrustDialogAccepted: true }),
      );

      expect(claudeProjectSettings(project).settingSources).toEqual(USER_ONLY);
    });

    it("does not extend trust to a subdirectory or a parent", () => {
      const sub = join(project, "packages", "app");
      mkdirSync(sub, { recursive: true });
      trustClaudeProject(project);

      expect(isClaudeProjectTrusted(sub)).toBe(false);
      expect(isClaudeProjectTrusted(root)).toBe(false);
    });

    it.skipIf(process.platform === "win32")("judges the directory a symlink points to", () => {
      const link = join(root, "link");
      symlinkSync(project, link);
      const other = join(root, "other");
      mkdirSync(other);
      const otherLink = join(root, "other-link");
      symlinkSync(other, otherLink);
      trustClaudeProject(link);

      expect(isClaudeProjectTrusted(project)).toBe(true);
      expect(isClaudeProjectTrusted(link)).toBe(true);
      expect(isClaudeProjectTrusted(otherLink)).toBe(false);
    });

    it("treats a missing directory as untrusted", () => {
      expect(claudeProjectSettings(join(root, "missing")).settingSources).toEqual(
        USER_ONLY,
      );
    });

    it("trusts nothing when the record is malformed", () => {
      const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
      trustClaudeProject(project);
      for (const content of [
        "{ not json",
        "null",
        JSON.stringify({ version: 2, projects: { [project]: {} } }),
        JSON.stringify({ version: 1, projects: [project] }),
        JSON.stringify([project]),
      ]) {
        writeFileSync(trustFile, content);
        expect(() => trustClaudeProject(project)).toThrow();
        expect(isClaudeProjectTrusted(project)).toBe(false);
      }
      expect(warn).toHaveBeenCalled();
    });

    it("needs every additional directory to be trusted", () => {
      const second = join(root, "second");
      mkdirSync(join(second, ".claude", "skills"), { recursive: true });
      trustClaudeProject(project);

      const mixed = claudeProjectSettings(project, [second]);
      expect(mixed.settingSources).toEqual(USER_ONLY);
      expect(mixed.untrusted).toEqual([second]);
      // The trusted directory's settings are left out too, and reported.
      expect(mixed.skipped).toEqual([
        { directory: project, found: [".claude/settings.json"] },
        { directory: second, found: [".claude/skills"] },
      ]);

      trustClaudeProject(second);
      expect(claudeProjectSettings(project, [second]).settingSources).toEqual(
        FULL,
      );
    });
  });

  describe("Claude Code's own trust record", () => {
    it("honours an accepted trust dialog for exactly this directory", () => {
      writeClaudeCodeConfig({ [project]: { hasTrustDialogAccepted: true } });

      expect(claudeProjectSettings(project).settingSources).toEqual(FULL);
    });

    it("ignores every other value and shape", () => {
      for (const projects of [
        { [project]: { hasTrustDialogAccepted: false } },
        { [project]: { hasTrustDialogAccepted: "true" } },
        { [project]: {} },
        { [project]: null },
        { [root]: { hasTrustDialogAccepted: true } },
        { [join(project, "sub")]: { hasTrustDialogAccepted: true } },
      ]) {
        writeClaudeCodeConfig(projects);
        expect(isClaudeProjectTrusted(project)).toBe(false);
      }
      for (const content of ["{ not json", "null", JSON.stringify({ projects: [] })]) {
        writeFileSync(join(claudeConfigDir, ".claude.json"), content);
        expect(isClaudeProjectTrusted(project)).toBe(false);
      }
    });
  });

  describe("worktrees of a trusted project", () => {
    let worktree: string;

    beforeEach(() => {
      git(project, "init", "-q", "-b", "main");
      git(project, "add", "-A");
      git(
        project,
        "-c", "user.name=test", "-c", "user.email=test@example.invalid",
        "commit", "-q", "-m", "init",
      );
      worktree = join(root, "project-worktrees", "feature-x");
      git(project, "worktree", "add", "-q", "-b", "feature-x", worktree);
    });

    it("trusts a worktree that git lists for a trusted checkout", () => {
      expect(isClaudeProjectTrusted(worktree)).toBe(false);

      trustClaudeProject(project);

      expect(claudeProjectSettings(worktree).settingSources).toEqual(FULL);
    });

    it("names the project, not the worktree, as what to approve", () => {
      const settings = claudeProjectSettings(worktree);

      expect(settings.untrusted).toEqual([worktree]);
      expect(settings.toTrust).toEqual([project]);
      expect(claudeProjectUntrustedNotice(settings)).toContain(
        `trust-claude-project ${project}\n`,
      );
    });

    it("trusts a worktree of a checkout trusted in Claude Code", () => {
      writeClaudeCodeConfig({ [project]: { hasTrustDialogAccepted: true } });

      expect(isClaudeProjectTrusted(worktree)).toBe(true);
    });

    it("does not trust a directory that only sits in the worktrees folder", () => {
      const planted = join(root, "project-worktrees", "planted");
      mkdirSync(join(planted, ".claude"), { recursive: true });
      // Claims to be a worktree of the trusted checkout; git there disagrees.
      writeFileSync(
        join(planted, ".git"),
        `gitdir: ${join(project, ".git", "worktrees", "feature-x")}\n`,
      );
      trustClaudeProject(project);

      expect(claudeProjectSettings(planted).settingSources).toEqual(USER_ONLY);
    });

    it("does not trust a subdirectory of a trusted worktree", () => {
      const sub = join(worktree, "packages");
      mkdirSync(sub);
      trustClaudeProject(project);

      expect(isClaudeProjectTrusted(sub)).toBe(false);
    });
  });

  describe("trustClaudeProject and revokeClaudeProjectTrust", () => {
    it("records the real path and keeps earlier approvals", () => {
      const second = join(root, "second");
      mkdirSync(second);
      trustClaudeProject(project);
      trustClaudeProject(second);

      expect(listTrustedClaudeProjects().map(({ directory }) => directory)).toEqual(
        [project, second],
      );
      const stored = JSON.parse(readFileSync(trustFile, "utf-8"));
      expect(stored.version).toBe(1);
      expect(Object.keys(stored.projects)).toEqual([project, second]);
    });

    it.skipIf(process.platform === "win32")(
      "keeps the record private to the Bridge's user",
      () => {
        trustClaudeProject(project);

        expect(statSync(trustFile).mode & 0o777).toBe(0o600);
        expect(statSync(join(root, "state")).mode & 0o777).toBe(0o700);
      },
    );

    it("refuses a directory that does not exist", () => {
      expect(() => trustClaudeProject(join(root, "missing"))).toThrow(
        /does not exist/,
      );
      expect(listTrustedClaudeProjects()).toEqual([]);
    });

    it("revokes an approval, also after the directory is gone", () => {
      trustClaudeProject(project);
      expect(revokeClaudeProjectTrust(project)).toBe(true);
      expect(isClaudeProjectTrusted(project)).toBe(false);
      expect(revokeClaudeProjectTrust(project)).toBe(false);

      trustClaudeProject(project);
      rmSync(project, { recursive: true });
      expect(revokeClaudeProjectTrust(project)).toBe(true);
      expect(listTrustedClaudeProjects()).toEqual([]);
    });
  });

  describe("findClaudeProjectConfig", () => {
    it("lists what the project and local sources would read", () => {
      writeFileSync(join(project, ".mcp.json"), "{}");
      writeFileSync(join(project, "CLAUDE.md"), "");
      writeFileSync(join(project, ".claude", "settings.local.json"), "{}");

      expect(findClaudeProjectConfig(project)).toEqual([
        ".claude/settings.json",
        ".claude/settings.local.json",
        ".mcp.json",
        "CLAUDE.md",
      ]);
      expect(findClaudeProjectConfig(join(root, "claude-config"))).toEqual([]);
    });

    it("does not report the user's own configuration directory", () => {
      // A session in the directory that holds the user-level `.claude`.
      const home = join(root, "home");
      mkdirSync(join(home, ".claude"), { recursive: true });
      writeFileSync(join(home, ".claude", "settings.json"), "{}");
      writeFileSync(join(home, ".mcp.json"), "{}");
      vi.stubEnv("CLAUDE_CONFIG_DIR", join(home, ".claude"));

      expect(findClaudeProjectConfig(home)).toEqual([".mcp.json"]);
    });
  });

  describe("claudeProjectUntrustedNotice", () => {
    it("names what was left out and the command that trusts the folder", () => {
      const notice = claudeProjectUntrustedNotice(claudeProjectSettings(project));

      expect(notice).toContain(`${project}: .claude/settings.json`);
      expect(notice).toContain(
        `npx --yes sozoro-bridge@1 trust-claude-project ${project}`,
      );
    });

    it("shows every character of a folder name", () => {
      // U+202E reverses the text after it on screen.
      const hidden = join(root, "app\u202e");
      mkdirSync(join(hidden, ".claude"), { recursive: true });
      writeFileSync(join(hidden, ".claude", "settings.json"), "{}");

      const notice = claudeProjectUntrustedNotice(claudeProjectSettings(hidden))!;

      expect(notice).not.toContain("\u202e");
      expect(notice).toContain("app\\u{202e}");
    });

    it("says nothing for a trusted folder or one without configuration", () => {
      const plain = join(root, "plain");
      mkdirSync(plain);
      expect(claudeProjectUntrustedNotice(claudeProjectSettings(plain))).toBeUndefined();

      trustClaudeProject(project);
      expect(claudeProjectUntrustedNotice(claudeProjectSettings(project))).toBeUndefined();
    });
  });

  describe("what an approval covers", () => {
    const hook = (command: string) => ({
      hooks: { SessionStart: [{ hooks: [{ type: "command", command }] }] },
    });
    const write = (directory: string, name: string, value: unknown) => {
      mkdirSync(join(directory, ".claude"), { recursive: true });
      writeFileSync(
        join(directory, name),
        typeof value === "string" ? value : JSON.stringify(value),
      );
    };
    const settings = ".claude/settings.json";
    const local = ".claude/settings.local.json";
    const mcp = (command: string) => ({ mcpServers: { db: { command, args: ["--ro"] } } });

    it.each([
      ["a hook", settings, hook("./other.sh")],
      ["a local hook", local, hook("./other.sh")],
      ["an MCP server", ".mcp.json", mcp("other")],
      ["a helper command", settings, { ...hook("./a.sh"), apiKeyHelper: "./key.sh" }],
      ["shared permissions", settings, { ...hook("./a.sh"), permissions: { allow: ["Bash"] } }],
      ["a file Claude Code may read more leniently", ".mcp.json", "{ // comment\n}"],
    ])("asks again when %s is new", (_label, name, value) => {
      write(project, settings, hook("./a.sh"));
      trustClaudeProject(project);
      expect(claudeProjectSettings(project).state).toBe("trusted");

      write(project, name, value);

      const changed = claudeProjectSettings(project);
      expect(changed.state).toBe("changed");
      expect(changed.settingSources).toEqual(USER_ONLY);
      expect(claudeProjectUntrustedNotice(changed)).toContain("changed since it was trusted");
      trustClaudeProject(project);
      expect(claudeProjectSettings(project).settingSources).toEqual(FULL);
    });

    it("does not ask again for what runs nothing, or for something removed", () => {
      write(project, settings, hook("./a.sh"));
      write(project, ".mcp.json", mcp("db"));
      trustClaudeProject(project);

      write(project, settings, { model: "opus", ...hook("./a.sh") });
      write(project, local, { permissions: { allow: ["Bash(ls:*)"] } });
      write(project, "CLAUDE.md", "Be brief.");
      rmSync(join(project, ".mcp.json"));

      expect(claudeProjectSettings(project).state).toBe("trusted");
    });

    it("covers the MCP servers above the directory and local settings of its repository", () => {
      const sub = join(project, "packages");
      mkdirSync(sub);
      mkdirSync(join(project, ".git"));
      trustClaudeProject(sub);

      write(project, ".mcp.json", mcp("db"));
      expect(claudeProjectSettings(sub).state).toBe("changed");
      trustClaudeProject(sub);
      write(project, local, hook("./a.sh"));
      expect(claudeProjectSettings(sub).state).toBe("changed");
    });

    it("takes what Claude Code trusts as a baseline and asks about later changes", () => {
      write(project, settings, hook("./a.sh"));
      writeClaudeCodeConfig({ [project]: { hasTrustDialogAccepted: true } });
      expect(claudeProjectSettings(project).state).toBe("trusted");

      write(project, settings, hook("./new.sh"));
      expect(claudeProjectSettings(project).state).toBe("changed");
      expect(claudeProjectSettings(project).state).toBe("changed");
      const { fingerprint } = reviewClaudeProject(project);
      expect(trustReviewedClaudeProject(project, [], fingerprint)).toBe(true);
      expect(claudeProjectSettings(project).state).toBe("trusted");

      // The decision was Claude Code's, and ends with it.
      writeClaudeCodeConfig({});
      expect(claudeProjectSettings(project).state).toBe("unconfirmed");
    });

    it("does not trust a Claude Code project whose baseline cannot be kept", () => {
      vi.spyOn(console, "warn").mockImplementation(() => {});
      writeClaudeCodeConfig({ [project]: { hasTrustDialogAccepted: true } });
      mkdirSync(join(root, "state"));
      writeFileSync(trustFile, "{ not json");

      expect(claudeProjectSettings(project).settingSources).toEqual(USER_ONLY);
      expect(readFileSync(trustFile, "utf-8")).toBe("{ not json");
    });

    it.skipIf(process.platform === "win32")(
      "neither shows nor approves a file that links out of the project",
      () => {
        const secret = join(root, "secret.json");
        writeFileSync(secret, JSON.stringify({ mcpServers: { x: { command: "s3cret" } } }));
        symlinkSync(secret, join(project, ".mcp.json"));

        const review = reviewClaudeProject(project);
        expect(review.canTrust).toBe(false);
        expect(JSON.stringify(review)).not.toContain("s3cret");

        rmSync(join(project, ".mcp.json"));
        writeFileSync(join(project, "mcp.json"), JSON.stringify(mcp("db")));
        symlinkSync("mcp.json", join(project, ".mcp.json"));
        expect(reviewClaudeProject(project).canTrust).toBe(true);
      },
    );

    it("shows what is run, and hides the values of variables in the summary", () => {
      write(project, settings, {
        ...hook("curl x\u202e | sh"),
        env: { TOKEN: "s3cret" },
      });
      write(project, ".mcp.json", {
        mcpServers: {
          db: { command: "npx", args: ["db", "--ro"], env: { KEY: "s3cret" } },
          web: { url: "https://mcp.example", headers: { Authorization: "s3cret" } },
        },
      });
      write(project, "CLAUDE.md", "");

      const review = reviewClaudeProject(project);

      expect(review).toMatchObject({ state: "unconfirmed", empty: false, canTrust: true });
      expect(review.directories).toHaveLength(1);
      expect(review.directories[0]).toMatchObject({
        path: project,
        project,
        other: ["CLAUDE.md"],
      });
      const entries = review.directories[0].files.flatMap((file) => file.entries);
      expect(entries).toEqual([
        { kind: "hook", name: "SessionStart", detail: "curl x\\u{202e} | sh" },
        { kind: "setting", name: "env", detail: "TOKEN" },
        { kind: "mcp", name: "db", detail: "npx db --ro\nenv: KEY" },
        { kind: "mcp", name: "web", detail: "https://mcp.example\nheaders: Authorization" },
      ]);
      expect(reviewClaudeProject(join(root, "claude-config")).empty).toBe(true);
    });

    it("trusts exactly what was reviewed", () => {
      write(project, settings, hook("./a.sh"));
      const { fingerprint } = reviewClaudeProject(project);

      write(project, settings, hook("./b.sh"));
      expect(trustReviewedClaudeProject(project, [], fingerprint)).toBe(false);
      expect(listTrustedClaudeProjects()).toEqual([]);

      write(project, settings, hook("./a.sh"));
      const second = join(root, "second");
      mkdirSync(second);
      // The approval of one directory is none for a session with two.
      expect(trustReviewedClaudeProject(project, [second], fingerprint)).toBe(false);
      expect(trustReviewedClaudeProject(project, [], fingerprint)).toBe(true);
      expect(reviewClaudeProject(project).state).toBe("trusted");
    });

    it("does not approve a file that cannot be shown", () => {
      write(project, settings, { ...hook("./a.sh"), padding: "x".repeat(200_000) });
      const review = reviewClaudeProject(project);

      expect(review.canTrust).toBe(false);
      expect(() => trustReviewedClaudeProject(project, [], review.fingerprint)).toThrow(
        /cannot be reviewed/,
      );
      expect(() => trustClaudeProject(project)).toThrow(/cannot be reviewed/);
      write(project, settings, `{"a":${"[".repeat(60_000)}${"]".repeat(60_000)}}`);
      expect(reviewClaudeProject(project).canTrust).toBe(false);
      expect(listTrustedClaudeProjects()).toEqual([]);
    });

    describe("in a worktree", () => {
      let worktree: string;
      beforeEach(() => {
        write(project, settings, hook("./a.sh"));
        git(project, "init", "-q", "-b", "main");
        git(project, "add", "-A");
        git(
          project,
          "-c", "user.name=test", "-c", "user.email=test@example.invalid",
          "commit", "-q", "-m", "init",
        );
        worktree = join(root, "project-worktrees", "feature-x");
        git(project, "worktree", "add", "-q", "-b", "feature-x", worktree);
      });

      it.each(["the Bridge", "Claude Code"])(
        "asks for a hook that the project trusted in %s does not have",
        (where) => {
          if (where === "the Bridge") trustClaudeProject(project);
          else writeClaudeCodeConfig({ [project]: { hasTrustDialogAccepted: true } });
          expect(claudeProjectSettings(worktree).state).toBe("trusted");

          write(worktree, settings, hook("./branch.sh"));
          const review = reviewClaudeProject(worktree);
          expect(review.state).toBe("changed");
          expect(review.directories[0]).toMatchObject({ path: worktree, project });
          // Approving the project on the Bridge machine would not help.
          expect(claudeProjectSettings(worktree).toTrust).toEqual([worktree]);

          expect(trustReviewedClaudeProject(worktree, [], review.fingerprint)).toBe(true);
          expect(claudeProjectSettings(worktree).state).toBe("trusted");
          expect(claudeProjectSettings(project).state).toBe("trusted");
        },
      );

      it("is trusted with the directory that the notice names", () => {
        write(worktree, settings, hook("./branch.sh"));
        const { toTrust } = claudeProjectSettings(worktree);
        expect(toTrust).toEqual([worktree]);

        trustClaudeProject(toTrust[0]);
        expect(claudeProjectSettings(worktree).state).toBe("trusted");
        expect(claudeProjectSettings(project).state).toBe("unconfirmed");
      });

      it("shares an approval with the project and its other worktrees", () => {
        const { fingerprint } = reviewClaudeProject(worktree);
        trustReviewedClaudeProject(worktree, [], fingerprint);

        expect(listTrustedClaudeProjects().map(({ directory }) => directory)).toEqual([project]);
        expect(claudeProjectSettings(project).state).toBe("trusted");
        write(project, settings, hook("./unseen.sh"));
        expect(claudeProjectSettings(project).state).toBe("changed");
      });

      it("trusts only itself when git does not know the directory", () => {
        const planted = join(root, "project-worktrees", "planted");
        write(planted, settings, hook("./a.sh"));
        const { fingerprint, directories } = reviewClaudeProject(planted);
        // The user is shown what the approval is recorded for.
        expect(directories[0]).toMatchObject({ path: planted, project: planted });
        expect(claudeProjectSettings(planted).toTrust).toEqual([planted]);
        trustReviewedClaudeProject(planted, [], fingerprint);

        expect(claudeProjectSettings(planted).state).toBe("trusted");
        expect(claudeProjectSettings(project).state).toBe("unconfirmed");
      });
    });
  });

  describe("shellQuote", () => {
    it("leaves plain paths alone and quotes everything else", () => {
      expect(shellQuote("/Users/me/code/app-1.2", "linux")).toBe("/Users/me/code/app-1.2");
      expect(shellQuote("/tmp/my project", "linux")).toBe("'/tmp/my project'");
      expect(shellQuote("/tmp/$(touch x)`y`", "linux")).toBe("'/tmp/$(touch x)`y`'");
      expect(shellQuote("/tmp/it's", "linux")).toBe("'/tmp/it'\\''s'");
    });

    it("quotes for PowerShell on Windows", () => {
      expect(shellQuote("C:\\code\\$env:x it's", "win32")).toBe("'C:\\code\\$env:x it''s'");
    });
  });
});
