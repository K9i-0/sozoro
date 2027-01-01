import { randomUUID } from "node:crypto";
import { mkdirSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { z } from "zod";
import { atomicWrite } from "../bots/store.js";

const endpoint = z.object({ projectId: z.string().min(1), roots: z.array(z.string()).nonempty() });
const grants = z.array(z.object({ id: z.string().uuid(), source: endpoint, target: endpoint }));
type Grant = z.infer<typeof grants>[number];
type Pair = Omit<Grant, "id">;
type Choice = "deny" | "once" | "always";

export class WorkerApprovals {
  private readonly pending = new Map<string, (choice: Choice) => void>();
  constructor(
    private readonly publish: (event: Record<string, unknown>) => boolean,
    private readonly file = join(process.env.SOZORO_BOTS_DIR || join(homedir(), ".ccpocket"), "worker-grants.json"),
  ) {}

  ask(details: Record<string, unknown>, persistent = false): Promise<Choice> {
    if (this.pending.size >= 8) return Promise.resolve("deny");
    const id = randomUUID();
    const deadline = Date.now() + 120000;
    return new Promise(resolve => {
      const timer = setTimeout(() => this.decide(id, "deny"), 120000);
      timer.unref();
      this.pending.set(id, choice => {
        clearTimeout(timer);
        const allowed = choice === "once" || (persistent && choice === "always");
        resolve(allowed && Date.now() < deadline ? choice : "deny");
      });
      if (!this.publish({ type: "worker_review", id, details: { ...details, persistent } })) {
        this.pending.delete(id);
        clearTimeout(timer);
        resolve("deny");
      }
    });
  }

  decide(id: string, choice: Choice): void {
    const finish = this.pending.get(id);
    if (!finish) return;
    this.pending.delete(id);
    finish(choice);
    this.publish({ type: "worker_review", id, details: null });
  }

  list(): Grant[] {
    try {
      return grants.parse(JSON.parse(readFileSync(this.file, "utf8")));
    } catch (e) {
      if ((e as NodeJS.ErrnoException).code === "ENOENT") return [];
      throw e;
    }
  }

  allows(pair: Pair): boolean {
    return this.list().some(({source, target}) =>
      JSON.stringify({source, target}) === JSON.stringify(pair));
  }

  remember(pair: Pair): void {
    if (!this.allows(pair)) this.write([...this.list(), { id: randomUUID(), ...pair }]);
  }

  revoke(id: string): void {
    this.write(this.list().filter(g => g.id !== id));
  }

  private write(values: Grant[]): void {
    mkdirSync(dirname(this.file), {recursive:true, mode:0o700});
    atomicWrite(this.file, JSON.stringify(grants.parse(values)));
  }
}
