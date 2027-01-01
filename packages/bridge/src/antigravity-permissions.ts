import { randomUUID } from "node:crypto";
import { lstatSync, readlinkSync } from "node:fs";
import { mkdir, readFile, rename, writeFile } from "node:fs/promises";
import { homedir } from "node:os";
import {
  basename,
  dirname,
  isAbsolute,
  join,
  normalize,
  relative,
  sep,
} from "node:path";
import type { AutoReviewMetadata, PermissionMode } from "./parser.js";
import { isPathWithinAllowedDirectory } from "./path-utils.js";
import {
  bridgeDataDir,
  canonicalPath,
  isWithinDirectory,
} from "./worktree-hook-trust.js";

/**
 * Antigravity shared permission rules (`~/.gemini/config/config.json`) and
 * Bridge-side approval history (`~/.ccpocket/antigravity-approval-history.json`).
 *
 * `agy acp` reads `userSettings.globalPermissionGrants.{allow,ask,deny}` from
 * `~/.gemini/config/config.json` (and hot-reloads changes mid-session), whereas
 * `~/.gemini/antigravity-cli/settings.json`'s `permissions` block is not read
 * by `agy acp` (verified on `agy` 1.5.27).
 */

export type AntigravityPermissionList = "allow" | "ask" | "deny";

export type AntigravityPermissionAction =
  | "command"
  | "mcp"
  | "read_file"
  | "write_file"
  | "read_url"
  | "execute_url"
  | "download_url"
  | "unsandboxed";

export interface AntigravityPermissionLists {
  allow: string[];
  ask: string[];
  deny: string[];
}

export interface AntigravityPermissionConflict {
  list: "ask" | "deny";
  rule: string;
}

export interface AntigravityApprovalHistoryEntry {
  /** Stable deduplication key derived from `(action, suggestedRule)`. */
  id: string;
  action: AntigravityPermissionAction;
  suggestedRule: string;
  candidateRules: string[];
  toolName: string;
  targetSummary: string;
  lastRawTarget: string;
  count: number;
  firstSeenAt: number;
  lastSeenAt: number;
  lastSessionId?: string;
  sessionIds: string[];
  lastProjectPath?: string;
  lastPermissionMode?: PermissionMode;
  lastDecision?: "approved" | "approved_for_session" | "rejected";
  lastAutoReview?: AutoReviewMetadata;
}

export interface AntigravityApprovalHistoryView
  extends AntigravityApprovalHistoryEntry {
  alreadyAllowed: boolean;
  blockedBy?: AntigravityPermissionConflict;
}

export interface AntigravityPermissionRequestedEvent {
  toolUseId: string;
  toolKind: string;
  toolName: string;
  rawToolName?: string;
  command?: string;
  mcpServer?: string;
  mcpTool?: string;
  filePath?: string;
  url?: string;
  permissionMode?: PermissionMode;
  autoReview?: AutoReviewMetadata;
}

export interface AntigravityPermissionCandidates {
  action: AntigravityPermissionAction;
  suggestedRule: string;
  candidateRules: string[];
  targetSummary: string;
  rawTarget: string;
}

/**
 * Shell metacharacters/expansions that disable prefix generalization so an
 * approval cannot silently cover chained, piped, or substituted commands.
 * They count wherever they appear, quoted or not: `$` and `!` (history
 * expansion) stay live inside double quotes, zsh reads a quote character
 * inside `$[...]` or `${...}` as literal text, and a terminal reads control
 * characters (tab included) as keys.
 */
const UNSAFE_PREFIX_SHELL_SYNTAX = /[;|&<>`$!\p{Cc}]|\{[^{}]*,[^{}]*\}/u;

/**
 * True when a parenthesis, or whitespace other than a plain space, appears
 * outside quotes, or when a quote is left open. zsh (the default shell on
 * macOS) runs code from `=(cmd)` process substitution and from glob
 * qualifiers such as `*(e:'cmd':)` or `file(+cmd)`; an escaped parenthesis
 * counts too. Quoted parentheses (`git commit -m "feat(x): y"`) are literal
 * in every shell. Following quotes this simply is sound only because the
 * pattern above already rejects every construct in which a shell reads a
 * quote character differently (`$[...]`, `${...}`, `$'...'`, backticks,
 * history expansion, here-documents).
 */
function hasUnquotedShellSyntax(command: string): boolean {
  let quote: "'" | '"' | null = null;
  for (let i = 0; i < command.length; i++) {
    const ch = command[i];
    if (quote === "'") {
      if (ch === "'") quote = null;
    } else if (quote === '"') {
      if (ch === "\\") i++;
      else if (ch === '"') quote = null;
    } else if (ch === "'" || ch === '"') {
      quote = ch;
    } else {
      // A backslash makes the next character literal; that character is checked.
      const c = ch === "\\" ? (command[++i] ?? "") : ch;
      if (c === "(" || c === ")" || (c !== " " && /\s/.test(c))) return true;
    }
  }
  return quote !== null;
}

function hasUnsafePrefixShellSyntax(command: string): boolean {
  return UNSAFE_PREFIX_SHELL_SYNTAX.test(command) || hasUnquotedShellSyntax(command);
}

/**
 * A word that may be part of a remembered prefix: written without quotes,
 * escapes, or pattern characters, so that the shell runs the very words the
 * Bridge compares. `'git -C sub/dir' status` is one program name to the shell
 * (a file in the working directory) yet reads like `git -C sub/dir status`
 * once unquoted, and `\rm` or `/bin/r?` run `rm` without spelling it. A `~`
 * may only lead the word (`~/bin/tool`). On Windows a backslash separates
 * path segments and is not an escape character.
 */
const PLAIN_PREFIX_WORD =
  sep === "\\"
    ? /^~?[\p{L}\p{M}\p{N}_.:@+\/\\-]+$/u
    : /^~?[\p{L}\p{M}\p{N}_.:@+\/-]+$/u;

/** True when the command text begins with exactly these words, none of them quoted. */
function startsWithWords(command: string, words: string[]): boolean {
  const written = command.split(/ +/, words.length);
  return words.every((word, i) => word === written[i]);
}

/** True when the command text begins with exactly these words, each written plainly. */
function startsWithPlainWords(command: string, words: string[]): boolean {
  return (
    startsWithWords(command, words) &&
    words.every((word) => PLAIN_PREFIX_WORD.test(word))
  );
}

/** Wrapper or interpreter binaries that execute arbitrary payloads. */
const WRAPPER_BINARIES = new Set([
  "env",
  "sudo",
  "doas",
  "su",
  "timeout",
  "xargs",
  "eval",
  "exec",
  "nohup",
  "nice",
  "fish",
  "dash",
  "pwsh",
  "cmd",
  "python",
  "python3",
  "ruby",
  "perl",
  "php",
  "osascript",
  // Shell words that run whatever command follows them.
  "command",
  "builtin",
  "noglob",
  "nocorrect",
  "time",
  "repeat",
  "coproc",
  "emulate",
  "-",
]);

/** Shell/runtime binaries that may only generalize when given an explicit script path. */
const SCRIPT_RUNNERS = new Set(["bash", "sh", "zsh", "node"]);

/** Interpreter binaries that can suggest a script-path candidate (non-default). */
const INTERPRETER_SCRIPT_CANDIDATES = new Set(["python", "python3", "ruby", "perl", "php"]);

/** Destructive or arbitrary I/O commands kept at exact-match granularity. */
const EXACT_ONLY_BINARIES = new Set([
  "rm",
  "rmdir",
  "mv",
  "cp",
  "chmod",
  "chown",
  "chgrp",
  "dd",
  "mkfs",
  "kill",
  "pkill",
  "killall",
  "curl",
  "wget",
  "ssh",
  "scp",
  "rsync",
  "open",
  "launchctl",
  "systemctl",
]);

/** Binaries whose subcommands have a nested action word (e.g. `gh run view`). */
const THREE_TOKEN_SUBCOMMAND_GROUPS: Record<string, Set<string>> = {
  gh: new Set([
    "run",
    "pr",
    "issue",
    "release",
    "workflow",
    "repo",
    "cache",
    "secret",
    "variable",
  ]),
  npm: new Set(["run", "run-script"]),
  pnpm: new Set(["run"]),
  yarn: new Set(["run"]),
  mise: new Set(["exec", "run"]),
};

const VALID_ACTIONS = new Set<AntigravityPermissionAction>([
  "command",
  "mcp",
  "read_file",
  "write_file",
  "read_url",
  "execute_url",
  "download_url",
  "unsandboxed",
]);

const SENSITIVE_PATH_SEGMENT =
  /(^|[._-])(env|ssh|aws|gnupg|kube|netrc|npmrc|pypirc|secret|credential|token|key)([._-]|$)/i;

function tokenizeSimpleCommand(command: string): string[] | null {
  const tokens: string[] = [];
  let current = "";
  let quote: "'" | '"' | null = null;
  for (let i = 0; i < command.length; i++) {
    const ch = command[i];
    if (quote) {
      if (ch === "\\" && quote === '"' && i + 1 < command.length) {
        current += command[++i];
      } else if (ch === quote) {
        quote = null;
      } else {
        current += ch;
      }
      continue;
    }
    if (ch === "'" || ch === '"') {
      quote = ch;
      continue;
    }
    if (/\s/.test(ch)) {
      if (current.length > 0) {
        tokens.push(current);
        current = "";
      }
      continue;
    }
    current += ch;
  }
  if (quote !== null) return null;
  if (current.length > 0) tokens.push(current);
  return tokens;
}

/**
 * Derives the session grant key for a shell command, matching `agy` CLI's
 * prefix generalization for safe single commands (e.g. `git push`, `dart format`,
 * `gh run view`, `node scripts/release/monitor.mjs`) and falling back to an
 * exact match whenever shell composition, wrappers, or destructive commands are
 * present.
 */
export function extractAntigravityCommandGrantKey(rawCommand: string): string {
  const trimmed = rawCommand.trim();
  if (!trimmed) return "";
  const exact = `exact:${trimmed}`;
  if (hasUnsafePrefixShellSyntax(trimmed)) return exact;
  // `trim()` also drops whitespace that a shell keeps as part of a word.
  if (trimmed !== rawCommand.replace(/^[ \t\r\n]+|[ \t\r\n]+$/g, "")) {
    return exact;
  }

  const tokens = tokenizeSimpleCommand(trimmed);
  if (!tokens || tokens.length < 2) return exact;
  // The remembered prefix is the first `count` words, and only if the command
  // spells them plainly; anything else stays exact-match.
  const prefix = (count: number): string => {
    const words = tokens.slice(0, count);
    return startsWithPlainWords(trimmed, words)
      ? `prefix:${words.join(" ")}`
      : exact;
  };

  const first = tokens[0];
  // Inline env assignments (`FOO=bar cmd`) stay exact-match.
  if (first.includes("=")) return exact;
  // Lowercased: on a case-insensitive file system `RM` runs `rm`.
  const bin = basename(first).toLowerCase();
  if (WRAPPER_BINARIES.has(bin) || EXACT_ONLY_BINARIES.has(bin)) return exact;

  if (SCRIPT_RUNNERS.has(bin)) {
    const script = tokens[1];
    // Inline `-c` / `-e` flags stay exact-match; explicit script paths generalize.
    if (!script || script.startsWith("-")) return exact;
    return prefix(2);
  }

  // `git -C <dir> <subcmd> ...` keeps the target directory in the prefix.
  if (bin === "git" && tokens[1] === "-C") {
    const dir = tokens[2];
    const subcmd = tokens[3];
    if (!dir || !subcmd || subcmd.startsWith("-")) return exact;
    return prefix(4);
  }

  const second = tokens[1];
  if (!second || second.startsWith("-")) return exact;

  const nested = THREE_TOKEN_SUBCOMMAND_GROUPS[bin];
  if (nested?.has(second)) {
    const third = tokens[2];
    if (third && !third.startsWith("-")) {
      return prefix(3);
    }
  }

  return prefix(2);
}

/**
 * Whether [path] names git's own data: a `.git` directory or file, anything
 * in one, or a `HEAD` file. With `objects/` and `refs/` beside it, git takes
 * a directory that holds a `HEAD` for a repository and reads the `config`
 * there, `.git` or not. Names are compared the way git itself guards `.git`
 * (`core.protectNTFS`, `core.protectHFS`): without case, without the
 * characters HFS+ ignores, without a stream suffix or trailing dots and
 * spaces, and as the short name `git~1`.
 */
function isGitDataPath(path: string): boolean {
  const names = path
    .split(/[\\/]/)
    .map((name) =>
      name
        .toLowerCase()
        .replace(/[\u200c-\u200f\u202a-\u202e\u206a-\u206f\ufeff]/g, "")
        .replace(/:.*$/, "")
        .replace(/[. ]+$/, ""),
    )
    .filter((name) => name.length > 0);
  return (
    names.some((name) => name === ".git" || /^git~\d+$/.test(name)) ||
    names.at(-1) === "head"
  );
}

/**
 * Where a write to the path [names] below the directory [root] ends up once
 * the links on the way are followed, or undefined when that is outside
 * [root] or cannot be told. [root] itself has no link in it. Only names
 * inside [root] are looked at: a link is read, never followed to the place
 * it points to, so a link to a network or automounted directory costs
 * nothing here.
 */
function resolveInside(root: string, names: readonly string[]): string | undefined {
  const pending = [...names];
  let current = root;
  for (let links = 0; pending.length > 0; ) {
    const name = pending.shift() as string;
    if (name === "..") {
      if (current === root) return undefined;
      current = dirname(current);
      continue;
    }
    const next = join(current, name);
    let link: string | undefined;
    try {
      if (lstatSync(next).isSymbolicLink()) link = readlinkSync(next);
    } catch (err) {
      const { code } = err as NodeJS.ErrnoException;
      if (code !== "ENOENT" && code !== "ENOTDIR") return undefined;
      // Not there yet: the rest of the path is new.
      return pending.includes("..") ? undefined : join(next, ...pending);
    }
    if (link === undefined) {
      current = next;
      continue;
    }
    if (++links > 40) return undefined;
    if (isAbsolute(link)) {
      // Followed only when it is spelled as a place in the directory.
      if (link !== root && !link.startsWith(root + sep)) return undefined;
      pending.unshift(...pathNames(link.slice(root.length)));
      current = root;
    } else {
      pending.unshift(...pathNames(link));
    }
  }
  return current;
}

/** The names a path consists of. A backslash separates them on Windows only. */
function pathNames(path: string): string[] {
  return path
    .split(sep === "\\" ? /[\\/]/ : "/")
    .filter((name) => name.length > 0 && name !== ".");
}

/**
 * Whether a session-wide approval of file edits covers a write to [filePath].
 *
 * It covers the files of the session's working directories [roots], which an
 * agent in an edit-accepting mode changes without asking, and nothing else.
 * Not covered, so that the user is asked each time:
 * - a path that is not spelled as a file in one of [roots] (as the session
 *   names the directory or as the filesystem does), a relative path and a
 *   path with `..`. Such a path is not looked up at all;
 * - a path on which a link leads out of the directory;
 * - git's own data, anywhere (see isGitDataPath): git runs the programs its
 *   configuration and hooks name, and the Bridge runs git by itself
 *   (`git status` when a session screen opens and after every turn);
 * - the Bridge's and Antigravity's own data, which hold approvals.
 */
export function isSessionEditGrantPath(
  filePath: string,
  roots: readonly string[],
  home = homedir(),
): boolean {
  if (!isAbsolute(filePath) || filePath.split(/[\\/]/).includes("..")) return false;
  if (isGitDataPath(filePath)) return false;
  const ownData = [bridgeDataDir(home), join(home, ".gemini")];
  return roots.some((root) => {
    if (!root) return false;
    const dir = canonicalPath(root);
    const spelling = [root, dir].find((name) =>
      isPathWithinAllowedDirectory(filePath, name),
    );
    if (spelling === undefined) return false;
    const target = resolveInside(dir, pathNames(relative(spelling, filePath)));
    return (
      target !== undefined &&
      target !== dir &&
      !isGitDataPath(target) &&
      !ownData.some((data) => isWithinDirectory(target, data))
    );
  });
}

export function parseAntigravityPermissionRule(
  raw: string,
): { action: AntigravityPermissionAction; target: string } | null {
  const trimmed = raw.trim();
  const open = trimmed.indexOf("(");
  if (open <= 0 || !trimmed.endsWith(")")) return null;
  const action = trimmed.slice(0, open) as AntigravityPermissionAction;
  if (!VALID_ACTIONS.has(action)) return null;
  const target = trimmed.slice(open + 1, -1);
  if (!target.trim()) return null;
  return { action, target };
}

export function validateAntigravityPermissionRule(
  raw: string,
): { ok: true; rule: string } | { ok: false; error: string } {
  const trimmed = raw.trim();
  if (!trimmed) {
    return { ok: false, error: "Permission rule must not be empty." };
  }
  if (/[\u0000\r\n]/.test(trimmed)) {
    return { ok: false, error: "Permission rule must be a single line." };
  }
  const parsed = parseAntigravityPermissionRule(trimmed);
  if (!parsed) {
    return {
      ok: false,
      error:
        "Rule must follow action(target) format (command, mcp, read_file, write_file, read_url, execute_url, download_url).",
    };
  }
  if (parsed.action === "mcp") {
    if (parsed.target !== "*" && !/^[^/\s]+\/[^/\s]+$/.test(parsed.target)) {
      return {
        ok: false,
        error: "MCP rules must be mcp(server/tool), mcp(server/*), or mcp(*).",
      };
    }
  }
  if (
    (parsed.action === "command" || parsed.action === "unsandboxed") &&
    parsed.target.startsWith("regex:")
  ) {
    const pattern = parsed.target.slice("regex:".length);
    if (!pattern) {
      return { ok: false, error: "Regex command rule must include a pattern." };
    }
    try {
      new RegExp(pattern);
    } catch {
      return { ok: false, error: "Invalid regular expression in command rule." };
    }
  }
  return { ok: true, rule: trimmed };
}

function isSensitiveFilePath(filePath: string): boolean {
  const segments = normalize(filePath)
    .split(/[\\/]/)
    .filter((segment) => segment.length > 0);
  return segments.some(
    (segment) =>
      segment === ".git" ||
      segment.startsWith(".env") ||
      SENSITIVE_PATH_SEGMENT.test(segment),
  );
}

function isBroadDirectory(dirPath: string, home = homedir()): boolean {
  const normDir = normalize(dirPath).replace(/[\\/]+$/, "") || "/";
  const normHome = normalize(home).replace(/[\\/]+$/, "");
  if (normDir === "/" || normDir === "." || normDir === normHome) return true;
  if (
    normDir === "/tmp" ||
    normDir === "/private/tmp" ||
    normDir === "/Users" ||
    normDir === "/home" ||
    normDir === "/var" ||
    normDir === "/etc"
  ) {
    return true;
  }
  return false;
}

function extractUrlTarget(
  rawUrl: string,
  action: "read_url" | "execute_url" | "download_url",
): string | null {
  const trimmed = rawUrl.trim();
  if (!trimmed) return null;
  try {
    const parsed = new URL(
      /^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(trimmed)
        ? trimmed
        : `https://${trimmed}`,
    );
    const hostname = parsed.hostname.toLowerCase();
    if (!hostname) return null;
    if (
      (action === "execute_url" || action === "download_url") &&
      (hostname === "localhost" || hostname === "127.0.0.1") &&
      parsed.port
    ) {
      return `${hostname}:${parsed.port}`;
    }
    return hostname;
  } catch {
    return null;
  }
}

function inferUrlAction(
  rawToolName: string,
  toolName: string,
): "read_url" | "execute_url" | "download_url" {
  const lower = `${rawToolName} ${toolName}`.toLowerCase();
  if (lower.includes("download")) return "download_url";
  if (
    lower.includes("execute_url") ||
    lower.includes("browser") ||
    lower.includes("navigate") ||
    lower.includes("open_url")
  ) {
    return "execute_url";
  }
  return "read_url";
}

function uniqueStrings(items: readonly string[]): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  for (const item of items) {
    if (!item || seen.has(item)) continue;
    seen.add(item);
    out.push(item);
  }
  return out;
}

/**
 * Extracts suggested and alternative permanent permission rules for an
 * Antigravity `session/request_permission` event.
 */
export function buildAntigravityPermissionCandidates(
  event: AntigravityPermissionRequestedEvent,
  home = homedir(),
): AntigravityPermissionCandidates | null {
  // 1. MCP tools
  if (event.mcpServer && event.mcpTool) {
    const exact = `mcp(${event.mcpServer}/${event.mcpTool})`;
    const serverWide = `mcp(${event.mcpServer}/*)`;
    return {
      action: "mcp",
      suggestedRule: exact,
      candidateRules: [exact, serverWide],
      targetSummary: `${event.mcpServer}/${event.mcpTool}`,
      rawTarget: `${event.mcpServer}/${event.mcpTool}`,
    };
  }

  // 2. Shell commands
  if (event.toolKind === "execute" && event.command?.trim()) {
    const trimmed = event.command.trim();
    const grantKey = extractAntigravityCommandGrantKey(trimmed);
    const exactRule = `command(${trimmed})`;
    if (grantKey.startsWith("prefix:")) {
      const prefix = grantKey.slice("prefix:".length);
      const prefixRule = `command(${prefix})`;
      return {
        action: "command",
        suggestedRule: prefixRule,
        candidateRules: uniqueStrings([prefixRule, exactRule]),
        targetSummary: trimmed,
        rawTarget: trimmed,
      };
    }
    const alternatives = [exactRule];
    if (!hasUnsafePrefixShellSyntax(trimmed)) {
      const tokens = tokenizeSimpleCommand(trimmed);
      if (tokens && tokens.length >= 2) {
        const first = tokens[0];
        const second = tokens[1];
        const bin = basename(first);
        if (
          INTERPRETER_SCRIPT_CANDIDATES.has(bin) &&
          second &&
          !second.startsWith("-") &&
          startsWithPlainWords(trimmed, [first, second])
        ) {
          alternatives.push(`command(${first} ${second})`);
        }
      }
    }
    return {
      action: "command",
      suggestedRule: exactRule,
      candidateRules: uniqueStrings(alternatives),
      targetSummary: trimmed,
      rawTarget: trimmed,
    };
  }

  // 3. URL tools (read_url / execute_url / download_url)
  if (event.url?.trim()) {
    const action = inferUrlAction(event.rawToolName ?? "", event.toolName);
    const host = extractUrlTarget(event.url, action);
    if (host) {
      const rule = `${action}(${host})`;
      return {
        action,
        suggestedRule: rule,
        candidateRules: [rule],
        targetSummary: event.url.trim(),
        rawTarget: event.url.trim(),
      };
    }
  }

  // 4. File read / write
  if (
    (event.toolKind === "read" || event.toolKind === "edit") &&
    event.filePath?.trim()
  ) {
    const action: AntigravityPermissionAction =
      event.toolKind === "edit" ? "write_file" : "read_file";
    const filePath = event.filePath.trim();
    const fileRule = `${action}(${filePath})`;
    const parentDir = dirname(filePath);
    const canBroaden =
      parentDir !== filePath &&
      !isSensitiveFilePath(filePath) &&
      !isBroadDirectory(parentDir, home);
    const dirRule = canBroaden ? `${action}(${parentDir})` : undefined;
    const suggestedRule = dirRule ?? fileRule;
    return {
      action,
      suggestedRule,
      candidateRules: uniqueStrings(
        dirRule ? [dirRule, fileRule] : [fileRule],
      ),
      targetSummary: filePath,
      rawTarget: filePath,
    };
  }

  return null;
}

function normalizePathForMatch(p: string): string {
  const withoutDrive = p.replace(/^[A-Za-z]:/, "").replace(/\\/g, "/");
  return withoutDrive.replace(/\/+$/, "") || "/";
}

function commandTokensMatchPrefix(command: string, prefix: string): boolean {
  const cmd = command.trim();
  const pref = prefix.trim();
  if (!cmd || !pref) return false;
  if (cmd === pref) return true;
  if (hasUnsafePrefixShellSyntax(cmd)) return false;
  const cmdTokens = tokenizeSimpleCommand(cmd);
  const prefTokens = tokenizeSimpleCommand(pref);
  if (!cmdTokens || !prefTokens || prefTokens.length > cmdTokens.length) {
    return false;
  }
  for (let i = 0; i < prefTokens.length; i++) {
    if (cmdTokens[i] !== prefTokens[i]) return false;
  }
  // The words must also be spelled that way, not produced by removing quotes.
  return startsWithWords(cmd, prefTokens);
}

function regexCommandMatches(command: string, pattern: string): boolean {
  try {
    const re = new RegExp(`^(?:${pattern})$`);
    if (re.test(command.trim())) return true;
    const tokens = tokenizeSimpleCommand(command.trim());
    const patternTokens = pattern.trim().split(/\s+/);
    if (!tokens || patternTokens.length > tokens.length) return false;
    for (let i = 0; i < patternTokens.length; i++) {
      if (!new RegExp(`^(?:${patternTokens[i]})$`).test(tokens[i])) {
        return false;
      }
    }
    return true;
  } catch {
    return false;
  }
}

/**
 * Best-effort check whether an existing Antigravity permission rule covers
 * a specific action/target observation.
 */
export function doesRuleCoverTarget(
  ruleString: string,
  action: AntigravityPermissionAction,
  rawTarget: string,
): boolean {
  const parsed = parseAntigravityPermissionRule(ruleString);
  if (!parsed) return false;

  // `write_file` implicitly covers `read_file` for the same path.
  const actionMatches =
    parsed.action === action ||
    (action === "read_file" && parsed.action === "write_file") ||
    (action === "command" && parsed.action === "unsandboxed");
  if (!actionMatches) return false;

  if (parsed.target === "*") return true;

  switch (action) {
    case "mcp": {
      if (parsed.target === rawTarget) return true;
      const slash = parsed.target.indexOf("/");
      if (slash > 0 && parsed.target.slice(slash + 1) === "*") {
        const server = parsed.target.slice(0, slash);
        return rawTarget.startsWith(`${server}/`);
      }
      return false;
    }
    case "command":
    case "unsandboxed": {
      if (parsed.target.startsWith("regex:")) {
        return regexCommandMatches(rawTarget, parsed.target.slice("regex:".length));
      }
      return commandTokensMatchPrefix(rawTarget, parsed.target);
    }
    case "read_file":
    case "write_file": {
      const rulePath = normalizePathForMatch(parsed.target);
      const targetPath = normalizePathForMatch(rawTarget);
      if (targetPath === rulePath) return true;
      return targetPath.startsWith(`${rulePath}/`);
    }
    case "read_url":
    case "execute_url":
    case "download_url": {
      const host = extractUrlTarget(rawTarget, action) ?? rawTarget.toLowerCase();
      const ruleHost = parsed.target.toLowerCase();
      if (host === ruleHost) return true;
      if (ruleHost.includes(":")) return false;
      const hostWithoutPort = host.split(":")[0];
      return (
        hostWithoutPort === ruleHost ||
        hostWithoutPort.endsWith(`.${ruleHost}`)
      );
    }
  }
}

export function findCoveringRule(
  rules: readonly string[],
  action: AntigravityPermissionAction,
  rawTarget: string,
  suggestedRule?: string,
): string | undefined {
  if (suggestedRule && rules.includes(suggestedRule)) return suggestedRule;
  return rules.find((rule) => doesRuleCoverTarget(rule, action, rawTarget));
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function stringArray(value: unknown): string[] {
  if (!Array.isArray(value)) return [];
  return value.filter((item): item is string => typeof item === "string" && item.trim().length > 0);
}

/**
 * Safely reads and atomically updates `userSettings.globalPermissionGrants` in
 * `~/.gemini/config/config.json`, preserving all unknown fields.
 */
export class AntigravityConfigPermissionsStore {
  readonly filePath: string;
  private writing: Promise<unknown> = Promise.resolve();

  constructor(
    filePath = join(homedir(), ".gemini", "config", "config.json"),
  ) {
    this.filePath = filePath;
  }

  async read(): Promise<AntigravityPermissionLists> {
    const raw = await this.readDocument();
    return this.extractLists(raw);
  }

  update(
    action: "add" | "remove",
    list: AntigravityPermissionList,
    rawRule: string,
  ): Promise<AntigravityPermissionLists> {
    const trimmed = rawRule.trim();
    if (action === "add") {
      const validated = validateAntigravityPermissionRule(trimmed);
      if (!validated.ok) {
        return Promise.reject(new Error(validated.error));
      }
    } else if (!trimmed) {
      return Promise.reject(new Error("Permission rule must not be empty."));
    }

    const op = this.writing.then(() =>
      this.applyUpdate(action, list, trimmed),
    );
    this.writing = op.then(
      () => undefined,
      () => undefined,
    );
    return op;
  }

  private async readDocument(): Promise<Record<string, unknown>> {
    let text: string;
    try {
      text = await readFile(this.filePath, "utf8");
    } catch (err) {
      const code = (err as NodeJS.ErrnoException).code;
      if (code === "ENOENT") return {};
      throw err;
    }
    const cleaned = text.replace(/^\uFEFF/, "");
    if (!cleaned.trim()) return {};
    const parsed: unknown = JSON.parse(cleaned);
    if (!isRecord(parsed)) {
      throw new Error("Antigravity config.json root must be a JSON object.");
    }
    return parsed;
  }

  private extractLists(doc: Record<string, unknown>): AntigravityPermissionLists {
    const userSettings = isRecord(doc.userSettings) ? doc.userSettings : {};
    const grants = isRecord(userSettings.globalPermissionGrants)
      ? userSettings.globalPermissionGrants
      : {};
    return {
      allow: stringArray(grants.allow),
      ask: stringArray(grants.ask),
      deny: stringArray(grants.deny),
    };
  }

  private async applyUpdate(
    action: "add" | "remove",
    list: AntigravityPermissionList,
    rule: string,
  ): Promise<AntigravityPermissionLists> {
    const doc = await this.readDocument();
    const userSettings = isRecord(doc.userSettings)
      ? { ...doc.userSettings }
      : {};
    const grants = isRecord(userSettings.globalPermissionGrants)
      ? { ...userSettings.globalPermissionGrants }
      : {};
    const current = stringArray(grants[list]);
    let next: string[];
    if (action === "add") {
      next = current.includes(rule) ? current : [...current, rule];
    } else {
      next = current.filter((item) => item !== rule);
    }
    grants[list] = next;
    userSettings.globalPermissionGrants = grants;
    const updatedDoc: Record<string, unknown> = {
      ...doc,
      userSettings,
    };

    await mkdir(dirname(this.filePath), { recursive: true });
    const tmp = `${this.filePath}.${randomUUID()}.tmp`;
    await writeFile(tmp, `${JSON.stringify(updatedDoc, null, 2)}\n`, "utf8");
    await rename(tmp, this.filePath);
    return this.extractLists(updatedDoc);
  }
}

interface HistoryStoreData {
  version: 1;
  entries: AntigravityApprovalHistoryEntry[];
}

const MAX_HISTORY_ENTRIES = 200;
const MAX_SESSION_IDS_PER_ENTRY = 20;

/**
 * Remembers Antigravity permission requests observed by the Bridge in
 * `~/.ccpocket/antigravity-approval-history.json` so users can promote frequent
 * prompts to permanent rules in `~/.gemini/config/config.json`.
 */
export class AntigravityApprovalHistoryStore {
  private readonly filePath: string;
  private entries = new Map<string, AntigravityApprovalHistoryEntry>();
  private toolUseToEntryId = new Map<string, string>();
  private writing: Promise<void> = Promise.resolve();

  constructor(private readonly dirPath = join(homedir(), ".ccpocket")) {
    this.filePath = join(dirPath, "antigravity-approval-history.json");
  }

  async init(): Promise<void> {
    try {
      const parsed = JSON.parse(
        await readFile(this.filePath, "utf8"),
      ) as HistoryStoreData;
      if (parsed.version === 1 && Array.isArray(parsed.entries)) {
        const loaded = new Map<string, AntigravityApprovalHistoryEntry>();
        for (const entry of parsed.entries) {
          if (entry && typeof entry.id === "string" && entry.suggestedRule) {
            loaded.set(entry.id, entry);
          }
        }
        for (const [id, entry] of this.entries) {
          loaded.set(id, entry);
        }
        this.entries = loaded;
        this.trimToLimit();
      }
    } catch {
      // Missing or unreadable: start empty.
    }
  }

  recordRequest(
    event: AntigravityPermissionRequestedEvent,
    context: { sessionId?: string; projectPath?: string },
    now = Date.now(),
  ): AntigravityApprovalHistoryEntry | null {
    const candidates = buildAntigravityPermissionCandidates(event);
    if (!candidates) return null;

    const id = `${candidates.action}:${candidates.suggestedRule}`;
    const existing = this.entries.get(id);
    const sessionIds = existing ? [...existing.sessionIds] : [];
    if (context.sessionId) {
      const idx = sessionIds.indexOf(context.sessionId);
      if (idx >= 0) sessionIds.splice(idx, 1);
      sessionIds.unshift(context.sessionId);
      if (sessionIds.length > MAX_SESSION_IDS_PER_ENTRY) {
        sessionIds.length = MAX_SESSION_IDS_PER_ENTRY;
      }
    }

    const entry: AntigravityApprovalHistoryEntry = {
      id,
      action: candidates.action,
      suggestedRule: candidates.suggestedRule,
      candidateRules: uniqueStrings([
        ...candidates.candidateRules,
        ...(existing?.candidateRules ?? []),
      ]).slice(0, 6),
      toolName: event.toolName,
      targetSummary: candidates.targetSummary,
      lastRawTarget: candidates.rawTarget,
      count: (existing?.count ?? 0) + 1,
      firstSeenAt: existing?.firstSeenAt ?? now,
      lastSeenAt: now,
      ...(context.sessionId
        ? { lastSessionId: context.sessionId }
        : existing?.lastSessionId
          ? { lastSessionId: existing.lastSessionId }
          : {}),
      sessionIds,
      ...(context.projectPath
        ? { lastProjectPath: context.projectPath }
        : existing?.lastProjectPath
          ? { lastProjectPath: existing.lastProjectPath }
          : {}),
      ...(event.permissionMode
        ? { lastPermissionMode: event.permissionMode }
        : existing?.lastPermissionMode
          ? { lastPermissionMode: existing.lastPermissionMode }
          : {}),
      ...(existing?.lastDecision ? { lastDecision: existing.lastDecision } : {}),
      ...(event.autoReview ? { lastAutoReview: event.autoReview } : {}),
    };

    this.entries.delete(id);
    this.entries.set(id, entry);
    this.toolUseToEntryId.set(event.toolUseId, id);
    if (this.toolUseToEntryId.size > 500) {
      const oldestKey = this.toolUseToEntryId.keys().next();
      if (!oldestKey.done) this.toolUseToEntryId.delete(oldestKey.value);
    }
    this.trimToLimit();
    void this.save();
    return entry;
  }

  recordDecision(
    toolUseId: string,
    decision: "approved" | "approved_for_session" | "rejected",
  ): Promise<void> {
    const entryId = this.toolUseToEntryId.get(toolUseId);
    if (!entryId) return Promise.resolve();
    this.toolUseToEntryId.delete(toolUseId);
    const existing = this.entries.get(entryId);
    if (!existing) return Promise.resolve();
    this.entries.set(entryId, { ...existing, lastDecision: decision });
    return this.save();
  }

  dismiss(id: string): Promise<void> {
    if (!this.entries.delete(id)) return Promise.resolve();
    return this.save();
  }

  clear(): Promise<void> {
    if (this.entries.size === 0) return Promise.resolve();
    this.entries.clear();
    return this.save();
  }

  /** Waits for any in-flight disk writes to finish. */
  flush(): Promise<void> {
    return this.writing;
  }

  list(
    permissions: AntigravityPermissionLists,
    options?: { sessionId?: string },
  ): AntigravityApprovalHistoryView[] {
    const sessionId = options?.sessionId;
    const views: AntigravityApprovalHistoryView[] = [];
    for (const entry of this.entries.values()) {
      const alreadyAllowed = Boolean(
        findCoveringRule(
          permissions.allow,
          entry.action,
          entry.lastRawTarget,
          entry.suggestedRule,
        ),
      );
      const denyRule = findCoveringRule(
        permissions.deny,
        entry.action,
        entry.lastRawTarget,
        entry.suggestedRule,
      );
      const askRule =
        !denyRule
          ? findCoveringRule(
              permissions.ask,
              entry.action,
              entry.lastRawTarget,
              entry.suggestedRule,
            )
          : undefined;
      let blockedBy: AntigravityPermissionConflict | undefined;
      if (denyRule) {
        blockedBy = { list: "deny", rule: denyRule };
      } else if (askRule) {
        blockedBy = { list: "ask", rule: askRule };
      } else {
        const triggerType = entry.lastAutoReview?.trigger?.type?.toLowerCase();
        const triggerRule = entry.lastAutoReview?.trigger?.rule?.trim();
        if (triggerType === "deny_rule") {
          blockedBy = { list: "deny", rule: triggerRule || "deny rule" };
        } else if (triggerType === "ask_rule" || triggerType === "policy_rule") {
          blockedBy = { list: "ask", rule: triggerRule || "ask rule" };
        }
      }

      views.push({
        ...entry,
        alreadyAllowed,
        ...(blockedBy ? { blockedBy } : {}),
      });
    }

    views.sort((a, b) => {
      if (sessionId) {
        const aInSession = a.sessionIds.includes(sessionId) ? 1 : 0;
        const bInSession = b.sessionIds.includes(sessionId) ? 1 : 0;
        if (aInSession !== bInSession) return bInSession - aInSession;
      }
      if (a.alreadyAllowed !== b.alreadyAllowed) {
        return a.alreadyAllowed ? 1 : -1;
      }
      if (b.count !== a.count) return b.count - a.count;
      return b.lastSeenAt - a.lastSeenAt;
    });
    return views;
  }

  private trimToLimit(): void {
    if (this.entries.size <= MAX_HISTORY_ENTRIES) return;
    const sorted = [...this.entries.values()].sort(
      (a, b) => b.lastSeenAt - a.lastSeenAt,
    );
    this.entries = new Map(
      sorted.slice(0, MAX_HISTORY_ENTRIES).map((entry) => [entry.id, entry]),
    );
  }

  private save(): Promise<void> {
    this.writing = this.writing.then(() => this.persist()).catch((err) => {
      console.warn("[antigravity-permissions] Failed to save approval history:", err);
    });
    return this.writing;
  }

  private async persist(): Promise<void> {
    await mkdir(this.dirPath, { recursive: true });
    const data: HistoryStoreData = {
      version: 1,
      entries: [...this.entries.values()],
    };
    const tmp = `${this.filePath}.${randomUUID()}.tmp`;
    await writeFile(tmp, JSON.stringify(data, null, 2), "utf8");
    await rename(tmp, this.filePath);
  }
}
