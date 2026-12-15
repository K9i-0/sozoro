import type { AntigravityCatalog } from "../antigravity-process.js";
import { normalizeCodexReasoningEffortForModel } from "../codex-process.js";
import type { BridgeWebSocketServer } from "../websocket.js";
import type { BotConfig, BotWorkerDefaults, BotWorkerSettings } from "./protocol.js";

type Provider = BotConfig["provider"];

/** Missing models and known models without advertised levels are distinct.
 * Never validate a bot against the synthetic levels used for manual sessions. */
export function botModelEfforts(
  server: BridgeWebSocketServer,
  provider: Provider,
  model: string,
  catalog?: AntigravityCatalog,
): string[] | undefined {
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
  provider: Provider,
  overrides: BotWorkerSettings | undefined,
  defaults: BotWorkerDefaults,
  catalog?: AntigravityCatalog,
): BotWorkerSettings | undefined {
  const own = overrides?.[provider];
  const shared = defaults[provider];
  const model = own?.model || shared.model;
  const supports = (effort: string) => model && botModelEfforts(server, provider, model, catalog)?.includes(effort);
  const effort = own?.effort && (own.model || supports(own.effort)) ? own.effort
    : shared.effort && (shared.model === model || supports(shared.effort)) ? shared.effort : undefined;
  const permissionMode = own?.permissionMode || shared.permissionMode;
  if (!model && !permissionMode) return;
  return {
    [provider]: {
      ...(model && { model }),
      ...(effort && { effort }),
      ...(permissionMode && { permissionMode }),
    },
  };
}
