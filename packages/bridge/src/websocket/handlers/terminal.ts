import { homedir } from "node:os";
import { realpath, stat } from "node:fs/promises";
import { WebSocket } from "ws";
import type { ClientMessage, TerminalErrorCode } from "../../parser.js";
import { resolvePlatformPath } from "../../path-utils.js";
import { TerminalError } from "../../terminal-manager.js";
import type { BridgeWebSocketServer } from "../../websocket.js";
import {
  isCanonicalPathAllowed,
  isPathAllowed,
} from "../file-access.js";

async function resolveTerminalCwd(
  server: BridgeWebSocketServer,
  requestedPath?: string,
): Promise<string> {
  const raw = requestedPath?.trim();
  const candidate = raw && raw.length > 0
    ? raw
    : server.allowedDirs[0] ?? homedir();
  const resolved = resolvePlatformPath(candidate, server.platform);
  if (!isPathAllowed(server, resolved)) {
    throw new TerminalError(
      "terminal_not_allowed",
      `Directory is outside BRIDGE_ALLOWED_DIRS: ${resolved}`,
    );
  }
  let canonical: string;
  try {
    canonical = await realpath(resolved);
  } catch {
    throw new TerminalError(
      "terminal_not_allowed",
      `Directory does not exist: ${resolved}`,
    );
  }
  if (!(await isCanonicalPathAllowed(server, canonical))) {
    throw new TerminalError(
      "terminal_not_allowed",
      `Directory is outside BRIDGE_ALLOWED_DIRS: ${canonical}`,
    );
  }
  try {
    const info = await stat(canonical);
    if (!info.isDirectory()) {
      throw new TerminalError(
        "terminal_not_allowed",
        `Path is not a directory: ${canonical}`,
      );
    }
  } catch (err) {
    if (err instanceof TerminalError) throw err;
    throw new TerminalError(
      "terminal_not_allowed",
      `Directory cannot be accessed: ${canonical}`,
    );
  }
  return canonical;
}

function toTerminalErrorFields(
  err: unknown,
  fallbackCode: TerminalErrorCode = "terminal_spawn_failed",
): { error: string; errorCode: TerminalErrorCode } {
  if (err instanceof TerminalError) {
    return { error: err.message, errorCode: err.code };
  }
  return {
    error: err instanceof Error ? err.message : String(err),
    errorCode: fallbackCode,
  };
}

export async function handleTerminalList(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "terminal_list" }>,
  ws: WebSocket,
): Promise<void> {
  try {
    // Every terminal is listed: the pane is shared by all sessions, and a
    // terminal hidden by a project filter would still use up a slot. The
    // client picks the tab for its project by comparing cwd with projectCwd.
    const terminals = server.terminalManager.list();
    let projectCwd: string | undefined;
    if (msg.projectPath && msg.projectPath.trim().length > 0) {
      try {
        projectCwd = await resolveTerminalCwd(server, msg.projectPath);
      } catch {
        // Not a directory a terminal can start in; terminal_open reports why.
      }
    }
    server.send(ws, {
      type: "terminal_list_result",
      requestId: msg.requestId,
      terminals,
      ...(projectCwd ? { projectCwd } : {}),
    });
  } catch (err) {
    server.send(ws, {
      type: "terminal_list_result",
      requestId: msg.requestId,
      ...toTerminalErrorFields(err),
    });
  }
}

export async function handleTerminalOpen(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "terminal_open" }>,
  ws: WebSocket,
): Promise<void> {
  try {
    const cwd = await resolveTerminalCwd(server, msg.projectPath);
    const terminal = await server.terminalManager.open({
      cwd,
      sessionId: msg.sessionId,
      cols: msg.cols,
      rows: msg.rows,
      subscriber: ws,
    });
    server.send(ws, {
      type: "terminal_open_result",
      requestId: msg.requestId,
      terminal,
    });
  } catch (err) {
    server.send(ws, {
      type: "terminal_open_result",
      requestId: msg.requestId,
      ...toTerminalErrorFields(err),
    });
  }
}

export async function handleTerminalAttach(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "terminal_attach" }>,
  ws: WebSocket,
): Promise<void> {
  try {
    const result = server.terminalManager.attach({
      terminalId: msg.terminalId,
      cols: msg.cols,
      rows: msg.rows,
      subscriber: ws,
    });
    server.send(ws, {
      type: "terminal_attach_result",
      requestId: msg.requestId,
      terminalId: msg.terminalId,
      terminal: result.terminal,
      replayData: result.replayData,
    });
  } catch (err) {
    server.send(ws, {
      type: "terminal_attach_result",
      requestId: msg.requestId,
      terminalId: msg.terminalId,
      ...toTerminalErrorFields(err, "terminal_not_found"),
    });
  }
}

export async function handleTerminalDetach(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "terminal_detach" }>,
  ws: WebSocket,
): Promise<void> {
  server.terminalManager.detach(msg.terminalId, ws);
}

export async function handleTerminalInput(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "terminal_input" }>,
  ws: WebSocket,
): Promise<void> {
  if (server.terminalManager.isDisabled) return;
  server.terminalManager.write(
    msg.terminalId,
    msg.data,
    ws,
    msg.reply === true,
  );
}

export async function handleTerminalResize(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "terminal_resize" }>,
  ws: WebSocket,
): Promise<void> {
  if (server.terminalManager.isDisabled) return;
  server.terminalManager.resize(msg.terminalId, msg.cols, msg.rows, ws);
}

export async function handleTerminalClose(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "terminal_close" }>,
  ws: WebSocket,
): Promise<void> {
  if (server.terminalManager.isDisabled) {
    server.send(ws, {
      type: "terminal_close_result",
      requestId: msg.requestId,
      terminalId: msg.terminalId,
      error: "Remote terminal is disabled on this Bridge (BRIDGE_DISABLE_TERMINAL=1).",
      errorCode: "terminal_disabled",
    });
    return;
  }
  const closed = server.terminalManager.close(msg.terminalId);
  if (!closed) {
    server.send(ws, {
      type: "terminal_close_result",
      requestId: msg.requestId,
      terminalId: msg.terminalId,
      error: `Terminal not found: ${msg.terminalId}`,
      errorCode: "terminal_not_found",
    });
    return;
  }
  server.send(ws, {
    type: "terminal_close_result",
    requestId: msg.requestId,
    terminalId: msg.terminalId,
  });
}
