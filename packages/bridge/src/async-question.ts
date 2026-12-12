import { fileURLToPath } from "node:url";
import {
  SESSION_TOOL_SERVER_NAME,
  sessionToolInputSchema,
  type SessionToolDefinition,
  type SessionToolHost,
} from "./session-messaging.js";
import type { SessionToolServerSpec } from "./session-tool-relay.js";

// The provider records the invocation in the conversation. No callback,
// pending permission, or cross-session access is needed to post the card.
const question: SessionToolDefinition = {
  name: "ask_user_async",
  description: "Ask the user an optional question in a Sozoro chat card and immediately continue independent work. Prefer this for preferences or when asked to ask asynchronously. An answer may arrive later as a normal user message. For required answers use the native question tool. Never use this for permissions, plan approval, secrets or consent.",
  params: {
    question: { type: "string", required: true, description: "One clear question for the user." },
    options: { type: "string", description: "Optional choices, one per line. Free text is always available." },
  },
};
const posted = "Question posted. Continue independent work. No answer or approval has been given.";

export function withAsyncQuestion(host?: SessionToolHost): SessionToolHost {
  return {
    definitions: [...(host?.definitions ?? []), question],
    async call(name, args) {
      if (name !== question.name) {
        return host ? host.call(name, args) : { text: "Unknown tool", isError: true };
      }
      return typeof args.question === "string" && args.question.trim()
        ? { text: posted } : { text: "Missing question", isError: true };
    },
  };
}

// Antigravity without session messaging needs only a stateless stdio
// responder. Never start a listener or grant messaging to show a question.
export function questionOnlyServer(): SessionToolServerSpec {
  const tool = { name: question.name, description: question.description, inputSchema: sessionToolInputSchema(question) };
  return {
    name: SESSION_TOOL_SERVER_NAME,
    command: process.execPath,
    args: [fileURLToPath(new URL("../relay/session-tools-relay.mjs", import.meta.url)),
      "--question-only", JSON.stringify({ tool, posted })],
    env: [],
    toolNames: [question.name],
  };
}
