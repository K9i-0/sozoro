import { existsSync } from "node:fs";
import { join } from "node:path";
import { createInterface } from "node:readline/promises";
import { getWorktreeConfig, resolveProject, type WorktreeConfig } from "./worktree.js";
import {
  approveHooks,
  canonicalPath,
  hookTrust,
  hookTrustPath,
  printableHook,
  revokeHooks,
  type HookTrust,
} from "./worktree-hook-trust.js";

export interface TrustHooksOptions {
  /** Directory that holds the `.gtrconfig`. Defaults to the current one. */
  projectPath?: string;
  /** Approve without asking, for use without a terminal. */
  yes?: boolean;
  revoke?: boolean;
}

async function askOnTerminal(question: string): Promise<string> {
  const rl = createInterface({ input: process.stdin, output: process.stdout });
  try {
    return await rl.question(question);
  } finally {
    rl.close();
  }
}

/** What the Bridge finds when it creates or removes a worktree of [path]. */
function bridgeLookup(path: string, config: WorktreeConfig): HookTrust {
  return hookTrust(resolveProject(path), config);
}

/**
 * `sozoro-bridge trust-hooks`: show what the Bridge takes from a project's
 * `.gtrconfig` and `.worktreeinclude`, exactly as it would use it, and record
 * the approval of the person at this machine. [ask] is undefined when there is no terminal to ask
 * on. [lookup] is the Bridge's own check, used to confirm the record.
 */
export async function runTrustHooksCommand(
  opts: TrustHooksOptions,
  ask: ((question: string) => Promise<string>) | undefined = process.stdin.isTTY
    ? askOnTerminal
    : undefined,
  lookup: (path: string, config: WorktreeConfig) => HookTrust = bridgeLookup,
): Promise<number> {
  const given = opts.projectPath ?? process.cwd();
  if (!existsSync(given)) {
    console.error(`ERROR: ${given} does not exist.`);
    return 1;
  }
  // The name the Bridge also uses, however the path was typed.
  const projectPath = canonicalPath(given);
  const file = hookTrustPath();

  if (opts.revoke) {
    console.log(
      revokeHooks(projectPath, file)
        ? `Approval removed. The Bridge no longer runs the .gtrconfig hooks of ${projectPath}.`
        : `No approval is recorded for ${projectPath}.`,
    );
    return 0;
  }

  const config = getWorktreeConfig(projectPath);
  const { copy, hook, worktreeInclude } = config;
  if (hook.postCreate.length + hook.preRemove.length === 0) {
    console.log(
      `${join(projectPath, ".gtrconfig")} has no postCreate or preRemove hooks. Nothing to approve.`,
    );
    return 0;
  }

  console.log(`Hooks in ${join(projectPath, ".gtrconfig")}:\n`);
  for (const cmd of hook.postCreate) console.log(`  postCreate  ${printableHook(cmd)}`);
  for (const cmd of hook.preRemove) console.log(`  preRemove   ${printableHook(cmd)}`);
  const copyRules = (["include", "exclude", "includeDirs", "excludeDirs"] as const).flatMap(
    (key) => copy[key].map((pattern) => `  ${key.padEnd(11)} ${printableHook(pattern)}`),
  );
  if (copyRules.length > 0) {
    console.log("\nCopy rules, applied to a new worktree before its postCreate hooks run:\n");
    for (const rule of copyRules) console.log(rule);
  }
  if (worktreeInclude.length > 0) {
    console.log(
      "\nPatterns in .worktreeinclude. Git-ignored files that match are copied to a\n" +
        "new worktree before its postCreate hooks run:\n",
    );
    for (const pattern of worktreeInclude) console.log(`  ${printableHook(pattern)}`);
  }
  console.log(
    "\nOnce approved, the Bridge does this as your user without asking again. In\n" +
      "every new worktree of this project, including worktrees created for agents,\n" +
      "bots and resumed sessions, it copies what the copy rules and patterns name\n" +
      "from this directory, uncommitted and git-ignored files included, and then\n" +
      "runs the postCreate commands. Before it removes a worktree it runs the\n" +
      "preRemove commands. The approval covers the lines above, not the contents\n" +
      "of the files that are copied or that the commands run. Any change to these\n" +
      "commands, copy rules or patterns needs a new approval.\n",
  );

  if (lookup(given, config) === "approved") {
    console.log("These commands, copy rules and patterns are already approved.");
    return 0;
  }
  if (!opts.yes) {
    if (!ask) {
      console.error(
        "ERROR: No terminal to confirm on. Read the lines above, then pass --yes to approve them.",
      );
      return 1;
    }
    const answer = await ask("Approve these commands, copy rules and patterns? [y/N] ");
    if (!/^y(es)?$/i.test(answer.trim())) {
      console.log("Not approved.");
      return 1;
    }
  }
  approveHooks(projectPath, config, file);
  // Never report an approval the Bridge would not find for this directory.
  if (lookup(given, config) !== "approved") {
    revokeHooks(projectPath, file);
    console.error(
      `ERROR: Not approved. The approval was recorded for ${projectPath}, but the Bridge ` +
        `would not find it when it uses ${given}, so it was removed again. Run this command ` +
        "as the user that runs the Bridge, with the path shown in the Bridge's notice.",
    );
    return 1;
  }
  console.log(`Approved for ${projectPath}. Recorded in ${file}.`);
  return 0;
}
