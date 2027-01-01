import { realpath } from "node:fs/promises";
import { WebSocket } from "ws";
import {
  type ClaudeProjectReview,
  reviewClaudeProject,
  trustReviewedClaudeProject,
} from "../../claude-project-trust.js";
import type { ClientMessage } from "../../parser.js";
import { resolvePlatformPath } from "../../path-utils.js";
import { SdkProcess } from "../../sdk-process.js";
import type { SessionInfo } from "../../session.js";
import type { BridgeWebSocketServer } from "../../websocket.js";
import { isBridgeDataPath } from "../../worktree-hook-trust.js";
import { worktreeExists } from "../../worktree.js";
import { isCanonicalPathAllowed, isPathAllowed } from "../file-access.js";

type TrustMessage = Extract<
  ClientMessage,
  { type: "get_claude_project_trust" | "trust_claude_project" }
>;

type ReviewedFile = ClaudeProjectReview["directories"][number]["files"][number];

interface TrustTarget {
  cwd: string;
  additional: string[];
  session?: SessionInfo & { process: SdkProcess };
}

/** The directories `start` and `resume_session` would pass to Claude Code. */
function resolveTarget(server: BridgeWebSocketServer, msg: TrustMessage): TrustTarget {
  if (msg.sessionId) {
    const session = server.sessionManager.get(msg.sessionId);
    if (!session || !(session.process instanceof SdkProcess)) {
      throw new Error("The Claude session is not running");
    }
    const directories = session.process.settingsDirectories ?? {
      cwd: session.worktreePath ?? session.projectPath,
      additional: [],
    };
    return { ...directories, session: session as TrustTarget["session"] };
  }
  const assignment = msg.claudeSessionId
    ? server.workspaceStore?.getAssignment("claude", msg.claudeSessionId)
    : undefined;
  const project =
    !assignment && msg.projectId
      ? server.workspaceStore?.getProject(msg.projectId)
      : undefined;
  if (!assignment && msg.projectId && !project) {
    throw new Error(`Project not found: ${msg.projectId}`);
  }
  const worktree = msg.claudeSessionId
    ? server.worktreeStore?.get(msg.claudeSessionId)?.worktreePath
    : undefined;
  const absolute = (path: string) => resolvePlatformPath(path, server.platform);
  return {
    cwd: absolute(
      msg.worktreePath ??
        (worktree && worktreeExists(worktree) ? worktree : undefined) ??
        project?.rootPaths[0] ??
        msg.projectPath,
    ),
    additional: (
      (assignment ?? project)?.rootPaths.slice(1) ??
      msg.additionalDirectories ??
      []
    ).map(absolute),
  };
}

async function requireAllowed(
  server: BridgeWebSocketServer,
  { cwd, additional }: TrustTarget,
): Promise<void> {
  for (const path of [cwd, ...additional]) {
    if (
      !isPathAllowed(server, path) ||
      !(await isCanonicalPathAllowed(server, await realpath(path))) ||
      isBridgeDataPath(path)
    ) {
      throw new Error(`Directory is not allowed: ${path}`);
    }
  }
}

/**
 * A directory above the project can lie outside the allowed ones. Claude Code
 * reads its `.mcp.json`, but the client may not: it gets the names only.
 */
async function withholdForbidden(
  server: BridgeWebSocketServer,
  review: ClaudeProjectReview,
): Promise<ClaudeProjectReview> {
  const visible = async (file: ReviewedFile): Promise<ReviewedFile> => {
    if (file.hash === undefined) return file;
    const allowed =
      isPathAllowed(server, file.path) &&
      (await realpath(file.path).then(
        (real) => isCanonicalPathAllowed(server, real),
        () => false,
      ));
    if (allowed) return file;
    const { content: _, ...rest } = file;
    return {
      ...rest,
      entries: file.entries.map((entry) => ({ ...entry, detail: "" })),
      withheld: true,
    };
  };
  return {
    ...review,
    directories: await Promise.all(
      review.directories.map(async (directory) => ({
        ...directory,
        files: await Promise.all(directory.files.map(visible)),
      })),
    ),
  };
}

/**
 * Show what an untrusted directory would load into Claude Code, and record
 * the user's approval of it. Reached through client messages only.
 */
export async function handleClaudeProjectTrust(
  server: BridgeWebSocketServer,
  msg: TrustMessage,
  ws: WebSocket,
): Promise<void> {
  const answer = (fields: Record<string, unknown>) =>
    server.send(ws, { type: "claude_project_trust", requestId: msg.requestId, ...fields });
  try {
    const target = resolveTarget(server, msg);
    await requireAllowed(server, target);
    const { cwd, additional, session } = target;
    let approved = false;
    if (msg.type === "trust_claude_project") {
      // When the files changed since they were shown, the answer has the new
      // review, still untrusted, for the user to look at again.
      approved = trustReviewedClaudeProject(cwd, additional, msg.fingerprint);
    }
    const review = reviewClaudeProject(cwd, additional);
    let reloaded = false;
    if (
      approved &&
      review.state === "trusted" &&
      session &&
      !session.queuedInput &&
      session.process.canReloadProjectSettings
    ) {
      session.process.reloadProjectSettings();
      reloaded = true;
    }
    answer({ review: await withholdForbidden(server, review), ...(reloaded ? { reloaded } : {}) });
  } catch (error) {
    answer({ error: error instanceof Error ? error.message : String(error) });
  }
}
