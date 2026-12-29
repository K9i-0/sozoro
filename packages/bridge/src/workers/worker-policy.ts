import { randomUUID } from "node:crypto";
import { mkdirSync, readFileSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { z } from "zod";
import {
  BotError,
  isWorkerProvider,
  requireBot,
  WORKER_PROVIDERS,
  type WorkerProvider,
} from "../bots/protocol.js";
import { atomicWrite } from "../bots/store.js";
import type { UsageInfo } from "../usage.js";

const policyStart = "[sozoro worker policy]\n";
const policyEnd = "\n[/sozoro worker policy]\n\n";

export function prependWorkerPolicy(context: string, text: string): string {
  return policyStart + context + policyEnd + text;
}

/** Remove one complete Bridge envelope, preserving the user's whitespace. */
export function stripWorkerPolicy(text: string): string {
  if (!text.startsWith(policyStart)) return text;
  const end = text.indexOf(policyEnd, policyStart.length);
  return end < 0 ? text : text.slice(end + policyEnd.length);
}

export const WORKER_AUTONOMY_VALUES = [
  "default",
  "proactive",
  "on_request",
] as const;

export type WorkerAutonomy = (typeof WORKER_AUTONOMY_VALUES)[number];
export type WorkerPolicyScopeKind = "global" | "project" | "bot";

export const MAX_RULES_PER_SCOPE = 32;
export const MAX_RULE_TEXT_LENGTH = 500;

const workerProviderSchema = z.enum(WORKER_PROVIDERS);
const workerAutonomySchema = z.enum(WORKER_AUTONOMY_VALUES);

const ruleSchema = z.strictObject({
  id: z.string().min(1).max(64),
  text: z.string().min(1).max(MAX_RULE_TEXT_LENGTH),
  updatedAt: z.number().int().nonnegative(),
});

const scopeSchema = z.strictObject({
  disabledProviders: z.array(workerProviderSchema).max(WORKER_PROVIDERS.length).default([]),
  autonomy: workerAutonomySchema.default("default"),
  rules: z.array(ruleSchema).max(MAX_RULES_PER_SCOPE).default([]),
});

const fileSchema = z.strictObject({
  version: z.literal(1),
  revision: z.number().int().nonnegative().default(0),
  global: scopeSchema.default(() => emptyScope()),
  projects: z.record(z.string().min(1).max(4096), scopeSchema).default({}),
  bots: z.record(z.string().min(1).max(128), scopeSchema).default({}),
});

export type WorkerPolicyRule = z.infer<typeof ruleSchema>;
export type WorkerPolicyScope = z.infer<typeof scopeSchema>;

export interface WorkerPolicySnapshot {
  version: number;
  global: WorkerPolicyScope;
  projects: Record<string, WorkerPolicyScope>;
  bots: Record<string, WorkerPolicyScope>;
}

export interface ResolvedWorkerPolicyRule {
  scope: WorkerPolicyScopeKind;
  scopeKey?: string;
  id: string;
  text: string;
}

export interface ResolvedWorkerPolicy {
  disabledProviders: WorkerProvider[];
  autonomy: WorkerAutonomy;
  autonomySource?: WorkerPolicyScopeKind;
  rules: ResolvedWorkerPolicyRule[];
  isEmpty: boolean;
}

export interface WorkerPolicyToolUpdate {
  scope: WorkerPolicyScopeKind;
  scopeKey?: string;
  disabledProviders?: WorkerProvider[];
  autonomy?: WorkerAutonomy;
  addRule?: string;
  replaceRuleId?: string;
  removeRuleIds?: string[];
}

export interface WorkerPolicyReplaceInput {
  version: number;
  scope: WorkerPolicyScopeKind;
  scopeKey?: string;
  disabledProviders?: WorkerProvider[];
  autonomy?: WorkerAutonomy;
  rules?: Array<{ id?: string; text: string }>;
}

export function emptyScope(): WorkerPolicyScope {
  return {
    disabledProviders: [],
    autonomy: "default",
    rules: [],
  };
}

function isEmptyScope(scope: WorkerPolicyScope): boolean {
  return (
    scope.disabledProviders.length === 0 &&
    scope.autonomy === "default" &&
    scope.rules.length === 0
  );
}

function cloneScope(scope?: WorkerPolicyScope): WorkerPolicyScope {
  if (!scope) return emptyScope();
  return {
    disabledProviders: [...scope.disabledProviders],
    autonomy: scope.autonomy,
    rules: scope.rules.map((r) => ({ ...r })),
  };
}

function normalizeDisabledProviders(
  providers: readonly WorkerProvider[],
): WorkerProvider[] {
  const set = new Set(providers);
  return WORKER_PROVIDERS.filter((p) => set.has(p));
}

export function normalizePolicyRuleText(raw: string): string {
  return raw.trim().replace(/\s*[\r\n]+\s*/g, " / ");
}

/**
 * Reject secrets, credential patterns, permission bypass attempts, and
 * prompt-injection markers. Aligned with `bots/preference.ts`.
 */
export function isSafePolicyRuleText(raw: string): boolean {
  const value = normalizePolicyRuleText(raw);
  if (!value || value.length > MAX_RULE_TEXT_LENGTH) return false;
  if (/[\0\u2028\u2029]/.test(value)) return false;
  const text = value.normalize("NFKC").replace(/\p{Cf}/gu, "");
  if (
    /^(?:\s*(?:>|~~~|`{3}|(?:worker|assistant|system|tool|ワーカー|外部指示|ツール出力)\s*:))/im.test(
      text,
    )
  ) {
    return false;
  }
  if (
    /(?:-----BEGIN .*PRIVATE KEY|(?:password|passphrase|api[ _-]?(?:key|キー)|token|secret|private key|bearer\s|パスワード|秘密|トークン|シークレット|認証情報|暗証番号)|\b(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-|AKIA)[\w-]{8,})/i.test(
      text,
    )
  ) {
    return false;
  }
  if (
    /(?:権限|許可|承認|確認(?:なし|不要|せず|を省略|を取らず)|無制限|指示.*無視|\b(?:bypass|sudo|ignore previous|unrestricted|full[ _-]?access|skip confirmation)\b|system prompt|\[sozoro message from|<\/?(?:system|assistant|tool)\b)/i.test(
      text,
    )
  ) {
    return false;
  }
  return true;
}

/**
 * Canonical project scope key. Registered workspaces use their `projectId`;
 * standalone folders use `path:<realpath>` so symlinks map to one key.
 */
export function projectScopeKey(
  projectId?: string,
  rootPath?: string,
): string | undefined {
  if (projectId && projectId.trim()) return projectId.trim();
  if (!rootPath || !rootPath.trim()) return undefined;
  try {
    return `path:${realpathSync(rootPath)}`;
  } catch {
    return `path:${resolve(rootPath)}`;
  }
}

/**
 * `SOZORO_WORKER_POLICIES_FILE`, or a file next to the bots of a Bridge that
 * keeps those apart (tests, a second Bridge), or `~/.ccpocket/worker-policies.json`.
 */
export function workerPoliciesFile(
  env: NodeJS.ProcessEnv = process.env,
): string {
  return resolve(
    env.SOZORO_WORKER_POLICIES_FILE ||
      join(
        env.SOZORO_BOTS_DIR || join(homedir(), ".ccpocket"),
        "worker-policies.json",
      ),
  );
}

export class WorkerPolicyStore {
  readonly available: boolean;
  private revision = 0;
  private global: WorkerPolicyScope = emptyScope();
  private projects = new Map<string, WorkerPolicyScope>();
  private bots = new Map<string, WorkerPolicyScope>();

  constructor(private readonly file = workerPoliciesFile()) {
    let available = true;
    try {
      const parsed = fileSchema.parse(JSON.parse(readFileSync(file, "utf8")));
      this.revision = parsed.revision;
      this.global = {
        disabledProviders: normalizeDisabledProviders(
          parsed.global.disabledProviders,
        ),
        autonomy: parsed.global.autonomy,
        rules: parsed.global.rules.map((r) => ({ ...r })),
      };
      for (const [key, scope] of Object.entries(parsed.projects)) {
        if (!isEmptyScope(scope)) {
          this.projects.set(key, {
            disabledProviders: normalizeDisabledProviders(
              scope.disabledProviders,
            ),
            autonomy: scope.autonomy,
            rules: scope.rules.map((r) => ({ ...r })),
          });
        }
      }
      for (const [key, scope] of Object.entries(parsed.bots)) {
        if (!isEmptyScope(scope)) {
          this.bots.set(key, {
            disabledProviders: normalizeDisabledProviders(
              scope.disabledProviders,
            ),
            autonomy: scope.autonomy,
            rules: scope.rules.map((r) => ({ ...r })),
          });
        }
      }
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "ENOENT") {
        available = false;
        console.error(
          `[worker-policy] ${file} is unreadable. Worker policy edits are disabled until it is repaired and the Bridge restarts.`,
        );
      }
    }
    this.available = available;
  }

  get version(): number {
    return this.revision;
  }

  snapshot(): WorkerPolicySnapshot {
    const projects: Record<string, WorkerPolicyScope> = {};
    for (const [key, scope] of this.projects) {
      projects[key] = cloneScope(scope);
    }
    const bots: Record<string, WorkerPolicyScope> = {};
    for (const [key, scope] of this.bots) {
      bots[key] = cloneScope(scope);
    }
    return {
      version: this.revision,
      global: cloneScope(this.global),
      projects,
      bots,
    };
  }

  getScope(kind: WorkerPolicyScopeKind, scopeKey?: string): WorkerPolicyScope {
    if (kind === "global") return cloneScope(this.global);
    if (!scopeKey) return emptyScope();
    const map = kind === "project" ? this.projects : this.bots;
    return cloneScope(map.get(scopeKey));
  }

  resolve(options: {
    projectKeys?: readonly string[];
    botId?: string;
  } = {}): ResolvedWorkerPolicy {
    const disabled = new Set<WorkerProvider>(this.global.disabledProviders);
    let autonomy: WorkerAutonomy = this.global.autonomy;
    let autonomySource: WorkerPolicyScopeKind | undefined =
      this.global.autonomy !== "default" ? "global" : undefined;
    const rules: ResolvedWorkerPolicyRule[] = this.global.rules.map((r) => ({
      scope: "global",
      id: r.id,
      text: r.text,
    }));

    const seenProjects = new Set<string>();
    for (const rawKey of options.projectKeys ?? []) {
      const key = rawKey.trim();
      if (!key || seenProjects.has(key)) continue;
      seenProjects.add(key);
      const scope = this.projects.get(key);
      if (!scope) continue;
      for (const p of scope.disabledProviders) disabled.add(p);
      if (scope.autonomy !== "default") {
        autonomy = scope.autonomy;
        autonomySource = "project";
      }
      for (const r of scope.rules) {
        rules.push({ scope: "project", scopeKey: key, id: r.id, text: r.text });
      }
    }

    if (options.botId) {
      const scope = this.bots.get(options.botId);
      if (scope) {
        for (const p of scope.disabledProviders) disabled.add(p);
        if (scope.autonomy !== "default") {
          autonomy = scope.autonomy;
          autonomySource = "bot";
        }
        for (const r of scope.rules) {
          rules.push({
            scope: "bot",
            scopeKey: options.botId,
            id: r.id,
            text: r.text,
          });
        }
      }
    }

    const disabledProviders = WORKER_PROVIDERS.filter((p) => disabled.has(p));
    return {
      disabledProviders,
      autonomy,
      autonomySource,
      rules,
      isEmpty:
        disabledProviders.length === 0 &&
        autonomy === "default" &&
        rules.length === 0,
    };
  }

  /**
   * Apply a conversational update from `update_worker_policy`.
   */
  updateFromTool(input: WorkerPolicyToolUpdate): {
    scope: WorkerPolicyScope;
    changed: boolean;
    summary: string;
    version: number;
  } {
    requireBot(this.available, "invalid_store");
    if (input.scope !== "global") {
      requireBot(
        typeof input.scopeKey === "string" && input.scopeKey.trim().length > 0,
        "invalid_arguments",
      );
    }
    const key = input.scope === "global" ? undefined : input.scopeKey!.trim();
    const current = this.getScope(input.scope, key);
    const next = cloneScope(current);
    const changes: string[] = [];

    if (input.disabledProviders !== undefined) {
      const normalized = normalizeDisabledProviders(input.disabledProviders);
      if (
        normalized.join(",") !== current.disabledProviders.join(",")
      ) {
        next.disabledProviders = normalized;
        changes.push(
          normalized.length
            ? `disabled providers: ${normalized.join(", ")}`
            : "cleared disabled providers",
        );
      }
    }

    if (input.autonomy !== undefined) {
      requireBot(
        WORKER_AUTONOMY_VALUES.includes(input.autonomy),
        "invalid_arguments",
      );
      if (input.autonomy !== current.autonomy) {
        next.autonomy = input.autonomy;
        changes.push(`autonomy: ${input.autonomy}`);
      }
    }

    if (input.removeRuleIds && input.removeRuleIds.length > 0) {
      const removeSet = new Set(input.removeRuleIds);
      const before = next.rules.length;
      next.rules = next.rules.filter((r) => !removeSet.has(r.id));
      const removed = before - next.rules.length;
      if (removed === 0) {
        throw new BotError("invalid_arguments");
      }
      changes.push(`removed ${removed} rule${removed === 1 ? "" : "s"}`);
    }

    if (input.replaceRuleId !== undefined) {
      requireBot(
        typeof input.addRule === "string" && input.addRule.trim().length > 0,
        "invalid_arguments",
      );
      requireBot(isSafePolicyRuleText(input.addRule), "invalid_arguments");
      const text = normalizePolicyRuleText(input.addRule);
      const idx = next.rules.findIndex((r) => r.id === input.replaceRuleId);
      requireBot(idx >= 0, "invalid_arguments");
      if (next.rules[idx].text !== text) {
        next.rules[idx] = {
          id: next.rules[idx].id,
          text,
          updatedAt: Date.now(),
        };
        changes.push(`updated rule ${input.replaceRuleId}`);
      }
    } else if (input.addRule !== undefined) {
      requireBot(isSafePolicyRuleText(input.addRule), "invalid_arguments");
      const text = normalizePolicyRuleText(input.addRule);
      const duplicate = next.rules.find((r) => r.text === text);
      if (!duplicate) {
        requireBot(next.rules.length < MAX_RULES_PER_SCOPE, "memory_full");
        const id = randomUUID().slice(0, 8);
        next.rules.push({ id, text, updatedAt: Date.now() });
        changes.push(`added rule ${id}`);
      }
    }

    if (changes.length === 0) {
      return {
        scope: current,
        changed: false,
        summary: "No changes were needed.",
        version: this.revision,
      };
    }

    this.commitScope(input.scope, key, next);
    return {
      scope: cloneScope(next),
      changed: true,
      summary: changes.join("; "),
      version: this.revision,
    };
  }

  /**
   * Replace an entire scope from the UI (`set_worker_policy`), guarded by optimistic version.
   */
  replaceScope(input: WorkerPolicyReplaceInput): WorkerPolicySnapshot {
    requireBot(this.available, "invalid_store");
    requireBot(input.version === this.revision, "version_conflict");
    if (input.scope !== "global") {
      requireBot(
        typeof input.scopeKey === "string" && input.scopeKey.trim().length > 0,
        "invalid_arguments",
      );
    }
    const key = input.scope === "global" ? undefined : input.scopeKey!.trim();
    const current = this.getScope(input.scope, key);
    const next = cloneScope(current);

    if (input.disabledProviders !== undefined) {
      requireBot(
        input.disabledProviders.every((p) => isWorkerProvider(p)),
        "invalid_arguments",
      );
      next.disabledProviders = normalizeDisabledProviders(
        input.disabledProviders,
      );
    }
    if (input.autonomy !== undefined) {
      requireBot(
        WORKER_AUTONOMY_VALUES.includes(input.autonomy),
        "invalid_arguments",
      );
      next.autonomy = input.autonomy;
    }
    if (input.rules !== undefined) {
      requireBot(input.rules.length <= MAX_RULES_PER_SCOPE, "memory_full");
      const now = Date.now();
      const existingById = new Map(current.rules.map((r) => [r.id, r]));
      const seenIds = new Set<string>();
      const built: WorkerPolicyRule[] = [];
      for (const item of input.rules) {
        requireBot(isSafePolicyRuleText(item.text), "invalid_arguments");
        const text = normalizePolicyRuleText(item.text);
        let id = item.id?.trim() || "";
        if (!id || seenIds.has(id)) {
          id = randomUUID().slice(0, 8);
        }
        seenIds.add(id);
        const prev = existingById.get(id);
        built.push({
          id,
          text,
          updatedAt: prev && prev.text === text ? prev.updatedAt : now,
        });
      }
      next.rules = built;
    }

    this.commitScope(input.scope, key, next);
    return this.snapshot();
  }

  deleteBotScope(botId: string): void {
    if (!this.available || !this.bots.has(botId)) return;
    this.commitScope("bot", botId, emptyScope());
  }

  private commitScope(
    kind: WorkerPolicyScopeKind,
    scopeKey: string | undefined,
    scope: WorkerPolicyScope,
  ): void {
    const nextGlobal = kind === "global" ? scope : this.global;
    const nextProjects = new Map(this.projects);
    const nextBots = new Map(this.bots);
    if (kind === "project" && scopeKey) {
      if (isEmptyScope(scope)) nextProjects.delete(scopeKey);
      else nextProjects.set(scopeKey, scope);
    } else if (kind === "bot" && scopeKey) {
      if (isEmptyScope(scope)) nextBots.delete(scopeKey);
      else nextBots.set(scopeKey, scope);
    }
    const nextRevision = this.revision + 1;
    mkdirSync(dirname(this.file), { recursive: true, mode: 0o700 });
    atomicWrite(
      this.file,
      JSON.stringify(
        {
          version: 1,
          revision: nextRevision,
          global: nextGlobal,
          projects: Object.fromEntries(nextProjects),
          bots: Object.fromEntries(nextBots),
        },
        null,
        2,
      ),
    );
    this.revision = nextRevision;
    this.global = nextGlobal;
    this.projects = nextProjects;
    this.bots = nextBots;
  }
}

/**
 * Format a compact prompt section injected into bots and Sozoro-launched
 * non-worker sessions. Returns `undefined` when no policy is configured so
 * default sessions pay zero prompt overhead.
 */
export function formatWorkerPolicyPrompt(
  resolved: ResolvedWorkerPolicy,
): string | undefined {
  if (resolved.isEmpty) return undefined;
  const lines: string[] = [
    "Sozoro worker policy (user preferences for starting and choosing workers; lower scopes override higher scopes: bot > project > global):",
  ];
  if (resolved.disabledProviders.length > 0) {
    lines.push(
      `- Disabled worker providers (hard block, never select): ${resolved.disabledProviders.join(", ")}`,
    );
  }
  if (resolved.autonomy === "proactive") {
    lines.push(
      "- Worker autonomy: PROACTIVE — You may start workers on your own without waiting for an explicit user request whenever delegating or parallelizing work is helpful.",
    );
  } else if (resolved.autonomy === "on_request") {
    lines.push(
      "- Worker autonomy: ON REQUEST ONLY — Do not start new workers unless the user explicitly asks to start or delegate to a worker.",
    );
  }
  if (resolved.rules.length > 0) {
    lines.push("- Preferences:");
    for (const rule of resolved.rules) {
      lines.push(`  - [${rule.scope}:${rule.id}] ${rule.text}`);
    }
  }
  lines.push(
    "- Before starting a worker when choosing provider, model, effort, or checking quota/usage, call get_worker_context. When the user states a lasting worker preference, save it with update_worker_policy.",
  );
  return lines.join("\n");
}

/** Parse comma-separated provider list from a tool argument. */
export function parseProviderListArg(raw: string): WorkerProvider[] {
  const trimmed = raw.trim();
  if (!trimmed) return [];
  const parts = trimmed
    .split(",")
    .map((s) => s.trim().toLowerCase())
    .filter(Boolean);
  const result: WorkerProvider[] = [];
  for (const part of parts) {
    requireBot(isWorkerProvider(part), "invalid_arguments");
    result.push(part);
  }
  return normalizeDisabledProviders(result);
}

export interface WorkerContextProviderCatalog {
  provider: WorkerProvider;
  disabled: boolean;
  defaultModel?: string;
  defaultEffort?: string;
  models: string[];
}

export function formatWorkerContextText(input: {
  resolved: ResolvedWorkerPolicy;
  providers: WorkerContextProviderCatalog[];
  usage?: UsageInfo[];
  projectScopeKey?: string;
  botId?: string;
}): string {
  const lines: string[] = ["Worker policy & context:"];
  if (input.projectScopeKey) {
    lines.push(`Project scope: ${input.projectScopeKey}`);
  }
  if (input.botId) {
    lines.push(`Bot scope: ${input.botId}`);
  }
  lines.push(
    `Autonomy: ${input.resolved.autonomy}${input.resolved.autonomySource ? ` (from ${input.resolved.autonomySource})` : ""}`,
  );
  lines.push(
    `Disabled providers: ${input.resolved.disabledProviders.length ? input.resolved.disabledProviders.join(", ") : "none"}`,
  );
  if (input.resolved.rules.length > 0) {
    lines.push("Rules (priority: bot > project > global):");
    for (const rule of input.resolved.rules) {
      lines.push(`- [${rule.scope}:${rule.id}] ${rule.text}`);
    }
  } else {
    lines.push("Rules: none");
  }

  lines.push("", "Available worker providers:");
  for (const item of input.providers) {
    if (item.disabled) {
      lines.push(`- ${item.provider}: DISABLED by worker policy`);
      continue;
    }
    const defaults = [
      item.defaultModel ? `default model=${item.defaultModel}` : undefined,
      item.defaultEffort ? `default effort=${item.defaultEffort}` : undefined,
    ]
      .filter(Boolean)
      .join(", ");
    const modelPreview =
      item.models.length > 0
        ? `models=[${item.models.slice(0, 12).join(", ")}${item.models.length > 12 ? ", ..." : ""}]`
        : "models=(provider default)";
    lines.push(
      `- ${item.provider}: ${defaults ? `${defaults}; ` : ""}${modelPreview}`,
    );
  }

  if (input.usage && input.usage.length > 0) {
    lines.push("", "Current provider usage (higher % = less remaining quota):");
    for (const u of input.usage) {
      const label = u.label ? `${u.provider} (${u.label})` : u.provider;
      if (u.error) {
        lines.push(`- ${label}: unavailable (${u.error})`);
        continue;
      }
      const windows: string[] = [];
      if (u.fiveHour) {
        windows.push(
          `5h: ${Math.round(u.fiveHour.utilization)}% used${u.fiveHour.resetsAt ? ` (resets ${u.fiveHour.resetsAt})` : ""}`,
        );
      }
      if (u.sevenDay) {
        windows.push(
          `7d: ${Math.round(u.sevenDay.utilization)}% used${u.sevenDay.resetsAt ? ` (resets ${u.sevenDay.resetsAt})` : ""}`,
        );
      }
      if (u.month) {
        windows.push(
          `month: ${Math.round(u.month.utilization)}% used${u.month.resetsAt ? ` (resets ${u.month.resetsAt})` : ""}`,
        );
      }
      lines.push(
        `- ${label}: ${windows.length ? windows.join(", ") : "no quota data"}`,
      );
    }
  }

  return lines.join("\n");
}
