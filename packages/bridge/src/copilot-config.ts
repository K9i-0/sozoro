import {
  isRecord,
  parseAcpConfigOptions,
  stringOr,
  type AcpConfigState,
} from "./acp-protocol.js";
import type { AcpCatalog } from "./acp-provider.js";
import type { PermissionMode } from "./parser.js";

export const MODE_OPTION = "mode";
export const MODEL_OPTION = "model";
export const EFFORT_OPTION = "reasoning_effort";
export const APPROVAL_OPTION = "allow_all";

const MODE_ID_PREFIX = "https://agentclientprotocol.com/protocol/session-modes#";
export const AGENT_MODE = `${MODE_ID_PREFIX}agent`;
const PLAN_MODE = `${MODE_ID_PREFIX}plan`;
export const AUTOPILOT_MODE = `${MODE_ID_PREFIX}autopilot`;

interface SelectState {
  current: string;
  values: string[];
}

function readSelect(configOptions: unknown, id: string): SelectState | undefined {
  const option = Array.isArray(configOptions)
    ? configOptions.find((candidate) => isRecord(candidate) && candidate.id === id)
    : undefined;
  if (!isRecord(option)) return undefined;
  return {
    current: stringOr(option.currentValue),
    values: (Array.isArray(option.options) ? option.options : [])
      .map((entry) => (isRecord(entry) ? stringOr(entry.value) : ""))
      .filter((value) => value.length > 0),
  };
}

export interface CopilotConfigState {
  config: AcpConfigState;
  mode?: SelectState;
  approval?: SelectState;
}

/** Copilot reports every setting as a config option, all of them each time. */
export function parseCopilotConfig(configOptions: unknown): CopilotConfigState | undefined {
  const config = parseAcpConfigOptions(configOptions);
  if (!config) return undefined;
  const mode = readSelect(configOptions, MODE_OPTION);
  const approval = readSelect(configOptions, APPROVAL_OPTION);
  return {
    config,
    ...(mode ? { mode } : {}),
    ...(approval ? { approval } : {}),
  };
}

/**
 * Copilot keeps the mode (agent, plan, autopilot) and the approvals (manual,
 * assisted, allow all) apart; clients have one permission mode for both.
 */
export function copilotPermissionMode(state: CopilotConfigState): PermissionMode | undefined {
  const mode = state.mode?.current;
  const approval = state.approval?.current;
  // The most permissive reading first: a session must never be shown as
  // stricter than it is.
  if (mode === AUTOPILOT_MODE || approval === "on") return "bypassPermissions";
  if (approval === "auto") return "auto";
  if (approval !== "off") return undefined;
  if (mode === PLAN_MODE) return "plan";
  return mode === AGENT_MODE ? "default" : undefined;
}

/** Autopilot is not offered: clients have no word for it. */
export function copilotPermissionModes(state: CopilotConfigState): PermissionMode[] {
  const { mode, approval } = state;
  if (!mode?.values.includes(AGENT_MODE) || !approval?.values.includes("off")) return [];
  return [
    "default",
    ...(mode.values.includes(PLAN_MODE) ? (["plan"] as const) : []),
    ...(approval.values.includes("auto") ? (["auto"] as const) : []),
    ...(approval.values.includes("on") ? (["bypassPermissions"] as const) : []),
  ];
}

/** How much a mode lets the agent do without asking, from least to most. */
export const MODE_LOOSENESS: Record<PermissionMode, number> = {
  plan: 0, default: 1, acceptEdits: 1, auto: 2, bypassPermissions: 3,
};

/** What Copilot has to report for a session to be in a mode. */
export const COPILOT_MODE_SETTINGS: Partial<Record<PermissionMode, { mode: string; approval: string }>> = {
  default: { mode: AGENT_MODE, approval: "off" },
  plan: { mode: PLAN_MODE, approval: "off" },
  auto: { mode: AGENT_MODE, approval: "auto" },
  bypassPermissions: { mode: AGENT_MODE, approval: "on" },
};

/**
 * Effort levels by model id. Copilot lists only those of the current model,
 * so they are collected as models are seen (see fetchCopilotCatalog).
 */
let knownEfforts = new Map<string, readonly string[]>();

/** A new catalog replaces them: another account can have other levels. */
export function replaceCopilotEfforts(efforts: Map<string, readonly string[]>): void {
  knownEfforts = efforts;
}

export function rememberCopilotEfforts(config: AcpConfigState, efforts = knownEfforts): void {
  if (config.baseModel) efforts.set(config.baseModel, [...config.thoughtLevels]);
}

export function buildCopilotCatalog(
  state: CopilotConfigState,
  agentVersion?: string,
  efforts: ReadonlyMap<string, readonly string[]> = knownEfforts,
): AcpCatalog {
  const { config } = state;
  return {
    ...(config.baseModel ? { model: config.baseModel, baseModel: config.baseModel } : {}),
    models: config.baseModels.map((model) => ({ ...model })),
    modelOptions: config.baseModels.map((model) => ({
      ...model,
      thoughtLevels: [...(efforts.get(model.id) ?? [])],
    })),
    ...(config.thoughtLevel ? { thoughtLevel: config.thoughtLevel } : {}),
    permissionModes: copilotPermissionModes(state),
    ...(agentVersion ? { agentVersion } : {}),
  };
}
