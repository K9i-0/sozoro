/** Wire and storage IDs. Optional CLI implementations live in the ACP registry. */
export const PROVIDERS = ["claude", "codex", "antigravity", "copilot"] as const;
export type Provider = (typeof PROVIDERS)[number];

export function isProvider(value: unknown): value is Provider {
  return PROVIDERS.some((id) => id === value);
}
