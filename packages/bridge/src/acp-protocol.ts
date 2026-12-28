import { extname } from "node:path";
import type { MediaAttachmentInput, PermissionMode } from "./parser.js";

/** ACP v1 payloads are untrusted JSON. Keep provider metadata out of these conversions. */
export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function stringOr(value: unknown, fallback = ""): string {
  return typeof value === "string" ? value : fallback;
}

export function numberOr(value: unknown): number | undefined {
  return typeof value === "number" && Number.isFinite(value) ? value : undefined;
}

export function firstString(source: Record<string, unknown>, keys: string[]): string {
  for (const key of keys) {
    const value = source[key];
    if (typeof value === "string" && value.length > 0) return value;
  }
  return "";
}

export function firstLocation(update: Record<string, unknown>): string {
  const locations = Array.isArray(update.locations) ? update.locations : [];
  for (const location of locations) {
    if (isRecord(location) && typeof location.path === "string") return location.path;
  }
  return "";
}

export interface AcpModelInfo {
  id: string;
  name: string;
}

/** A model family and the thinking levels it can run with. */
export interface AcpModelOption extends AcpModelInfo {
  thoughtLevels: string[];
}

/** Mode ids are agent-defined. Map only explicitly recognized modes. */
export type AcpModeMap = Readonly<Record<string, PermissionMode>>;
const ACP_MODE_TO_PERMISSION_MODE: AcpModeMap = {
  default: "default",
  "accept-edits": "acceptEdits",
  auto: "auto",
  plan: "plan",
};

export function permissionModeFromAcpMode(
  mode: unknown,
  modes: AcpModeMap = ACP_MODE_TO_PERMISSION_MODE,
): PermissionMode | undefined {
  return typeof mode === "string" && Object.hasOwn(modes, mode)
    ? modes[mode]
    : undefined;
}

export function acpModeFromPermissionMode(
  mode: PermissionMode,
  modes: AcpModeMap = ACP_MODE_TO_PERMISSION_MODE,
): string | undefined {
  return Object.entries(modes).find(
    ([, value]) => value === mode,
  )?.[0];
}

interface AcpSelectOption {
  current?: string;
  options: AcpModelInfo[];
}

function selectOption(configOptions: unknown, category: string): AcpSelectOption | undefined {
  if (!Array.isArray(configOptions)) return undefined;
  const option = configOptions.find(
    (candidate) =>
      isRecord(candidate) &&
      (candidate.type === "select" || candidate.type == null) &&
      (candidate.category === category || candidate.id === category),
  );
  if (!isRecord(option)) return undefined;
  // ACP select options are either a flat list or an ordered list of groups.
  const entries = Array.isArray(option.options) ? option.options : [];
  return {
    current: stringOr(option.currentValue) || undefined,
    options: entries
      .flatMap((entry) => isRecord(entry) && Array.isArray(entry.options) ? entry.options : [entry])
      .filter(isRecord)
      .map((entry) => ({
        id: stringOr(entry.value),
        name: stringOr(entry.name, stringOr(entry.value)),
      }))
      .filter((entry) => entry.id.length > 0),
  };
}

export interface AcpConfigState {
  baseModel?: string;
  baseModels: AcpModelInfo[];
  thoughtLevel?: string;
  thoughtLevels: string[];
}

/** Reads the `model` and `thought_level` config options. */
export function parseAcpConfigOptions(configOptions: unknown): AcpConfigState | undefined {
  const model = selectOption(configOptions, "model");
  const thought = selectOption(configOptions, "thought_level");
  if (!model && !thought) return undefined;
  return {
    ...(model?.current ? { baseModel: model.current } : {}),
    baseModels: model?.options ?? [],
    ...(thought?.current ? { thoughtLevel: thought.current } : {}),
    thoughtLevels: (thought?.options ?? []).map((option) => option.id),
  };
}

const THOUGHT_LEVELS = ["minimal", "low", "medium", "high", "xhigh", "max"];

/** For agents that list family/level pairs as separate model ids, e.g. "model-high". */
export function buildModelOptions(
  baseModels: AcpModelInfo[],
  models: AcpModelInfo[],
): AcpModelOption[] {
  return baseModels.map((base) => ({
    id: base.id,
    name: base.name,
    thoughtLevels: models
      .filter((model) => model.id.startsWith(`${base.id}-`))
      .map((model) => model.id.slice(base.id.length + 1))
      .filter((level) => THOUGHT_LEVELS.includes(level))
      // Lowest first, whatever order the models are listed in.
      .sort((a, b) => THOUGHT_LEVELS.indexOf(a) - THOUGHT_LEVELS.indexOf(b)),
  }));
}

export interface AcpSessionState {
  model?: string;
  models: AcpModelInfo[];
  permissionMode?: PermissionMode;
  permissionModes: PermissionMode[];
  config?: AcpConfigState;
}

export interface AcpSessionOptions {
  modeMap?: AcpModeMap;
  /** Disable for clients that switch modes exclusively through session/set_mode. */
  useModeConfig?: boolean;
}

/**
 * Reads a session/new, session/load or session/fork response. Keep legacy model
 * ids separate from the model selector, which can refer to a whole family.
 */
export function parseAcpSessionState(
  session: Record<string, unknown>,
  { modeMap, useModeConfig = true }: AcpSessionOptions = {},
): AcpSessionState {
  const models = isRecord(session.models) ? session.models : {};
  const modes = isRecord(session.modes) ? session.modes : {};
  const modeOption = useModeConfig ? selectOption(session.configOptions, "mode") : undefined;
  const config = parseAcpConfigOptions(session.configOptions);
  const model = stringOr(models.currentModelId) || undefined;
  const permissionMode = permissionModeFromAcpMode(
    modeOption ? modeOption.current : modes.currentModeId,
    modeMap,
  );
  const availableModes = modeOption?.options ??
    (Array.isArray(modes.availableModes) ? modes.availableModes : []);
  return {
    ...(model ? { model } : {}),
    models: (Array.isArray(models.availableModels) ? models.availableModels : [])
      .filter(isRecord)
      .map((entry) => ({
        id: stringOr(entry.modelId),
        name: stringOr(entry.name, stringOr(entry.modelId)),
      }))
      .filter((entry) => entry.id.length > 0),
    ...(permissionMode ? { permissionMode } : {}),
    permissionModes: availableModes
      .filter(isRecord)
      .map((mode) => permissionModeFromAcpMode(mode.id, modeMap))
      .filter((mode): mode is PermissionMode => mode !== undefined),
    ...(config ? { config } : {}),
  };
}

/** Normalize command output, including agents that prepend a timing header. */
export function cleanCommandOutput(raw: string): string {
  const normalized = raw.replace(/\r\n/g, "\n");
  const marker = "Command output:\n";
  const index = normalized.indexOf(marker);
  const body = index >= 0 ? normalized.slice(index + marker.length) : normalized;
  return body.replace(/\n+$/, "");
}

const DIFF_CONTEXT_LINES = 3;
const DIFF_MAX_CELLS = 4_000_000;

/** Unified diff hunks (without file headers) for an `{oldText, newText}` edit. */
function buildUnifiedDiffHunks(
  oldText: string | null | undefined,
  newText: string,
): string[] {
  const split = (text: string): string[] => {
    if (text === "") return [];
    const lines = text.split("\n");
    if (lines[lines.length - 1] === "") lines.pop();
    return lines;
  };
  const before = split(oldText ?? "");
  const after = split(newText);
  type Op = { tag: " " | "-" | "+"; line: string };
  const ops: Op[] = [];

  // Strip common prefix and suffix in O(N) so large files with localized edits
  // only run LCS (and DIFF_MAX_CELLS) on the changed middle slice.
  let prefixLen = 0;
  const minLen = Math.min(before.length, after.length);
  while (prefixLen < minLen && before[prefixLen] === after[prefixLen]) {
    prefixLen++;
  }
  let suffixLen = 0;
  const maxSuffix = minLen - prefixLen;
  while (
    suffixLen < maxSuffix &&
    before[before.length - 1 - suffixLen] === after[after.length - 1 - suffixLen]
  ) {
    suffixLen++;
  }

  for (let p = 0; p < prefixLen; p++) {
    ops.push({ tag: " ", line: before[p] });
  }

  const midBefore = before.slice(prefixLen, before.length - suffixLen);
  const midAfter = after.slice(prefixLen, after.length - suffixLen);

  if (midBefore.length * midAfter.length > DIFF_MAX_CELLS) {
    for (const line of midBefore) ops.push({ tag: "-", line });
    for (const line of midAfter) ops.push({ tag: "+", line });
  } else if (midBefore.length > 0 || midAfter.length > 0) {
    const rows = midBefore.length + 1;
    const cols = midAfter.length + 1;
    const lcs = new Uint32Array(rows * cols);
    for (let i = midBefore.length - 1; i >= 0; i--) {
      for (let j = midAfter.length - 1; j >= 0; j--) {
        lcs[i * cols + j] =
          midBefore[i] === midAfter[j]
            ? lcs[(i + 1) * cols + j + 1] + 1
            : Math.max(lcs[(i + 1) * cols + j], lcs[i * cols + j + 1]);
      }
    }
    let i = 0;
    let j = 0;
    while (i < midBefore.length && j < midAfter.length) {
      if (midBefore[i] === midAfter[j]) {
        ops.push({ tag: " ", line: midBefore[i] });
        i++;
        j++;
      } else if (lcs[(i + 1) * cols + j] >= lcs[i * cols + j + 1]) {
        ops.push({ tag: "-", line: midBefore[i++] });
      } else {
        ops.push({ tag: "+", line: midAfter[j++] });
      }
    }
    while (i < midBefore.length) ops.push({ tag: "-", line: midBefore[i++] });
    while (j < midAfter.length) ops.push({ tag: "+", line: midAfter[j++] });
  }

  for (let s = before.length - suffixLen; s < before.length; s++) {
    ops.push({ tag: " ", line: before[s] });
  }

  const keep = new Array<boolean>(ops.length).fill(false);
  ops.forEach((op, index) => {
    if (op.tag === " ") return;
    const from = Math.max(0, index - DIFF_CONTEXT_LINES);
    const to = Math.min(ops.length - 1, index + DIFF_CONTEXT_LINES);
    for (let k = from; k <= to; k++) keep[k] = true;
  });
  if (!keep.includes(true)) return [];

  const hunks: string[] = [];
  let oldLine = 1;
  let newLine = 1;
  let index = 0;
  while (index < ops.length) {
    if (!keep[index]) {
      if (ops[index].tag !== "+") oldLine++;
      if (ops[index].tag !== "-") newLine++;
      index++;
      continue;
    }
    const oldStart = oldLine;
    const newStart = newLine;
    let oldCount = 0;
    let newCount = 0;
    const body: string[] = [];
    while (index < ops.length && keep[index]) {
      const op = ops[index++];
      body.push(`${op.tag}${op.line}`);
      if (op.tag !== "+") {
        oldCount++;
        oldLine++;
      }
      if (op.tag !== "-") {
        newCount++;
        newLine++;
      }
    }
    hunks.push(
      `@@ -${oldCount === 0 ? oldStart - 1 : oldStart},${oldCount} +${newCount === 0 ? newStart - 1 : newStart},${newCount} @@\n${body.join("\n")}`,
    );
  }
  return hunks;
}

/** Minimal unified diff for the `{oldText, newText}` pairs ACP reports. */
export function buildUnifiedDiff(
  path: string,
  oldText: string | null | undefined,
  newText: string,
): string {
  return formatUnifiedDiff(
    path,
    oldText == null ? "add" : "update",
    buildUnifiedDiffHunks(oldText, newText),
  );
}

function formatUnifiedDiff(path: string, kind: FileChange["kind"], hunks: string[]): string {
  const relative = path.replace(/^\/+/, "");
  const header = `--- ${kind === "add" ? "/dev/null" : `a/${relative}`}\n+++ b/${relative}\n`;
  return hunks.length > 0 ? header + hunks.join("\n") : `${header}@@ -0,0 +0,0 @@`;
}

export interface FileChange {
  path: string;
  kind: "add" | "update";
  diff: string;
}

type NormalizePath = (path: string, cwd: string) => string;

/** Diff headers and tool cards show project-relative paths. */
function displayPath(path: string, cwd: string): string {
  const prefix = cwd ? `${cwd.replace(/\/+$/, "")}/` : "";
  return prefix && path.startsWith(prefix) ? path.slice(prefix.length) : path;
}

/** Consolidate ACP diff blocks into a single file header and ordered hunks per path. */
export function fileChangesFromContent(
  content: unknown,
  cwd = "",
  normalizePath?: NormalizePath,
): FileChange[] {
  if (!Array.isArray(content)) return [];
  const grouped = new Map<string, { kind: FileChange["kind"]; hunks: string[] }>();
  for (const block of content) {
    if (!isRecord(block) || block.type !== "diff") continue;
    const rawPath = stringOr(block.path);
    if (!rawPath) continue;
    const path = normalizePath ? normalizePath(rawPath, cwd) : rawPath;
    const oldText = typeof block.oldText === "string" ? block.oldText : null;
    const hunks = buildUnifiedDiffHunks(oldText, stringOr(block.newText));
    const existing = grouped.get(path);
    if (existing) {
      if (oldText != null) existing.kind = "update";
      existing.hunks.push(...hunks);
    } else {
      grouped.set(path, { kind: oldText == null ? "add" : "update", hunks });
    }
  }
  return Array.from(grouped, ([path, { kind, hunks }]) => ({
    path,
    kind,
    diff: formatUnifiedDiff(displayPath(path, cwd), kind, hunks),
  }));
}

/** Pending edits can have locations before any diff content is available. */
export function fileChangesFromTool(
  update: Record<string, unknown>,
  cwd = "",
  normalizePath?: NormalizePath,
): FileChange[] {
  const changes = fileChangesFromContent(update.content, cwd, normalizePath);
  if (changes.length > 0 || !Array.isArray(update.locations)) return changes;
  const seen = new Set<string>();
  for (const location of update.locations) {
    const path = isRecord(location) ? stringOr(location.path) : "";
    if (!path) continue;
    const shown = displayPath(normalizePath ? normalizePath(path, cwd) : path, cwd);
    if (seen.has(shown)) continue;
    seen.add(shown);
    changes.push({ path: shown, kind: "update", diff: "" });
  }
  return changes;
}

export function textFromToolContent(content: unknown): string {
  if (!Array.isArray(content)) return "";
  const parts: string[] = [];
  for (const block of content) {
    if (!isRecord(block) || block.type !== "content") continue;
    const inner = block.content;
    if (isRecord(inner) && inner.type === "text" && typeof inner.text === "string") {
      parts.push(inner.text);
    }
  }
  return parts.join("\n");
}

export function imageBlocksFromToolContent(
  content: unknown,
): Array<{
  type: "image";
  source: { type: "base64"; media_type: string; data: string };
}> {
  if (!Array.isArray(content)) return [];
  const blocks: Array<{
    type: "image";
    source: { type: "base64"; media_type: string; data: string };
  }> = [];
  for (const block of content) {
    if (!isRecord(block)) continue;
    const candidate =
      block.type === "content" && isRecord(block.content) ? block.content : block;
    if (
      candidate.type === "image" &&
      typeof candidate.data === "string" &&
      candidate.data.length > 0 &&
      typeof candidate.mimeType === "string" &&
      candidate.mimeType.length > 0
    ) {
      blocks.push({
        type: "image",
        source: {
          type: "base64",
          media_type: candidate.mimeType,
          data: candidate.data,
        },
      });
    }
  }
  return blocks;
}

export interface AcpToolDescription {
  toolName: string;
  input: Record<string, unknown>;
}

export interface AcpToolOptions {
  /** Provider tools can override a broad kind, e.g. an MCP call reported as execute. */
  describeTool?: (update: Record<string, unknown>) => AcpToolDescription | undefined;
  normalizePath?: NormalizePath;
  /** Use the same raw input key for display and approval. */
  commandKey?: string;
}

/** Translate ACP tool kinds to tool cards understood by Bridge clients. */
export function describeAcpTool(
  update: Record<string, unknown>,
  cwd = "",
  options: AcpToolOptions = {},
): AcpToolDescription | undefined {
  const custom = options.describeTool?.(update);
  if (custom) return custom;
  const kind = stringOr(update.kind, "other");
  const name = stringOr(update.name);
  const rawInput = isRecord(update.rawInput) ? update.rawInput : {};
  if (kind === "execute") {
    const command = stringOr(rawInput[options.commandKey ?? "command"], stringOr(update.title));
    const description = stringOr(rawInput.toolSummary);
    return {
      toolName: "Bash",
      input: { command, ...(description ? { description } : {}) },
    };
  }
  if (kind === "edit") {
    return {
      toolName: "FileChange",
      input: { changes: fileChangesFromTool(update, cwd, options.normalizePath) },
    };
  }
  if (kind === "read") {
    const rawPath =
      firstString(rawInput, ["Path", "AbsolutePath", "path", "file_path"]) ||
      firstLocation(update);
    if (rawPath) {
      const file_path = displayPath(options.normalizePath?.(rawPath, cwd) ?? rawPath, cwd);
      const startLine = numberOr(
        rawInput.StartLine ?? rawInput.startLine ?? rawInput.offset,
      );
      const endLine = numberOr(rawInput.EndLine ?? rawInput.endLine);
      const explicitLimit = numberOr(rawInput.limit);
      const offset =
        startLine !== undefined && startLine > 0 ? startLine : undefined;
      const limit =
        explicitLimit !== undefined && explicitLimit > 0
          ? explicitLimit
          : endLine !== undefined && endLine > 0
            ? Math.max(1, endLine - (offset ?? 1) + 1)
            : undefined;
      return {
        toolName: "Read",
        input: {
          file_path,
          ...(offset !== undefined ? { offset } : {}),
          ...(limit !== undefined ? { limit } : {}),
        },
      };
    }
  }
  if (kind === "search") {
    const query = firstString(rawInput, ["query", "Query", "Pattern", "pattern"]);
    const path = firstString(rawInput, ["SearchPath", "SearchDirectory", "Path", "path"]);
    if (query) {
      return name.includes("web")
        ? { toolName: "WebSearch", input: { query } }
        : { toolName: "Grep", input: { pattern: query, ...(path ? { path } : {}) } };
    }
  }
  if (kind === "fetch") {
    const url = firstString(rawInput, ["Url", "url", "URL"]);
    if (url) return { toolName: "WebFetch", input: { url } };
  }
  return undefined;
}

export interface ElicitationField {
  id: string;
  /** Sibling free-text property (`q1_other`) for answers outside the options. */
  otherId?: string;
  question: string;
  type: "choice" | "multi" | "boolean" | "number" | "text";
  options: Array<{ value: unknown; label: string }>;
}

function schemaOptions(schema: Record<string, unknown>): Array<{ value: unknown; label: string }> {
  const variants = Array.isArray(schema.oneOf)
    ? schema.oneOf
    : Array.isArray(schema.anyOf)
      ? schema.anyOf
      : undefined;
  if (variants) {
    return variants
      .filter(isRecord)
      .filter((variant) => variant.const !== undefined)
      .map((variant) => ({
        value: variant.const,
        label: stringOr(variant.title, String(variant.const)),
      }));
  }
  if (Array.isArray(schema.enum)) {
    const names = Array.isArray(schema.enumNames) ? schema.enumNames : [];
    return schema.enum.map((value, index) => ({
      value,
      label: typeof names[index] === "string" ? (names[index] as string) : String(value),
    }));
  }
  return [];
}

/** Turns an ACP elicitation form schema into the questions clients render. */
export function elicitationFieldsFromSchema(requestedSchema: unknown): ElicitationField[] {
  const schema = isRecord(requestedSchema) ? requestedSchema : {};
  const properties = isRecord(schema.properties) ? schema.properties : {};
  const fields: ElicitationField[] = [];
  for (const [id, raw] of Object.entries(properties)) {
    if (!isRecord(raw)) continue;
    // `q1_other` is the free-text escape hatch of `q1`, not its own question.
    if (id.endsWith("_other") && isRecord(properties[id.slice(0, -"_other".length)])) {
      continue;
    }
    const items = isRecord(raw.items) ? raw.items : undefined;
    const multi = raw.type === "array" && items !== undefined;
    const options = schemaOptions(multi ? items : raw);
    fields.push({
      id,
      ...(isRecord(properties[`${id}_other`]) ? { otherId: `${id}_other` } : {}),
      question: stringOr(raw.title) || stringOr(raw.description) || id,
      type: multi
        ? "multi"
        : options.length > 0
          ? "choice"
          : raw.type === "boolean"
            ? "boolean"
            : raw.type === "number" || raw.type === "integer"
              ? "number"
              : "text",
      options:
        options.length === 0 && raw.type === "boolean"
          ? [
              { value: true, label: "Yes" },
              { value: false, label: "No" },
            ]
          : options,
    });
  }
  return fields;
}

function answerValues(value: unknown): string[] {
  if (Array.isArray(value)) return value.flatMap(answerValues);
  if (typeof value === "string") return value.trim() ? [value.trim()] : [];
  if (typeof value === "number" || typeof value === "boolean") return [String(value)];
  if (isRecord(value)) return answerValues(value.answers ?? value.value);
  return [];
}

/**
 * Builds the elicitation `content` from a client answer: either
 * `{"answers": {<id or question>: <label or labels>}}` or plain text for the
 * first question.
 */
export function elicitationContentFromAnswer(
  fields: ElicitationField[],
  rawResult: string,
): Record<string, unknown> {
  let answers: Record<string, unknown> = {};
  try {
    const parsed: unknown = JSON.parse(rawResult);
    if (isRecord(parsed) && isRecord(parsed.answers)) answers = parsed.answers;
  } catch {
    // Plain text answers the first question.
  }
  const structured = Object.keys(answers).length > 0;
  const content: Record<string, unknown> = {};
  fields.forEach((field, index) => {
    const values = answerValues(
      answers[field.id] ??
        answers[field.question] ??
        (!structured && index === 0 ? rawResult : undefined),
    );
    if (values.length === 0) return;
    const matched: unknown[] = [];
    const other: string[] = [];
    for (const value of values) {
      const option = field.options.find(
        (candidate) => candidate.label === value || String(candidate.value) === value,
      );
      if (option) matched.push(option.value);
      else other.push(value);
    }
    if (field.type === "multi") {
      if (matched.length > 0) content[field.id] = matched;
      if (other.length > 0) {
        if (field.otherId) content[field.otherId] = other.join(", ");
        else content[field.id] = [...matched, ...other];
      }
      return;
    }
    if (matched.length > 0) {
      content[field.id] = matched[0];
    } else if (field.otherId) {
      content[field.otherId] = other.join(", ");
    } else if (field.type === "number" && Number.isFinite(Number(other[0]))) {
      content[field.id] = Number(other[0]);
    } else {
      content[field.id] = other.join(", ");
    }
  });
  return content;
}

function defaultExtensionForMime(mimeType: string): string {
  const base = mimeType.split(";", 1)[0]?.trim().toLowerCase() ?? "";
  if (base === "application/pdf") return ".pdf";
  const sub = base.split("/")[1]?.replace(/[^a-z0-9.+-]/g, "") ?? "";
  if (!sub) return "";
  if (sub === "mpeg") return base.startsWith("audio/") ? ".mp3" : ".mpeg";
  if (sub === "quicktime") return ".mov";
  if (sub === "x-m4v") return ".m4v";
  if (sub === "x-matroska") return ".mkv";
  if (sub === "x-msvideo") return ".avi";
  return `.${sub.replace(/^x-/, "")}`;
}

export function sanitizeMediaAttachmentName(
  name: string | undefined,
  mimeType: string,
  index: number,
): string {
  const raw = (name ?? "").replace(/[/\\]/g, "_").replace(/[\u0000-\u001f]/g, "").trim();
  const base = raw && raw !== "." && raw !== ".." ? raw : `attachment-${index + 1}`;
  if (extname(base)) return base;
  return `${base}${defaultExtensionForMime(mimeType)}`;
}

/** Converts a Bridge media attachment into an ACP `session/prompt` content block. */
export function buildAcpMediaAttachmentBlock(
  attachment: MediaAttachmentInput,
  index: number,
): Record<string, unknown> {
  const mimeType = attachment.mimeType.split(";", 1)[0]?.trim().toLowerCase() || attachment.mimeType;
  if (mimeType.startsWith("audio/")) {
    return {
      type: "audio",
      data: attachment.base64,
      mimeType,
    };
  }
  const safeName = sanitizeMediaAttachmentName(attachment.name, mimeType, index);
  return {
    type: "resource",
    resource: {
      uri: `file:///attachment/${encodeURIComponent(safeName)}`,
      mimeType,
      blob: attachment.base64,
    },
  };
}
