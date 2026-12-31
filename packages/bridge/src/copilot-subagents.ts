import { acpTranscriptRow } from "./acp-transcript.js";
import type { ServerMessage, SubagentRef } from "./parser.js";
import type { SessionHistoryMessage } from "./sessions-index.js";

const MAX_AGENTS = 100;
/** Without the prompt, which is kept with the start. */
const MAX_ROWS = 1000;
const STARTED_IN_BACKGROUND = /\bagent_id: ([\w-]+)/;

interface Agent {
  /** Orders agents, starts and results. */
  seq: number;
  rows: SessionHistoryMessage[];
  messageId?: string;
  thinking: string;
  text: string;
  texts: number;
}

interface Start {
  seq: number;
  endSeq: number;
  prompt: string;
  background: boolean;
  /** The agent that made the call; empty for the main one. */
  caller: string;
  /** Only when Copilot named it or its answer matched. */
  agentId?: string;
  /** An agent that could be its own was dropped: do not pick from the rest. */
  unsure?: boolean;
}

/**
 * The conversations of Copilot's sub-agents. They arrive in the session of the
 * agent that started them, marked with an id of their own; the main
 * conversation leaves out what they write.
 *
 * Only the start of a background agent names that id. For one the caller waits
 * for, see `owners`.
 */
export class CopilotSubagents {
  private readonly agents = new Map<string, Agent>();
  private readonly starts = new Map<string, Start>();
  /** What they still write must not look like a new agent. */
  private readonly forgotten = new Set<string>();
  private seq = 0;

  /** A call of Copilot's `task` tool. Its caller must be known by now. */
  started(toolUseId: string, input: Record<string, unknown>, caller: string): void {
    this.starts.set(toolUseId, {
      seq: ++this.seq,
      endSeq: Infinity,
      prompt: typeof input.prompt === "string" ? input.prompt : "",
      background: input.mode === "background",
      caller,
    });
    if (this.starts.size <= MAX_AGENTS) return;
    const [[oldest, start]] = this.starts;
    const agentId = this.owners().get(start);
    // Any that could be its own must not be left for another call.
    const agents = agentId
      ? [agentId]
      : this.unconfirmed().filter(([, agent]) => isDuring(agent, start)).map(([id]) => id);
    agents.forEach((id) => this.forget(id));
    this.starts.delete(oldest);
  }

  /**
   * Ends the calls that a turn leaves without a result, as when it is
   * cancelled. Only what may come from an agent in the background goes on.
   * Returns whether the calls of an agent have ended.
   */
  turnEnded(): (caller: string) => boolean {
    const owners = this.owners();
    const goingOn = new Set<Start>();
    const ended = (caller: string) => {
      const owner = [...owners].find(([, id]) => id === caller)?.[0];
      if (owner) return !goingOn.has(owner);
      const agent = this.agents.get(caller);
      return !agent || ![...goingOn].some((start) => !owners.has(start) && isDuring(agent, start));
    };
    // In this order a caller comes before its calls.
    for (const start of this.starts.values()) {
      const inBackground = start.background && start.agentId !== undefined;
      if (inBackground || !ended(start.caller)) goingOn.add(start);
      else if (start.endSeq === Infinity) start.endSeq = ++this.seq;
    }
    return ended;
  }

  /** The result of such a call, as Copilot reported it. */
  finished(toolUseId: string, output: string): void {
    const start = this.starts.get(toolUseId);
    if (!start) return;
    if (start.background) {
      start.agentId = STARTED_IN_BACKGROUND.exec(output)?.[1];
      if (start.agentId) this.agent(start.agentId);
    }
    start.endSeq = ++this.seq;
    const answer = output.trim();
    if (start.background || !answer) return;
    const answered = this.unconfirmed().filter(
      ([, agent]) => isDuring(agent, start) && lastText(agent) === answer,
    );
    if (answered.length === 1) start.agentId = answered[0][0];
  }

  chunk(agentId: string, messageId: string | undefined, kind: "text" | "thinking", text: string): void {
    const agent = this.agent(agentId);
    if (!agent) return;
    if (agent.messageId !== messageId) this.commit(agentId, agent);
    agent.messageId = messageId;
    agent[kind] += text;
  }

  message(agentId: string, message: ServerMessage): void {
    const agent = this.agent(agentId);
    if (!agent) return;
    this.commit(agentId, agent);
    const row = acpTranscriptRow(message);
    if (row) this.push(agent, row);
  }

  /** Undefined when the conversation is not known (yet). */
  transcript(ref: SubagentRef): SessionHistoryMessage[] | undefined {
    const owners = this.owners();
    const start = ref.toolUseId
      ? this.starts.get(ref.toolUseId)
      : [...owners].find(([, id]) => id === ref.agentId)?.[0];
    const agentId = ref.agentId ?? (start && owners.get(start));
    const agent = agentId ? this.agents.get(agentId) : undefined;
    if (!agentId || !agent) return undefined;
    const open = openRow(agentId, agent);
    return [
      ...(start?.prompt
        ? [{ role: "user" as const, uuid: `copilot:${agentId}:prompt`, content: start.prompt }]
        : []),
      ...agent.rows,
      ...(open ? [open] : []),
    ];
  }

  /**
   * Which call started which agent: what is confirmed, and what is left when
   * an agent first wrote during only one of the other calls. An agent for which
   * no call is left shows that something else starts agents too, so the calls
   * it could have come from stay open.
   */
  private owners(): Map<Start, string> {
    const confirmed = new Map<Start, string>();
    const calls: Start[] = [];
    for (const start of this.starts.values()) {
      if (start.agentId) confirmed.set(start, start.agentId);
      else calls.push(start);
    }
    const agents = this.unconfirmed().map(([id, agent]) => ({
      id, calls: calls.filter((start) => isDuring(agent, start)),
    })).filter((agent) => agent.calls.length > 0);
    const unsure = new Set(calls.filter((start) => start.unsure));
    for (;;) {
      const owners = new Map(confirmed);
      let open = agents;
      let found = true;
      while (found) {
        found = false;
        for (const { id, calls } of open) {
          const left = calls.filter((start) => !owners.has(start));
          if (left.length !== 1 || unsure.has(left[0])) continue;
          owners.set(left[0], id);
          open = open.filter((agent) => agent.id !== id);
          found = true;
        }
      }
      const unexplained = open.filter(({ calls }) => calls.every((start) => owners.has(start)));
      if (unexplained.length === 0) return owners;
      for (const { calls } of unexplained) calls.forEach((start) => unsure.add(start));
    }
  }

  private unconfirmed(): [string, Agent][] {
    const confirmed = new Set([...this.starts.values()].map(({ agentId }) => agentId));
    return [...this.agents].filter(([id]) => !confirmed.has(id));
  }

  private agent(id: string): Agent | undefined {
    if (this.forgotten.has(id)) return undefined;
    const known = this.agents.get(id);
    if (known) return known;
    if (this.agents.size >= MAX_AGENTS) this.evictOldest();
    const agent: Agent = { seq: ++this.seq, rows: [], thinking: "", text: "", texts: 0 };
    this.agents.set(id, agent);
    return agent;
  }

  /** Without the agent, its call must not look like that of another one. */
  private evictOldest(): void {
    const [[id, agent]] = this.agents;
    const owner = [...this.owners()].find(([, agentId]) => agentId === id)?.[0];
    if (owner) {
      owner.agentId = id;
    } else {
      for (const start of this.starts.values()) {
        if (!start.agentId && isDuring(agent, start)) start.unsure = true;
      }
    }
    this.forget(id);
  }

  private forget(agentId: string): void {
    this.agents.delete(agentId);
    this.forgotten.add(agentId);
  }

  private commit(agentId: string, agent: Agent): void {
    const row = openRow(agentId, agent);
    agent.thinking = "";
    agent.text = "";
    agent.messageId = undefined;
    if (!row) return;
    agent.texts++;
    this.push(agent, row);
  }

  private push(agent: Agent, row: SessionHistoryMessage): void {
    agent.rows.push(row);
    if (agent.rows.length > MAX_ROWS) agent.rows.shift();
  }
}

function isDuring(agent: Agent, start: Start): boolean {
  return start.seq < agent.seq && agent.seq < start.endSeq;
}

/** What the agent is writing, as the row it is going to be. */
function openRow(agentId: string, agent: Agent): SessionHistoryMessage | undefined {
  const thinking = agent.thinking.trim();
  const text = agent.text.trim();
  if (!thinking && !text) return undefined;
  return {
    role: "assistant",
    uuid: `copilot:${agentId}:${agent.texts}`,
    content: [
      ...(thinking ? [{ type: "thinking" as const, thinking }] : []),
      ...(text ? [{ type: "text" as const, text }] : []),
    ],
  };
}

function lastText(agent: Agent): string | undefined {
  if (agent.text.trim()) return agent.text.trim();
  for (let i = agent.rows.length - 1; i >= 0; i--) {
    const { role, content } = agent.rows[i];
    if (role !== "assistant" || !Array.isArray(content)) continue;
    const text = content.find((block) => block.type === "text")?.text;
    if (text) return text;
  }
  return undefined;
}
