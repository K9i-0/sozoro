import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import type { Provider } from "./parser.js";
import { getStagedDiff } from "./git-operations.js";
import {
  getCodexAssistModel,
  getCodexAssistReasoningConfig,
} from "./codex-assist.js";
import { askCopilotOnce } from "./copilot-assist.js";
import { currentGitBranch } from "./git-project-state.js";

const COMMIT_MESSAGE_PROMPT =
  "Write a single Conventional Commits message in English for the staged changes below. Output only the commit message, with no quotes or explanation.";

// The staged diff is what the helper reads, and a line in it can ask for more
// than a commit message. The answer is committed, and often pushed, before
// anyone sees it. So the Claude and Codex helpers get what the Copilot one
// has: no tools and an empty temporary folder, so that nothing in the diff or
// in the project can make them act.

/** `claude -p` without tools, MCP servers or the settings of a folder. */
const CLAUDE_ISOLATION_ARGS = [
  // An empty list: no built-in tools. It does not cover MCP tools.
  "--tools", "",
  "--disallowedTools", "mcp__*",
  "--strict-mcp-config",
  // The folder is empty, but the folders above it are not the Bridge's.
  "--setting-sources", "user",
  // The user's own default can be a mode that approves by itself.
  "--permission-mode", "default",
];

const CLAUDE_ISOLATION_ENV = {
  // No instruction files either, as for Copilot.
  CLAUDE_CODE_DISABLE_CLAUDE_MDS: "1",
  // The conversation would be kept under a folder that is gone by then.
  CLAUDE_CODE_SKIP_PROMPT_HISTORY: "1",
};

/**
 * The Codex features that give the model a tool or run something by
 * themselves: the ones a Bot's summary thread turns off in `codex-process.ts`.
 */
const CODEX_TOOL_FEATURES = [
  "shell_tool", "unified_exec", "hooks", "apps", "plugins", "computer_use",
  "browser_use", "multi_agent", "multi_agent_v2", "image_generation",
  "view_image", "goals", "memories", "code_mode", "in_app_browser",
  "remote_plugin", "skill_mcp_dependency_install", "default_mode_request_user_input",
];

/** `codex exec` without tools, outside a repository, and not kept as a session. */
const CODEX_ISOLATION_ARGS = [
  "--ignore-user-config", // Do not inherit user-configured MCP servers.
  "--ephemeral",
  "--skip-git-repo-check",
  // Not the user's default: that can be full access.
  "--sandbox", "read-only",
  ...CODEX_TOOL_FEATURES.flatMap((feature) => ["-c", `features.${feature}=false`]),
  "-c", 'web_search="disabled"',
];

export interface GitAssistOptions {
  provider: Provider;
  projectPath: string;
  model?: string;
  /** Used for GitHub Copilot only. */
  effort?: string;
}

export async function generateCommitMessage(options: GitAssistOptions): Promise<string> {
  const diff = getStagedDiff(options.projectPath).trim();
  if (!diff) {
    throw new Error("Nothing to commit: no files are staged");
  }

  const cwd = resolve(options.projectPath);
  const branch = currentGitBranch(cwd);
  const output = await askForCommitMessage(diff, options);
  // The caller commits what is staged now, which another client can have changed.
  if (getStagedDiff(options.projectPath).trim() !== diff || currentGitBranch(cwd) !== branch) {
    throw new Error("The staged changes or the branch changed while the message was written. Try again.");
  }

  const message = output
    .split("\n")
    .map((line) => line.trim())
    .find(Boolean);
  if (!message) {
    throw new Error("Commit message generation returned empty output");
  }
  return message;
}

function askForCommitMessage(
  diff: string,
  { provider, model, effort }: GitAssistOptions,
): string | Promise<string> {
  if (provider === "copilot") {
    return askCopilotOnce(`${COMMIT_MESSAGE_PROMPT}\n\n${diff}`, { model, effort });
  }
  // The helper never runs in the project: it gets an empty folder of its own.
  const cwd = mkdtempSync(join(tmpdir(), "ccpocket-git-assist-"));
  try {
    return provider === "codex"
      ? runCodexCommitAssist(cwd, diff)
      : runClaudeCommitAssist(cwd, diff, model);
  } finally {
    rmSync(cwd, { recursive: true, force: true });
  }
}

function runClaudeCommitAssist(cwd: string, diff: string, model?: string): string {
  return execFileSync(
    "claude",
    [
      "-p",
      ...CLAUDE_ISOLATION_ARGS,
      ...(model ? ["--model", model] : []),
      // After an option that takes one value: a list option would take it as its own.
      COMMIT_MESSAGE_PROMPT,
    ],
    {
      cwd,
      encoding: "utf-8",
      env: { ...process.env, ...CLAUDE_ISOLATION_ENV },
      input: diff,
      maxBuffer: 1024 * 1024,
    },
  );
}

function runCodexCommitAssist(cwd: string, diff: string): string {
  // Codex writes its answer here when it is done; until then the folder is empty.
  const outputPath = join(cwd, "last-message.txt");
  execFileSync(
    "codex",
    [
      "exec",
      ...CODEX_ISOLATION_ARGS,
      "-m",
      getCodexAssistModel(),
      "-c",
      getCodexAssistReasoningConfig(),
      "-o",
      outputPath,
      "-",
    ],
    {
      cwd,
      encoding: "utf-8",
      input: `${COMMIT_MESSAGE_PROMPT}\n\n${diff}`,
      maxBuffer: 1024 * 1024,
    },
  );
  return readFileSync(outputPath, "utf-8");
}
