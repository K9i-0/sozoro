import type { Provider } from "../parser.js";

/** Who started a worker session (docs/session-messaging.md). */
export type WorkerOrigin =
  | {
      kind: "bot";
      botId: string;
      operationId: string;
      name?: string;
      deleted?: boolean;
      issue?: "failure" | "unknown";
    }
  | {
      kind: "session";
      /** Runtime id of the parent, only while it is running. */
      sessionId?: string;
      provider: Provider;
      /** Lasting id of the parent's conversation. */
      conversationId?: string;
      name?: string;
    };
