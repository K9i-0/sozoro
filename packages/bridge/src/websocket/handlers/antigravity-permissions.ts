import { WebSocket } from "ws";
import type { ClientMessage } from "../../parser.js";
import type { BridgeWebSocketServer } from "../../websocket.js";
import { errorMessageOf } from "../shared.js";

async function sendAntigravityPermissionsSnapshot(
  server: BridgeWebSocketServer,
  ws: WebSocket,
  options: { requestId?: string; sessionId?: string },
): Promise<void> {
  const permissions = await server.antigravityPermissionsStore.read();
  const history = server.antigravityApprovalHistoryStore.list(permissions, {
    ...(options.sessionId ? { sessionId: options.sessionId } : {}),
  });
  server.send(ws, {
    type: "antigravity_permissions",
    ...(options.requestId ? { requestId: options.requestId } : {}),
    configPath: server.antigravityPermissionsStore.filePath,
    permissions,
    history,
  });
}

export async function handleGetAntigravityPermissions(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "get_antigravity_permissions" }>,
  ws: WebSocket,
): Promise<void> {
  try {
    await sendAntigravityPermissionsSnapshot(server, ws, {
      requestId: msg.requestId,
      sessionId: msg.sessionId,
    });
  } catch (err) {
    server.send(ws, {
      type: "antigravity_permissions",
      ...(msg.requestId ? { requestId: msg.requestId } : {}),
      error: errorMessageOf(err),
    });
  }
}

export async function handleUpdateAntigravityPermission(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "update_antigravity_permission" }>,
  ws: WebSocket,
): Promise<void> {
  try {
    const permissions = await server.antigravityPermissionsStore.update(
      msg.action,
      msg.list,
      msg.rule,
    );
    const history = server.antigravityApprovalHistoryStore.list(permissions, {
      ...(msg.sessionId ? { sessionId: msg.sessionId } : {}),
    });
    server.send(ws, {
      type: "antigravity_permissions",
      ...(msg.requestId ? { requestId: msg.requestId } : {}),
      configPath: server.antigravityPermissionsStore.filePath,
      permissions,
      history,
    });
  } catch (err) {
    server.send(ws, {
      type: "antigravity_permissions",
      ...(msg.requestId ? { requestId: msg.requestId } : {}),
      error: errorMessageOf(err),
    });
  }
}

export async function handleDismissAntigravityApprovalHistory(
  server: BridgeWebSocketServer,
  msg: Extract<ClientMessage, { type: "dismiss_antigravity_approval_history" }>,
  ws: WebSocket,
): Promise<void> {
  try {
    if (msg.clearAll) {
      await server.antigravityApprovalHistoryStore.clear();
    } else if (msg.id) {
      await server.antigravityApprovalHistoryStore.dismiss(msg.id);
    }
    await sendAntigravityPermissionsSnapshot(server, ws, {
      requestId: msg.requestId,
      sessionId: msg.sessionId,
    });
  } catch (err) {
    server.send(ws, {
      type: "antigravity_permissions",
      ...(msg.requestId ? { requestId: msg.requestId } : {}),
      error: errorMessageOf(err),
    });
  }
}
