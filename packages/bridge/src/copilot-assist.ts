import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { stringOr } from "./acp-protocol.js";
import type { AcpSettings } from "./acp-provider.js";
import { copilotBin, copilotEnv } from "./copilot-cli.js";
import { COPILOT_CLI_NOT_FOUND_MESSAGE } from "./copilot-process.js";
import { copilotServerRequest } from "./copilot-server.js";

const TIMEOUT_MS = 2 * 60_000;

/** The levels that are enough for a one-line answer, cheapest first. */
const LIGHT_EFFORTS = ["none", "minimal", "low"];

/** Models differ in the levels they accept, and `auto` accepts none. */
export function lightestCopilotEffort(levels: readonly string[]): string | undefined {
  return LIGHT_EFFORTS.find((level) => levels.includes(level));
}

export interface CopilotAskOptions {
  model?: string;
  effort?: string;
}

/** Cheap and quick, and good enough for a short name. */
const NAMING_MODEL = { model: "gpt-6-luna", effort: "low" };

/** For naming a session. Not every account has the cheap model. */
export function copilotNamingOptions(
  { models, model, thoughtLevels }: Pick<AcpSettings, "models" | "model" | "thoughtLevels">,
): CopilotAskOptions {
  return models.some(({ id }) => id === NAMING_MODEL.model)
    ? NAMING_MODEL
    : { model, effort: lightestCopilotEffort(thoughtLevels) };
}

function run(cwd: string, sessionId: string, prompt: string, options: CopilotAskOptions): Promise<string> {
  const { model, effort } = options;
  return new Promise((resolve, reject) => {
    const child = execFile(
      copilotBin(),
      [
        "--session-id", sessionId,
        ...(model ? ["--model", model] : []),
        ...(effort ? ["--effort", effort] : []),
        "--silent",
        "--no-custom-instructions",
        "--no-ask-user",
        "--disable-builtin-mcps",
        // An empty list: no tools, so nothing in the prompt can make it act.
        "--available-tools", "",
      ],
      {
        cwd,
        env: copilotEnv(process.env),
        timeout: TIMEOUT_MS,
        // execFile waits for exit after signalling, even after its timeout.
        killSignal: "SIGKILL",
        maxBuffer: 1024 * 1024,
      },
      (err, stdout, stderr) => {
        if (!err) return resolve(stdout);
        if (err.code === "ENOENT") return reject(new Error(COPILOT_CLI_NOT_FOUND_MESSAGE));
        const reason = err.killed
          ? "it did not answer in time"
          : stderr.split("\n").map((line) => line.trim()).find(Boolean) ?? `it exited with ${err.code}`;
        reject(new Error(`GitHub Copilot could not answer: ${reason}`));
      },
    );
    // The error of the process says more than a closed pipe.
    child.stdin?.on("error", () => {});
    // With `-p` the CLI ignores its input, and an argument has a size limit.
    child.stdin?.end(prompt);
  });
}

async function deleteSession(sessionId: string): Promise<void> {
  const { success, error } = await copilotServerRequest("session.delete", { sessionId });
  if (success === false) throw new Error(stringOr(error, "the CLI refused"));
}

/**
 * One answer without tools, from a process of its own. The CLI stores every
 * conversation, so this one is deleted afterwards: it would show up among the
 * user's sessions. The empty folder keeps the project's settings out of it.
 */
export async function askCopilotOnce(prompt: string, options: CopilotAskOptions = {}): Promise<string> {
  const cwd = await mkdtemp(join(tmpdir(), "sozoro-copilot-"));
  const sessionId = randomUUID();
  try {
    return await run(cwd, sessionId, prompt, options);
  } finally {
    await deleteSession(sessionId).catch((err: unknown) => {
      // Also when the CLI stopped before it stored anything.
      console.warn(`[copilot] Could not delete a one-off session: ${err instanceof Error ? err.message : err}`);
    });
    await rm(cwd, { recursive: true, force: true }).catch(() => {});
  }
}
