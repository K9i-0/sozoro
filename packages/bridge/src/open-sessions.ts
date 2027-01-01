import { mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { parseClientMessage } from "./parser.js";
import type { SessionManager } from "./session.js";
import type { ResumeClientMessage } from "./websocket/shared.js";

export class OpenSessions {
  private lastSaved?: string;

  constructor(private readonly file: string) {}

  static forPort(port: number): OpenSessions {
    return new OpenSessions(join(homedir(), ".ccpocket", `open-sessions-${port}.json`));
  }

  // Never persist prompts, pending approvals or queues.
  save(manager: SessionManager, sessions = manager.list()): void {
    const file = this.file;
    try {
      const requests = [];
      for (const s of sessions) {
        const session = manager.get(s.id);
        if (!s.claudeSessionId || !session || session.launchedBy === "bot") continue;
        const claude = s.claudeSettings;
        requests.push({
          type: "resume_session",
          sessionId: s.claudeSessionId,
          projectPath: s.projectPath,
          provider: s.provider,
          additionalWritableRoots: session.additionalRoots,
          ...(s.provider === "codex" ? {
            ...s.codexSettings,
            workspaceNetworkOptIn: s.codexSettings?.networkAccessEnabled,
            planMode: s.planMode,
          } : {
            permissionMode: s.permissionMode,
            model: claude?.model ?? s.model,
            effort: claude?.effort,
            claudeFastMode: claude?.fastMode,
            claudeUltracode: claude?.ultracode,
            sandboxMode: s.sandboxEnabled == null ? undefined : s.sandboxEnabled ? "on" : "off",
          }),
        });
      }
      const data = JSON.stringify(requests);
      if (data === this.lastSaved) return;
      if (!requests.length) {
        rmSync(file, { force: true });
        this.lastSaved = data;
        return;
      }
      mkdirSync(dirname(file), { recursive: true });
      const temp = `${file}.${process.pid}.tmp`;
      writeFileSync(temp, data, { mode: 0o600, flag: "wx" });
      renameSync(temp, file);
      this.lastSaved = data;
    } catch (error) {
      console.warn("[bridge] Could not save open sessions:", error);
    }
  }

  async restore(
    resume: (request: ResumeClientMessage) => Promise<void>,
  ): Promise<void> {
    try {
      const data = readFileSync(this.file, "utf8");
      const entries: unknown = JSON.parse(data);
      if (!Array.isArray(entries)) return;
      const seen = new Set<string>();
      const pending: ResumeClientMessage[] = [];
      for (const entry of entries) {
        const msg = parseClientMessage(JSON.stringify(entry));
        if (msg?.type !== "resume_session" || !msg.provider || !msg.sessionId || msg.forkSession) continue;
        const key = `${msg.provider}:${msg.sessionId}`;
        if (seen.has(key)) continue;
        seen.add(key);
        pending.push(msg);
      }
      // Limit concurrent provider startups without delaying the listening socket.
      async function restoreNext(): Promise<void> {
        for (let request; (request = pending.shift());) {
          try {
            await resume(request);
          } catch (error) {
            console.warn("[bridge] Could not restore session:", error);
          }
        }
      }
      await Promise.all(Array.from({ length: Math.min(3, pending.length) }, restoreNext));
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ENOENT") {
        console.warn("[bridge] Could not read open sessions:", error);
      }
    }
  }
}
