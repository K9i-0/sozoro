import { statSync } from "node:fs";
import { readClaudeProjectConfig } from "./claude-project-config.js";
import {
  TRUST_CLAUDE_PROJECT_COMMAND,
  claudeProjectTrustFile,
  findClaudeProjectConfig,
  listTrustedClaudeProjects,
  revokeClaudeProjectTrust,
  shellQuote,
  trustClaudeProject,
} from "./claude-project-trust.js";

export interface TrustClaudeProjectOptions {
  directories: string[];
  revoke: boolean;
  list: boolean;
}

const USAGE =
  `Usage: sozoro-bridge ${TRUST_CLAUDE_PROJECT_COMMAND} <directory> [--revoke]\n` +
  `       sozoro-bridge ${TRUST_CLAUDE_PROJECT_COMMAND} --list`;

/**
 * `sozoro-bridge trust-claude-project`: approve, revoke or list the
 * directories whose own Claude configuration the Bridge lets Claude Code
 * load. Runs on the Bridge machine as the Bridge's user; a running Bridge
 * picks the change up at the next session start.
 */
export function runTrustClaudeProjectCommand(
  options: TrustClaudeProjectOptions,
  file = claudeProjectTrustFile(),
): number {
  if (options.list) {
    const trusted = listTrustedClaudeProjects(file);
    if (trusted.length === 0) {
      console.log("No directory is trusted for Claude project settings.");
    }
    for (const { directory, trustedAt } of trusted) {
      console.log(trustedAt ? `${directory}  (since ${trustedAt})` : directory);
    }
    return 0;
  }

  if (options.directories.length !== 1) {
    console.error(`ERROR: Name exactly one directory.\n${USAGE}`);
    return 1;
  }
  const [directory] = options.directories;

  if (options.revoke) {
    if (!revokeClaudeProjectTrust(directory, file)) {
      console.error(`ERROR: ${directory} is not in ${file}.`);
      return 1;
    }
    console.log(
      `No longer trusted: ${directory}\nClaude sessions started there from now on use your user-level Claude settings only.\n` +
        "If you also trusted it in Claude Code itself, withdraw that in ~/.claude.json as well.",
    );
    return 0;
  }

  let isDirectory = false;
  try {
    isDirectory = statSync(directory).isDirectory();
  } catch {
    // Reported below.
  }
  if (!isDirectory) {
    console.error(`ERROR: ${directory} is not a directory.`);
    return 1;
  }

  const real = trustClaudeProject(directory, file);
  const found = findClaudeProjectConfig(real);
  const entries = readClaudeProjectConfig(real)
    .flatMap((file) =>
      file.entries.map(
        ({ kind, name, detail }) => `  ${kind} ${name}: ${detail.replaceAll("\n", "; ")}\n`,
      ),
    )
    .join("");
  console.log(
    `Trusted for Claude project settings: ${real}\n\n` +
      "Claude sessions that the Bridge starts in this directory, or in a worktree the Bridge\n" +
      "creates for it, now load its own Claude configuration. Hooks in its settings files and\n" +
      "MCP servers in its .mcp.json run commands on this machine when a session starts.\n\n" +
      (found.length > 0
        ? `Present now: ${found.join(", ")}\n`
        : "It has no Claude configuration at the moment.\n") +
      entries +
      "The approval covers these hooks, MCP servers and settings. When they change, the Bridge\n" +
      "stops loading them until you approve them again. Scripts they start are not compared.\n" +
      "Claude Code also reads .mcp.json, CLAUDE.md and rules from the directories above it.\n" +
      "Subdirectories are not covered; trust each directory you start sessions in.\n" +
      "This applies to sessions started from now on.\n\n" +
      `Undo: sozoro-bridge ${TRUST_CLAUDE_PROJECT_COMMAND} --revoke ${shellQuote(real)}`,
  );
  return 0;
}
