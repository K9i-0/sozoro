import { homedir } from "node:os";
import { setAntigravityApiKey } from "./antigravity-process.js";
import { setBotTtsApiKey } from "./bots/tts.js";
import type { LiveBridgeSettingChange } from "./bridge-config.js";
import { parseAllowedDirectories } from "./path-utils.js";

/** The parts of the WebSocket server that saved settings change. */
export interface LiveSettingsServer {
  allowedDirs: string[];
  fileDownloadAllowAllPaths: boolean;
  broadcastSessionList(): void;
  bots?: { setEnabled(enabled: boolean): void; reconcileScope?(): void };
  applySessionMessaging(desired: {
    enabled: boolean;
    antigravity: boolean;
  }): boolean;
}

/**
 * Change the running Bridge for one setting saved through `/admin/config`
 * (see applyLiveBridgeSettings). Returns false when the value has to wait for
 * a restart. Settings that are only an environment variable read on use need
 * nothing here: the caller updates the variable.
 */
export function applyLiveSetting(
  server: LiveSettingsServer | null,
  change: LiveBridgeSettingChange,
  platform: NodeJS.Platform = process.platform,
  home = homedir(),
): boolean {
  if (!server) return false;
  switch (change.key) {
    case "allowedDirs":
      server.allowedDirs = parseAllowedDirectories(change.envValue, platform, [
        home,
      ]);
      server.bots?.reconcileScope?.();
      // Clients show the list and offer folders from it.
      server.broadcastSessionList();
      return true;
    case "fileDownloadAllowAllPaths":
      server.fileDownloadAllowAllPaths = change.value === true;
      return true;
    case "antigravityApiKey":
      setAntigravityApiKey(
        typeof change.value === "string" ? change.value : undefined,
      );
      return true;
    case "ttsApiKey":
      setBotTtsApiKey(
        typeof change.value === "string" ? change.value : undefined,
      );
      return true;
    case "ttsBaseUrl":
      // applyLiveBridgeSettings updates process.env[def.env] after applyChange
      // returns true; broadcast on next microtask so protocolCapabilities sees it.
      queueMicrotask(() => server.broadcastSessionList());
      return true;
    case "ttsDefaultModel":
    case "ttsDefaultVoice":
    case "ttsDefaultExtraParams":
      return true;
    case "bots":
      if (!server.bots) return false;
      server.bots.setEnabled(change.value === true);
      server.broadcastSessionList();
      return true;
    case "sessionMessaging":
    case "sessionMessagingExcludeAntigravity":
      return server.applySessionMessaging({
        enabled: change.effective("sessionMessaging") === true,
        antigravity:
          change.effective("sessionMessagingExcludeAntigravity") !== true,
      });
    default:
      return true;
  }
}
