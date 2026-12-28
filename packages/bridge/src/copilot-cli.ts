import { execFile } from "node:child_process";
import { readBrandEnv } from "./env.js";

/** The executable to spawn. Only the Bridge's own environment can change it. */
export function copilotBin(env: NodeJS.ProcessEnv = process.env): string {
  return readBrandEnv("COPILOT_BIN", env)?.trim() || "copilot";
}

/** Tells GitHub's `copilot` from the unrelated CLI AWS ships under that name. */
export function speaksCopilotAcp(help: string): boolean {
  return /(^|\s)--acp\b/.test(help);
}

export function isCopilotCliAvailable(bin = copilotBin()): Promise<boolean> {
  return new Promise((resolve) => {
    execFile(bin, ["--help"], { timeout: 10_000 }, (err, stdout) =>
      resolve(!err && speaksCopilotAcp(stdout)),
    );
  });
}

/** Copilot signs in with these when they are set, before its own login. */
const LOGIN_NAMES = new Set(["GH_TOKEN", "GITHUB_TOKEN", "GH_HOST"]);

/**
 * The environment Copilot is started with. The account stays the one the
 * Bridge sees, also when a project sets a token of its own (`COPILOT_*` is
 * covered by session-shell-env.ts).
 *
 * `COPILOT_ALLOW_ALL` is never passed on: with it Copilot runs every tool
 * without asking, yet reports the approvals as "off".
 */
export function copilotEnv(
  sessionEnv: NodeJS.ProcessEnv,
  bridgeEnv: NodeJS.ProcessEnv = process.env,
): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = {};
  for (const [name, value] of Object.entries(sessionEnv)) {
    if (!LOGIN_NAMES.has(name.toUpperCase())) env[name] = value;
  }
  for (const [name, value] of Object.entries(bridgeEnv)) {
    if (LOGIN_NAMES.has(name.toUpperCase())) env[name] = value;
  }
  for (const name of Object.keys(env)) {
    if (name.toUpperCase() === "COPILOT_ALLOW_ALL") delete env[name];
  }
  return env;
}
