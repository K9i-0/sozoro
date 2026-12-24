const DEFAULT_MAX_WORKERS = 20;

/**
 * Workers that may be busy at the same time under one Bridge, counting those
 * of bots and of sessions together. `BRIDGE_MAX_WORKERS` overrides it.
 */
export function maxWorkers(env: NodeJS.ProcessEnv = process.env): number {
  const value = Number(env.BRIDGE_MAX_WORKERS);
  return Number.isInteger(value) && value > 0 ? value : DEFAULT_MAX_WORKERS;
}
