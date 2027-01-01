import { isIdle, type BridgeWork, type IdleRestartStatus } from "./idle-restart.js";
import { callLocalAdmin } from "./qr-command.js";

export interface RestartCommandOptions {
  whenIdle?: boolean;
  /** Minutes, as typed. */
  maxWait?: string;
  status?: boolean;
  cancel?: boolean;
}

const LABELS: Record<keyof BridgeWork, [one: string, many: string]> = {
  working: ["agent is working", "agents are working"],
  waitingForUser: ["agent waits for you", "agents wait for you"],
  pendingMessages: ["chat has a pending message", "chats have pending messages"],
  backgroundTasks: ["chat has background tasks", "chats have background tasks"],
  wakeUps: ["chat continues later by itself (/loop)", "chats continue later by themselves (/loop)"],
  requests: ["request of the app is in progress", "requests of the app are in progress"],
  bots: ["bot task is running", "bot tasks are running"],
  terminals: ["terminal is open", "terminals are open"],
};

function describePending(pending: IdleRestartStatus): string {
  const lines = (Object.keys(LABELS) as (keyof BridgeWork)[])
    .filter((key) => pending.work[key] > 0)
    .map((key) => {
      const count = pending.work[key];
      return `  ${count} ${LABELS[key][count === 1 ? 0 : 1]}`;
    });
  return [
    isIdle(pending.work)
      ? "The Bridge restarts in a few seconds."
      : "The Bridge restarts when nothing is running. Right now:",
    ...lines,
    ...(pending.deadline === undefined
      ? []
      : [`At the latest: ${new Date(pending.deadline).toLocaleString()}`]),
  ].join("\n");
}

/** `sozoro-bridge restart`: restart the Bridge running on this machine. */
export async function runRestartCommand(
  port: number,
  options: RestartCommandOptions,
): Promise<number> {
  const fail = (message: string): number => {
    console.error(`ERROR: ${message}`);
    return 1;
  };
  const maxWaitMinutes =
    options.maxWait === undefined ? undefined : Number(options.maxWait);
  if (maxWaitMinutes !== undefined && !options.whenIdle) {
    return fail("--max-wait needs --when-idle.");
  }
  if (options.maxWait !== undefined && !(maxWaitMinutes! > 0)) {
    return fail("--max-wait needs a number of minutes.");
  }

  const call = async (
    ...args: Parameters<typeof callLocalAdmin>
  ): Promise<Awaited<ReturnType<typeof callLocalAdmin>> | string> => {
    let result: Awaited<ReturnType<typeof callLocalAdmin>>;
    try {
      result = await callLocalAdmin(...args);
    } catch {
      return `No Bridge answers on port ${port}.`;
    }
    const { status, body } = result;
    if (status < 300) return result;
    if (status === 404) return "The running Bridge is too old for this command.";
    if (status === 403) return "The Bridge runs as another user.";
    if (body.error === "not_supervised") {
      return "Nothing would start this Bridge again. Restart it where you started it.";
    }
    if (status === 400) return "The running Bridge does not accept this time limit.";
    return `The Bridge answered with ${status}.`;
  };

  if (options.cancel) {
    const result = await call(port, "POST", "/admin/restart/cancel");
    if (typeof result === "string") return fail(result);
    console.log(
      result.body.canceled ? "The restart was canceled." : "No restart is waiting.",
    );
    return 0;
  }
  if (options.status || options.whenIdle) {
    // Bridges before this command would ignore the body and restart at once.
    const current = await call(port, "GET", "/admin/restart");
    if (typeof current === "string") return fail(current);
    if (options.status) {
      const pending = current.body.pending as IdleRestartStatus | null;
      console.log(pending ? describePending(pending) : "No restart is waiting.");
      return 0;
    }
  }
  const result = await call(
    port,
    "POST",
    "/admin/restart",
    options.whenIdle ? { whenIdle: true, maxWaitMinutes } : undefined,
  );
  if (typeof result === "string") return fail(result);
  console.log(
    options.whenIdle
      ? describePending(result.body.pending as IdleRestartStatus)
      : "The Bridge is restarting.",
  );
  return 0;
}
