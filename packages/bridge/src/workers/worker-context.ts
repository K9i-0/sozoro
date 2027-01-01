import type { BotWorkerSettings, WorkerProvider } from "../bots/protocol.js";
import { BotError, requireBot, WORKER_PROVIDERS } from "../bots/protocol.js";
import { cachedCopilotCatalog } from "../copilot-sessions.js";
import { copilotUsage } from "../copilot-usage.js";
import { fetchAllUsage, type UsageInfo } from "../usage.js";
import type { BridgeWebSocketServer } from "../websocket.js";
import {
  formatWorkerContextText,
  parseProviderListArg,
  WORKER_AUTONOMY_VALUES,
  type WorkerAutonomy,
  type WorkerContextProviderCatalog,
  type WorkerPolicyScopeKind,
} from "./worker-policy.js";

const USAGE_CACHE_TTL_MS = 60_000;

interface CachedUsage {
  at: number;
  providers: UsageInfo[];
}

const usageCache = new WeakMap<BridgeWebSocketServer, CachedUsage>();
const pendingUsage = new WeakMap<BridgeWebSocketServer, Promise<UsageInfo[]>>();

async function getCachedUsage(
  server: BridgeWebSocketServer,
): Promise<UsageInfo[]> {
  const cached = usageCache.get(server);
  if (cached && Date.now() - cached.at < USAGE_CACHE_TTL_MS) {
    return cached.providers;
  }
  const existing = pendingUsage.get(server);
  if (existing) return existing;

  const task = (async () => {
    try {
      const [base, antigravity] = await Promise.all([
        fetchAllUsage({
          readClaudeLive: () => server.readClaudePlanUsage(),
        }).catch(() => [] as UsageInfo[]),
        server.antigravityUsage(false).catch(() => [] as UsageInfo[]),
      ]);
      const combined = [...base, ...antigravity];
      usageCache.set(server, { at: Date.now(), providers: combined });
      return combined;
    } catch {
      return cached?.providers ?? [];
    } finally {
      pendingUsage.delete(server);
    }
  })();

  pendingUsage.set(server, task);
  return task;
}

export async function buildWorkerContext(
  server: BridgeWebSocketServer,
  options: {
    projectKeys?: readonly string[];
    projectScopeKey?: string;
    botId?: string;
    botWorkerSettings?: BotWorkerSettings;
    includeUsage?: boolean;
  },
): Promise<string> {
  const resolved = server.workerPolicyStore.resolve({
    projectKeys: options.projectKeys,
    botId: options.botId,
  });
  const defaults = server.workerStore.defaults;
  const disabledSet = new Set<WorkerProvider>(resolved.disabledProviders);

  const offered = WORKER_PROVIDERS.filter(
    (provider) => provider !== "copilot" || server.isAcpAvailable(provider),
  );
  const providers: WorkerContextProviderCatalog[] = offered.map(
    (provider) => {
      const own = options.botWorkerSettings?.[provider];
      const shared = defaults[provider];
      const defaultModel = own?.model || shared?.model || undefined;
      const defaultEffort = own?.effort || shared?.effort || undefined;
      let models: string[] = [];
      if (provider === "claude") {
        models = server.claudeModels.filter((m) => m && m !== "default");
      } else if (provider === "codex") {
        models = [...server.codexModels];
      } else {
        const catalog =
          provider === "copilot"
            ? cachedCopilotCatalog(server)
            : server.cachedAntigravityCatalog();
        models = (
          catalog?.modelOptions?.map((m) => m.id) ??
          catalog?.models?.map((m) => m.id) ??
          []
        ).filter(Boolean);
      }
      return {
        provider,
        disabled: disabledSet.has(provider),
        defaultModel,
        defaultEffort,
        models,
      };
    },
  );

  // Copilot's is only what an app with Copilot turned on has asked for.
  const usage =
    options.includeUsage !== false
      ? [...(await getCachedUsage(server)), ...copilotUsage(server).recent]
      : undefined;

  return formatWorkerContextText({
    resolved,
    providers,
    usage,
    projectScopeKey: options.projectScopeKey,
    botId: options.botId,
  });
}

export interface UpdateWorkerPolicyContext {
  requester: string;
  current: () => boolean;
  allowBotScope: boolean;
  botId?: string;
  resolveProjectScopeKey: (projectArg?: string) => string | undefined;
}

export async function applyWorkerPolicyToolCall(
  server: BridgeWebSocketServer,
  args: Record<string, unknown>,
  context: UpdateWorkerPolicyContext,
): Promise<{ text: string; isError?: boolean; changed?: boolean; scope?: WorkerPolicyScopeKind; scopeKey?: string }> {
  try {
    const rawScope = typeof args.scope === "string" ? args.scope.trim() : "";
    requireBot(
      rawScope === "global" || rawScope === "project" || rawScope === "bot",
      "invalid_arguments",
    );
    const scope = rawScope as WorkerPolicyScopeKind;
    if (scope === "bot") {
      requireBot(context.allowBotScope && !!context.botId, "invalid_arguments");
    }
    let scopeKey: string | undefined;
    if (scope === "bot") {
      scopeKey = context.botId;
    } else if (scope === "project") {
      const projectArg =
        typeof args.project === "string" && args.project.trim()
          ? args.project.trim()
          : undefined;
      scopeKey = context.resolveProjectScopeKey(projectArg);
      requireBot(!!scopeKey, "scope_changed");
    }

    const disabledProviders =
      args.disabled_providers !== undefined
        ? (() => {
            requireBot(
              typeof args.disabled_providers === "string",
              "invalid_arguments",
            );
            return parseProviderListArg(args.disabled_providers);
          })()
        : undefined;

    const autonomy =
      args.autonomy !== undefined
        ? (() => {
            requireBot(
              typeof args.autonomy === "string" &&
                WORKER_AUTONOMY_VALUES.includes(
                  args.autonomy as WorkerAutonomy,
                ),
              "invalid_arguments",
            );
            return args.autonomy as WorkerAutonomy;
          })()
        : undefined;

    const addRule =
      args.add_rule !== undefined
        ? (() => {
            requireBot(typeof args.add_rule === "string", "invalid_arguments");
            return args.add_rule;
          })()
        : undefined;

    const replaceRuleId =
      args.replace_rule_id !== undefined
        ? (() => {
            requireBot(
              typeof args.replace_rule_id === "string" &&
                args.replace_rule_id.trim().length > 0,
              "invalid_arguments",
            );
            return args.replace_rule_id.trim();
          })()
        : undefined;

    const removeRuleIds =
      args.remove_rule_ids !== undefined
        ? (() => {
            requireBot(
              typeof args.remove_rule_ids === "string",
              "invalid_arguments",
            );
            const ids = args.remove_rule_ids
              .split(",")
              .map((s) => s.trim())
              .filter(Boolean);
            requireBot(ids.length > 0, "invalid_arguments");
            return ids;
          })()
        : undefined;

    const store = server.workerPolicyStore;
    const result = store.previewToolUpdate({
      scope,
      scopeKey,
      disabledProviders,
      autonomy,
      addRule,
      replaceRuleId,
      removeRuleIds,
    });

    if (result.changed) {
      const choice = await server.workerApprovals.ask({
        kind: "policy", requester: context.requester, scope, scopeKey,
        before: store.getScope(scope, scopeKey), after: result.scope,
      });
      if (choice !== "once" || !context.current() || store.version !== result.version) {
        return { text: "Worker policy change denied, expired or stale. Review in Sozoro.", isError: true };
      }
      result.version = store.replaceScope({
        version: result.version, scope, scopeKey, ...result.scope,
      }).version;
      server.broadcast({
        type: "worker_policy_updated",
        scope,
        ...(scopeKey ? { scopeKey } : {}),
        summary: result.summary,
        version: result.version,
      });
    }

    return {
      changed: result.changed,
      scope,
      scopeKey,
      text: JSON.stringify({
        updated: result.changed,
        scope,
        ...(scopeKey ? { scopeKey } : {}),
        summary: result.summary,
        policy: result.scope,
      }),
    };
  } catch (error) {
    const code = error instanceof BotError ? error.message : "invalid_arguments";
    const message =
      code === "memory_full"
        ? "Worker policy rule limit reached for this scope. Remove or replace an existing rule first."
        : code === "invalid_store"
          ? "Worker policy file on the Bridge machine is unreadable."
          : code === "scope_changed"
            ? "Could not resolve the target project scope."
            : "Invalid worker policy update (check scope, provider names, or rule content; secrets and permission overrides are not allowed).";
    return { text: message, isError: true };
  }
}
