import type { AcpCatalog } from "../acp-provider.js";
import { acpProvider, isAcpProvider } from "../acp-provider-registry.js";
import { normalizeCodexReasoningEffortForModel } from "../codex-process.js";
import type { BridgeWebSocketServer } from "../websocket.js";
import type { Provider } from "../parser.js";
import { SdkProcess } from "../sdk-process.js";
import type { SessionInfo } from "../session.js";
import { isClaudeAutoModeUnavailableError } from "../websocket/shared.js";
import { type BotWorkerSettings, requireBot, type WorkerDefaultsInput, type WorkerProvider } from "./protocol.js";

/** The model an effort belongs to when none is chosen. Only Claude has a
 * model that stands for its own default. */
export function modelForEffort(provider: Provider, model: string | undefined): string | undefined {
  return model || (provider === "claude" ? "default" : undefined);
}

/** The models of an ACP agent; undefined for the others and when unreadable. */
export async function workerCatalog(
  server: BridgeWebSocketServer,
  provider: Provider,
): Promise<AcpCatalog | undefined> {
  return isAcpProvider(provider)
    ? acpProvider(provider).catalog(server).catch(() => undefined) : undefined;
}

/** Missing models and known models without advertised levels are distinct.
 * Never validate a bot against the synthetic levels used for manual sessions. */
export function botModelEfforts(
  server: BridgeWebSocketServer,
  provider: Provider,
  model: string,
  catalog?: AcpCatalog,
): string[] | undefined {
  if (provider === "claude") {
    return server.claudeModels.includes(model) ? server.claudeModelEfforts[model] ?? [] : undefined;
  }
  if (provider === "codex") {
    if (!server.codexModels.includes(model)) return;
    if (server.codexFallbackEffortModels.includes(model)) return [];
    return (server.codexModelReasoningEfforts[model] ?? []).filter(
      effort => normalizeCodexReasoningEffortForModel(model, effort) === effort,
    );
  }
  if (catalog?.modelOptions.length) {
    return catalog.modelOptions.find(option => option.id === model)?.thoughtLevels;
  }
  if (catalog?.models?.some(option => option.id === model)) return [];
}

/** Resolve only at launch. A pair saved together was already validated and
 * remains usable if the catalog is temporarily unavailable. When the model
 * and effort come from different places, require evidence of compatibility.
 * Never copy defaults (or a fallback effort) into the bot's profile. */
export function workerLaunchSettings(
  server: BridgeWebSocketServer,
  provider: WorkerProvider,
  overrides: BotWorkerSettings | undefined,
  defaults: WorkerDefaultsInput,
  catalog?: AcpCatalog,
  requested?: { model?: string; effort?: string },
): BotWorkerSettings | undefined {
  const own = overrides?.[provider];
  const shared = defaults[provider];
  const model = requested?.model || own?.model || shared?.model;
  const effortModel = modelForEffort(provider, model);
  const supports = (effort: string) => effortModel &&
    botModelEfforts(server, provider, effortModel, catalog)?.includes(effort);
  const effort = requested?.effort
    ? requested.effort
    : own?.effort && (!requested?.model && (own.model || supports(own.effort)))
      ? own.effort
      : shared?.effort && (shared.model === model || supports(shared.effort))
        ? shared.effort
        : undefined;
  const permissionMode = own?.permissionMode || shared?.permissionMode;
  if (!model && !effort && !permissionMode) return;
  return {
    [provider]: {
      ...(model && { model }),
      ...(effort && { effort }),
      ...(permissionMode && { permissionMode }),
    },
  };
}

/** ACP may silently keep the previous model or level on startup, and a policy
 * may restrict a permission. Check before the first turn. */
export function verifyLaunchedWorker(
  session: SessionInfo,
  expectedMode: string,
  requested?: { model?: string; effort?: string },
): void {
  const proc = session.process;
  if (session.provider === "claude") {
    // Auto falls back where the account or the model has no Auto mode.
    requireBot("permissionMode" in proc && (proc.permissionMode === expectedMode ||
      (expectedMode === "auto" && proc.permissionMode === "acceptEdits")), "worker_failed");
    return;
  }
  if (session.provider === "codex") {
    if (expectedMode !== "fullAccess") {
      // A resumed thread may retain a previous reviewer. The managed policy
      // can further restrict Auto-review to manual approval.
      requireBot("approvalsReviewer" in proc &&
        (proc.approvalPolicy === "on-request" || proc.approvalPolicy === "untrusted") &&
        (proc.approvalsReviewer === "user" ||
          (expectedMode === "autoReview" && proc.codexPermissionsMode !== "default" &&
            proc.approvalsReviewer === "auto_review")), "worker_failed");
    }
    return;
  }
  requireBot(
    "waitUntilReady" in proc && "permissionMode" in proc && !(proc instanceof SdkProcess) && proc.permissionMode === expectedMode,
    expectedMode === "auto" ? "auto_unavailable" : "worker_failed",
  );
  if (requested?.model) {
    const actual = proc.settings;
    requireBot(actual.model === requested.model || actual.baseModel === requested.model, "unsupported_model");
    if (requested.effort) requireBot(actual.thoughtLevel === requested.effort, "unsupported_effort");
  }
}

/**
 * Claude Code starts in another mode by itself where Auto mode is not
 * available, and says so only when the mode is set again. A worker then
 * accepts edits and asks for the rest.
 */
export async function settleClaudeAutoMode(process: SdkProcess): Promise<void> {
  try {
    const effective = await process.setPermissionMode("auto");
    if (effective === undefined || effective === "auto") return;
  } catch (error) {
    if (!isClaudeAutoModeUnavailableError(error)) throw error;
  }
  await process.setPermissionMode("acceptEdits");
}
