// These limits apply only to the Bridge's display copy, never to Codex's
// persisted history or the model's context.
const MAX_TOOL_ITEM_CHARS = 256 * 1024;
const MAX_TOOL_STRING_CHARS = 16 * 1024;
// Tool output before the latest context compaction is folded out of the chat,
// so the retained copy keeps only a short prefix. The transcript reader asks
// Codex again for the full items of the page being viewed.
const STUB_TOOL_STRING_CHARS = 1024;
const OMITTED = "[Large tool detail omitted from Bridge history]";
const TRUNCATED = "\n[Truncated in Bridge history]";
const STUB_TRUNCATED =
  "\n[Shortened in Bridge history; open earlier messages for the full output]";
// Identity and display fields that stay intact in a stub.
const STUB_KEEP_KEYS = new Set([
  "type", "id", "command", "cwd", "scriptPath", "pluginId", "server", "tool",
  "status", "path", "processId", "source", "exitCode", "durationMs",
  "startedAtMs", "completedAtMs",
]);

const TOOL_TYPES = new Set([
  "commandExecution", "fileChange", "mcpToolCall", "dynamicToolCall",
  "functionCallOutput", "imageGeneration",
]);

/** Bound unusually large tool payloads before retaining all history pages. */
export function compactCodexHistoryItem(item: Record<string, unknown>): {
  item: Record<string, unknown>;
  chars: number;
} {
  const chars = JSON.stringify(item).length;
  if (!TOOL_TYPES.has(String(item.type)) || chars <= MAX_TOOL_ITEM_CHARS) {
    return { item, chars };
  }
  const compacted = compactValue(item, 0, MAX_TOOL_STRING_CHARS, TRUNCATED) as Record<string, unknown>;
  // Generated images use a bare base64 string. Never pass truncated base64 to
  // the image decoder; show an explicit text result instead.
  if (item.type === "imageGeneration") {
    delete compacted.result;
    compacted.revisedPrompt = `${compacted.revisedPrompt ?? ""}\n${OMITTED}`;
  }
  return { item: compacted, chars: JSON.stringify(compacted).length };
}

/**
 * Shorten a tool item's output to a short prefix while keeping the fields that
 * decide how it is converted to history rows, so row indexes stay identical
 * to the full item. Returns undefined for items that are not tools.
 */
export function stubCodexHistoryItem(item: Record<string, unknown>): {
  item: Record<string, unknown>;
  chars: number;
} | undefined {
  if (!TOOL_TYPES.has(String(item.type))) return undefined;
  const stub = Object.fromEntries(Object.entries(item).map(([key, value]) => [
    key,
    STUB_KEEP_KEYS.has(key)
      ? value
      : compactValue(value, 1, STUB_TOOL_STRING_CHARS, STUB_TRUNCATED),
  ]));
  if (item.type === "imageGeneration" && typeof item.result === "string"
      && item.result.length > STUB_TOOL_STRING_CHARS) {
    delete stub.result;
    stub.revisedPrompt = `${stub.revisedPrompt ?? ""}\n${OMITTED}`;
  }
  return { item: stub, chars: JSON.stringify(stub).length };
}

/**
 * Collects thread items under a character budget. Tool items before the
 * latest context compaction become stubs, as do the oldest tools when the
 * budget would be exceeded otherwise. Items in [fullItemIds] are never
 * stubbed; the transcript uses this to read one page in full.
 */
export class CodexHistoryRetainer {
  private chars: number;
  private readonly full: Array<{ items: unknown[]; index: number; chars: number }> = [];
  private fullStart = 0;
  readonly stubbedItemIds = new Set<string>();

  constructor(
    private readonly limit: number,
    private readonly fullItemIds?: ReadonlySet<string>,
    initialChars = 0,
  ) {
    this.chars = initialChars;
    this.check();
  }

  addChars(chars: number): void {
    this.chars += chars;
    this.fit();
  }

  push(items: unknown[], item: Record<string, unknown>): void {
    if (item.type === "contextCompaction") this.stubUntil(this.full.length);
    const compacted = compactCodexHistoryItem(item);
    items.push(compacted.item);
    this.chars += compacted.chars;
    const id = typeof item.id === "string" ? item.id : undefined;
    if (TOOL_TYPES.has(String(item.type)) && !(id && this.fullItemIds?.has(id))) {
      this.full.push({ items, index: items.length - 1, chars: compacted.chars });
    }
    this.fit();
  }

  private fit(): void {
    while (this.chars > this.limit && this.fullStart < this.full.length) {
      this.stubUntil(this.fullStart + 1);
    }
    this.check();
  }

  private stubUntil(end: number): void {
    for (; this.fullStart < end; this.fullStart++) {
      const entry = this.full[this.fullStart];
      const current = entry.items[entry.index] as Record<string, unknown>;
      const stub = stubCodexHistoryItem(current);
      if (!stub || stub.chars >= entry.chars) continue;
      entry.items[entry.index] = stub.item;
      this.chars += stub.chars - entry.chars;
      if (typeof current.id === "string") this.stubbedItemIds.add(current.id);
    }
    if (this.fullStart === this.full.length) {
      this.full.length = 0;
      this.fullStart = 0;
    }
  }

  private check(): void {
    if (this.chars > this.limit) {
      throw new Error("Codex display history exceeds the Bridge 64 Mi-character limit");
    }
  }
}

function compactValue(
  value: unknown,
  depth: number,
  limit: number,
  marker: string,
): unknown {
  if (typeof value === "string") {
    if (value.length <= limit) return value;
    if (value.startsWith("data:image/")) return OMITTED;
    return value.slice(0, limit) + marker;
  }
  if (value == null || typeof value !== "object") return value;
  if (depth >= 20) return OMITTED;
  if (Array.isArray(value)) {
    return value.map((entry) => compactValue(entry, depth + 1, limit, marker));
  }
  const record = value as Record<string, unknown>;
  if (record.type === "image" && typeof record.data === "string"
      && record.data.length > limit) {
    return { type: "text", text: OMITTED };
  }
  if (record.type === "inputImage" && typeof record.imageUrl === "string"
      && record.imageUrl.length > limit) {
    return { type: "inputText", text: OMITTED };
  }
  return Object.fromEntries(Object.entries(record)
    .map(([key, entry]) => [key, compactValue(entry, depth + 1, limit, marker)]));
}

// Async questions are agent messages, not pending server requests. Keep
// one plain text representation for older clients and read-only transcripts.
export function codexAgentContent(item: Record<string, unknown>, text: string) {
  const questions = (Array.isArray(item.questions) ? item.questions : []).flatMap((q, index) => {
    if (typeof q?.title !== "string" || !q.title.trim()) return [];
    const options: string[] = Array.isArray(q.options)
      ? q.options.filter((o: unknown) => typeof o === "string" && o.trim()) : [];
    return [{ id: String(index), question: q.title as string, options: options.map(label => ({ label })) }];
  });
  if (!questions.length) return { type: "text" as const, text };
  const fallback = questions.map(q =>
    [q.question, ...q.options.map(o => `- ${o.label}`)].join("\n"),
  ).join("\n\n");
  const body = text.trimEnd();
  const intro = body.endsWith(fallback) ? body.slice(0, -fallback.length).trimEnd() : body;
  return {
    type: "text" as const,
    text: [intro, fallback].filter(Boolean).join("\n\n"),
    asyncInput: { intro, questions },
  };
}

export function codexActivity(item: Record<string, unknown>) {
  switch (item.type) {
    case "subAgentActivity":
      return {
        name: "SubAgent",
        input: {
          tool: item.kind, agentPath: item.agentPath,
          receiverThreadIds: [item.agentThreadId],
          ...(item.model ? { model: item.model } : {}),
          ...(item.reasoningEffort ? { reasoningEffort: item.reasoningEffort } : {}),
        },
        content: `${item.agentPath ?? item.agentThreadId}: ${item.kind}`,
      };
    case "sleep":
      return { name: "Sleep", input: { durationMs: item.durationMs }, content: `${item.durationMs} ms` };
    case "imageView":
      return { name: "ViewImage", input: { path: item.path }, content: String(item.path) };
    default:
      return undefined;
  }
}
