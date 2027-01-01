/** What keeps the Bridge from restarting without an interruption. */
export interface BridgeWork {
  /** Sessions with a running turn, or a goal that starts the next one. */
  working: number;
  /** Sessions that wait for an approval or an answer of the user. */
  waitingForUser: number;
  /** Idle sessions with a queued message, or a reply between agents. */
  pendingMessages: number;
  /** Idle sessions with background tasks. */
  backgroundTasks: number;
  /** Idle sessions that go on by themselves later (a self-paced `/loop`). */
  wakeUps: number;
  /** Requests of an app that must not stop halfway, and file uploads. */
  requests: number;
  /** Bots that are answering, in a call or running a script. */
  bots: number;
  /** Terminals with a running shell. */
  terminals: number;
}

export interface IdleRestartStatus {
  requestedAt: number;
  /** When the Bridge restarts even if something is still running. */
  deadline?: number;
  work: BridgeWork;
}

export const NO_WORK: Readonly<BridgeWork> = {
  working: 0,
  waitingForUser: 0,
  pendingMessages: 0,
  backgroundTasks: 0,
  wakeUps: 0,
  requests: 0,
  bots: 0,
  terminals: 0,
};

export function isIdle(work: BridgeWork): boolean {
  return Object.values(work).every((count) => count === 0);
}

const CHECK_INTERVAL_MS = 1_000;
/**
 * How long the Bridge has to be idle. Between two turns, for example when an
 * agent answers another one, nothing runs for a moment.
 */
export const QUIET_MS = 5_000;

/** Restarts the Bridge at a moment when nothing is running. */
export class IdleRestart {
  private timer?: ReturnType<typeof setInterval>;
  private request?: { requestedAt: number; deadline?: number };
  private idleSince?: number;

  constructor(
    private readonly readWork: () => BridgeWork,
    private readonly restart: () => void,
  ) {}

  /** A second request replaces the time limit of the first one. */
  start(maxWaitMs?: number): IdleRestartStatus {
    const now = Date.now();
    this.request = {
      requestedAt: this.request?.requestedAt ?? now,
      ...(maxWaitMs === undefined ? {} : { deadline: now + maxWaitMs }),
    };
    this.timer ??= setInterval(() => this.check(), CHECK_INTERVAL_MS);
    return this.status()!;
  }

  cancel(): boolean {
    const pending = this.request !== undefined;
    clearInterval(this.timer);
    this.timer = undefined;
    this.request = undefined;
    this.idleSince = undefined;
    return pending;
  }

  status(): IdleRestartStatus | undefined {
    return this.request && { ...this.request, work: this.readWork() };
  }

  private check(): void {
    const now = Date.now();
    const work = this.readWork();
    if (isIdle(work)) this.idleSince ??= now;
    else this.idleSince = undefined;
    const quiet =
      this.idleSince !== undefined && now - this.idleSince >= QUIET_MS;
    const late =
      this.request?.deadline !== undefined && now >= this.request.deadline;
    if (!quiet && !late) return;
    console.log(
      quiet
        ? "[bridge] Nothing is running: restarting as requested"
        : `[bridge] Waited long enough: restarting while something is running (${JSON.stringify(work)})`,
    );
    this.cancel();
    this.restart();
  }
}
