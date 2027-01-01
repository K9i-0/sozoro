/**
 * Reads the files with which a project can make Claude Code run something:
 * hooks and other settings in its settings files, and MCP servers.
 *
 * An approval (claude-project-trust.ts) covers the content found here, so a
 * changed hook or MCP server needs a new one. Nothing is executed and git is
 * not run: the directory may not be trusted yet.
 */

import { createHash } from "node:crypto";
import { existsSync, readFileSync, realpathSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { isPathWithinAllowedDirectory } from "./path-utils.js";
import { isBridgeDataPath, printableHook } from "./worktree-hook-trust.js";

type ConfigKind = "settings" | "local" | "mcp";

/** Something a file makes Claude Code run or apply, as text for review. */
export interface ClaudeConfigEntry {
  kind: "hook" | "mcp" | "setting";
  name: string;
  detail: string;
}

export interface ClaudeConfigFile {
  path: string;
  /** Hash of what counts in the file; undefined when it cannot be reviewed. */
  hash?: string;
  entries: ClaudeConfigEntry[];
  /** The whole file, with invisible characters escaped. */
  content?: string;
  /** Left out of what a client gets: the file is outside the allowed directories. */
  withheld?: boolean;
}

/** Larger files cannot be reviewed on a phone, and are not approved. */
const MAX_CONFIG_BYTES = 128 * 1024;

/** Settings that neither run anything nor widen what Claude may do. */
const HARMLESS_SETTINGS = new Set([
  "$schema",
  "model",
  "effortLevel",
  "language",
  "outputStyle",
  "alwaysThinkingEnabled",
  "includeCoAuthoredBy",
  "attribution",
  "cleanupPeriodDays",
]);

type JsonObject = Record<string, unknown>;

function isObject(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

/** JSON text that does not depend on the order of object keys. */
function canonicalJson(value: unknown): string {
  if (Array.isArray(value)) return `[${value.map(canonicalJson).join(",")}]`;
  if (isObject(value)) {
    return `{${Object.keys(value)
      .sort()
      .map((key) => `${JSON.stringify(key)}:${canonicalJson(value[key])}`)
      .join(",")}}`;
  }
  return JSON.stringify(value);
}

function printableContent(content: string): string {
  return content.replaceAll("\r\n", "\n").replace(/[^\n\t]+/g, printableHook);
}

function commandLine(value: JsonObject): string | undefined {
  if (typeof value.command !== "string") return undefined;
  const args = Array.isArray(value.args) ? value.args : [];
  return [value.command, ...args]
    .map((part) => (typeof part === "string" ? part : JSON.stringify(part)))
    .join(" ");
}

function hookEntries(hooks: unknown): ClaudeConfigEntry[] {
  const entry = (name: string, detail: string): ClaudeConfigEntry => ({
    kind: "hook",
    name: printableHook(name),
    detail: printableHook(detail),
  });
  if (!isObject(hooks)) return [entry("hooks", JSON.stringify(hooks))];
  return Object.entries(hooks).flatMap(([event, groups]) => {
    if (!Array.isArray(groups)) return [entry(event, JSON.stringify(groups))];
    return groups.flatMap((group) => {
      if (!isObject(group) || !Array.isArray(group.hooks)) {
        return [entry(event, JSON.stringify(group))];
      }
      const name =
        typeof group.matcher === "string" && group.matcher
          ? `${event} (${group.matcher})`
          : event;
      return group.hooks.map((hook: unknown) =>
        entry(name, (isObject(hook) && commandLine(hook)) || JSON.stringify(hook)),
      );
    });
  });
}

/** Names only: the values of variables are often secrets. */
function variableNames(value: unknown): string {
  return isObject(value) ? Object.keys(value).join(", ") : JSON.stringify(value);
}

function mcpEntries(servers: JsonObject): ClaudeConfigEntry[] {
  return Object.entries(servers).map(([name, server]) => {
    let detail = JSON.stringify(server);
    if (isObject(server)) {
      const target =
        commandLine(server) ??
        (typeof server.url === "string" ? server.url : undefined);
      if (target !== undefined) {
        detail = [
          target,
          ...(server.env ? [`env: ${variableNames(server.env)}`] : []),
          ...(server.headers ? [`headers: ${variableNames(server.headers)}`] : []),
          ...(server.headersHelper !== undefined
            ? [`headersHelper: ${JSON.stringify(server.headersHelper)}`]
            : []),
        ].join("\n");
      }
    }
    return {
      kind: "mcp",
      name: printableHook(name),
      detail: detail.split("\n").map(printableHook).join("\n"),
    };
  });
}

function settingEntries(settings: JsonObject): ClaudeConfigEntry[] {
  return Object.entries(settings).flatMap(([key, value]) => {
    if (key === "hooks") return hookEntries(value);
    const detail =
      key === "env"
        ? variableNames(value)
        : typeof value === "string"
          ? value
          : ((isObject(value) && commandLine(value)) || JSON.stringify(value));
    return [
      { kind: "setting", name: printableHook(key), detail: printableHook(detail) },
    ];
  });
}

/** What of a parsed file counts; undefined when nothing does. */
function relevantPart(kind: ConfigKind, parsed: JsonObject): JsonObject | undefined {
  let part: JsonObject;
  if (kind === "mcp") {
    const servers = parsed.mcpServers;
    if (servers === undefined || (isObject(servers) && Object.keys(servers).length === 0)) {
      return undefined;
    }
    part = { mcpServers: servers };
  } else {
    part = Object.fromEntries(
      Object.entries(parsed).filter(
        ([key]) =>
          !HARMLESS_SETTINGS.has(key) &&
          // "Always allow" in Claude Code writes its rules to this file, so
          // they would ask for a new approval after almost every session.
          !(kind === "local" && key === "permissions"),
      ),
    );
  }
  return Object.keys(part).length > 0 ? part : undefined;
}

function readConfigFile(
  root: string,
  path: string,
  kind: ConfigKind,
): ClaudeConfigFile | undefined {
  let raw: string;
  try {
    // A repository can hold a link to any file of the Bridge's user. What is
    // read here is shown in the app, so it has to be in its own directory.
    const real = realpathSync.native(path);
    if (
      !isPathWithinAllowedDirectory(real, realpathSync.native(root)) ||
      isBridgeDataPath(real)
    ) {
      return { path, entries: [] };
    }
    const stat = statSync(real);
    // Not a regular file: reading a pipe would block the Bridge.
    if (!stat.isFile() || stat.size > MAX_CONFIG_BYTES) return { path, entries: [] };
    raw = readFileSync(real, "utf-8");
  } catch (error) {
    const { code } = error as NodeJS.ErrnoException;
    return code === "ENOENT" || code === "ENOTDIR" ? undefined : { path, entries: [] };
  }
  const hash = (content: string) =>
    createHash("sha256").update(JSON.stringify([kind, content])).digest("hex");
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    // Claude Code may read it more leniently; every byte counts then.
  }
  if (!isObject(parsed)) {
    return { path, hash: hash(raw), entries: [], content: printableContent(raw) };
  }
  const part = relevantPart(kind, parsed);
  if (!part) return undefined;
  try {
    return {
      path,
      hash: hash(canonicalJson(part)),
      entries:
        kind !== "mcp"
          ? settingEntries(part)
          : isObject(part.mcpServers)
            ? mcpEntries(part.mcpServers)
            : [],
      content: printableContent(raw),
    };
  } catch {
    // Nested too deeply to walk.
    return { path, entries: [] };
  }
}

/** Claude Code's user-level configuration directory, which is not a project's. */
export function isUserClaudeDirectory(directory: string): boolean {
  const real = (path: string): string | undefined => {
    try {
      return realpathSync.native(path);
    } catch {
      return undefined;
    }
  };
  const user = real(process.env.CLAUDE_CONFIG_DIR?.trim() || join(homedir(), ".claude"));
  return user !== undefined && real(directory) === user;
}

function ancestors(directory: string): string[] {
  const parent = dirname(directory);
  return parent === directory ? [] : [parent, ...ancestors(parent)];
}

/**
 * The files whose content an approval of [directory] covers: its settings
 * files and `.mcp.json`, and what Claude Code reads with them from outside it,
 * `.mcp.json` of the directories above and the local settings of the
 * repository root. For a worktree, [mainCheckout] has those as well.
 */
export function readClaudeProjectConfig(
  directory: string,
  mainCheckout?: string,
): ClaudeConfigFile[] {
  const above = ancestors(directory);
  const repositoryRoot = existsSync(join(directory, ".git"))
    ? undefined
    : above.find((candidate) => existsSync(join(candidate, ".git")));
  const settings = (root: string, name: string) => join(root, ".claude", name);
  const files: Array<[root: string, path: string, ConfigKind]> = [
    [directory, join(directory, ".mcp.json"), "mcp"],
  ];
  if (!isUserClaudeDirectory(join(directory, ".claude"))) {
    files.unshift(
      [directory, settings(directory, "settings.json"), "settings"],
      [directory, settings(directory, "settings.local.json"), "local"],
    );
  }
  for (const root of new Set([repositoryRoot, mainCheckout])) {
    if (root && !isUserClaudeDirectory(join(root, ".claude"))) {
      files.push([root, settings(root, "settings.local.json"), "local"]);
    }
  }
  for (const parent of above) files.push([parent, join(parent, ".mcp.json"), "mcp"]);
  return files
    .map(([root, path, kind]) => readConfigFile(root, path, kind))
    .filter((file) => file !== undefined);
}
