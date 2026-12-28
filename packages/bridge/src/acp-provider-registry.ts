import type {
  AcpCatalog,
  AcpProviderId,
  AcpRecentSession,
  AcpSessionProcess,
  AcpStartOptions,
} from "./acp-provider.js";
import { AntigravityProcess, isAntigravityCliAvailable } from "./antigravity-process.js";
import { isCopilotCliAvailable } from "./copilot-cli.js";
import { CopilotProcess } from "./copilot-process.js";
import {
  cachedCopilotCatalog,
  copilotCatalog,
  forgetCopilotSessions,
  listRecentCopilotSessions,
} from "./copilot-sessions.js";
import type { ClientMessage, Provider } from "./parser.js";
import type { BridgeWebSocketServer } from "./websocket.js";
import { ANTIGRAVITY_EXTRA_CAPABILITIES } from "./websocket/shared.js";

type RecentRequest = Extract<ClientMessage, { type: "list_recent_sessions" }>;

/**
 * Static registration only. A wire provider ID never selects an executable,
 * module or shell command. Keep per-Bridge caches in the server/adapter store.
 */
interface AcpProviderAdapter<Process extends AcpSessionProcess = AcpSessionProcess> {
  label: string;
  detect(): Promise<boolean>;
  extraCapabilities: readonly string[];
  /** Whether a session can work in more folders than its project. */
  takesExtraFolders: boolean;
  Process: new () => Process;
  cachedCatalog(server: BridgeWebSocketServer): AcpCatalog | undefined;
  catalog(server: BridgeWebSocketServer): Promise<AcpCatalog>;
  listRecent(server: BridgeWebSocketServer, request: RecentRequest): Promise<AcpRecentSession[]>;
  /** A session has stopped: the next listing must not reuse an older one. */
  forgetRecent(server: BridgeWebSocketServer): void;
  isNamed(server: BridgeWebSocketServer, session: AcpRecentSession): boolean;
  resumeOptions(server: BridgeWebSocketServer, id: string): (AcpStartOptions & { name?: string }) | undefined;
}

const providers = {
  antigravity: {
    label: "Antigravity",
    detect: () => isAntigravityCliAvailable(),
    extraCapabilities: ANTIGRAVITY_EXTRA_CAPABILITIES,
    takesExtraFolders: true,
    Process: AntigravityProcess,
    cachedCatalog: (server) => server.cachedAntigravityCatalog(),
    catalog: (server) => server.antigravityCatalog(),
    listRecent: (server, request) => server.listRecentAntigravitySessions(request),
    forgetRecent: (server) => server.forgetAntigravitySessions(),
    isNamed: (server, row) => !!server.antigravityStore.get(row.sessionId)?.name?.trim(),
    resumeOptions: (server, id) => server.antigravityStore.get(id),
  },
  copilot: {
    label: "GitHub Copilot",
    detect: () => isCopilotCliAvailable(),
    extraCapabilities: [],
    takesExtraFolders: false,
    Process: CopilotProcess,
    cachedCatalog: cachedCopilotCatalog,
    catalog: copilotCatalog,
    listRecent: listRecentCopilotSessions,
    forgetRecent: forgetCopilotSessions,
    // Copilot titles every session; ACP does not say which ones a user named.
    isNamed: () => false,
    // Copilot itself restores the model, the mode and the approvals.
    resumeOptions: () => undefined,
  },
} satisfies Record<AcpProviderId, AcpProviderAdapter>;

export const acpProviderIds = Object.keys(providers) as readonly AcpProviderId[];

export function isAcpProvider(provider: unknown): provider is AcpProviderId {
  return typeof provider === "string" && Object.hasOwn(providers, provider);
}

// Expose the common fields even when one adapter's inferred return type omits
// optional values (for example, a provider that never saves permissionMode).
export function acpProvider(id: AcpProviderId): AcpProviderAdapter<AcpProcess> {
  return providers[id];
}

export function providerLabel(provider: Provider): string {
  if (isAcpProvider(provider)) return acpProvider(provider).label;
  return provider === "codex" ? "Codex" : "Claude";
}

// The union grows with the registry, including any optional provider-local
// resume fields. SessionManager.create always has a single ACP argument.
export type AcpProcess = InstanceType<(typeof providers)[AcpProviderId]["Process"]>;
export type AcpLaunchOptions = NonNullable<Parameters<AcpProcess["start"]>[1]>;

export function isAcpProcess(process: unknown): process is AcpProcess {
  return acpProviderIds.some((id) => process instanceof providers[id].Process);
}

/** Protocol 1 clients predating acp_providers_v1 read the Antigravity key. */
export function acpSettingsSnapshot(process: AcpSessionProcess) {
  if (process instanceof AntigravityProcess) {
    const settings = process.settings;
    return { acpSettings: settings, antigravity: settings };
  }
  return { acpSettings: process.settings };
}

/** Changing the model can change which thinking levels are valid. */
export async function applyAcpSettings(
  process: AcpSessionProcess,
  settings: { model?: string; thoughtLevel?: string },
): Promise<void> {
  const model = settings.model?.trim();
  const thoughtLevel = settings.thoughtLevel?.trim();
  if (process.applySettings) return process.applySettings({ model, thoughtLevel });
  if (model) await process.setModel(model);
  if (thoughtLevel) await process.setThoughtLevel(thoughtLevel);
}
