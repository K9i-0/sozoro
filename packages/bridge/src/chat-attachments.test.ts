import { createHash } from "node:crypto";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { WebSocket } from "ws";
import { PinStore } from "./pin-store.js";
import { parseClientMessage } from "./parser.js";
import { SharedStateStore } from "./shared-state-store.js";
import { UploadStore } from "./upload-store.js";
import { BridgeWebSocketServer } from "./websocket.js";

type Json = Record<string, any>;

/**
 * A `copilot --acp` that opens the last path in the prompt. It asks before
 * reading, as Copilot does outside the project, and answers with the content.
 */
const CLI = `#!${process.execPath}
const fs = require("node:fs"), path = require("node:path");
if (process.argv.includes("--help")) { console.log("  --acp"); process.exit(); }
const store = path.join(__dirname, "sessions.json");
const read = () => fs.existsSync(store) ? JSON.parse(fs.readFileSync(store, "utf8")) : {};
let session, prompt, file;
const send = (message) => process.stdout.write(JSON.stringify({ jsonrpc: "2.0", ...message }) + "\\n");
const update = (update) => send({ method: "session/update", params: { sessionId: session.id, update } });
const say = (kind, text) => update({ sessionUpdate: kind, messageId: "m", content: { type: "text", text } });
const select = (id, value) => ({ id, category: id, type: "select", name: id, currentValue: value, options: [{ value, name: value }] });
const config = { configOptions: [select("mode", "https://agentclientprotocol.com/protocol/session-modes#agent"), select("model", "m1"), select("allow_all", "off")] };
const handle = {
  initialize: () => ({ agentInfo: { version: "1" }, agentCapabilities: { loadSession: true, sessionCapabilities: { list: {} } } }),
  "session/new": () => { session = { id: "c" + process.pid, turns: [] }; return { sessionId: session.id, ...config }; },
  "session/load": ({ sessionId }) => { session = read()[sessionId]; for (const turn of session.turns) say("user_message_chunk", turn); return config; },
  "session/set_config_option": () => config,
};
require("node:readline").createInterface({ input: process.stdin }).on("line", (line) => {
  const { id, method, params, result } = JSON.parse(line);
  if (method === "session/prompt") {
    prompt = { id, text: params.prompt.at(-1).text };
    file = /^- (.+) \\(\\d+ bytes/m.exec(prompt.text)?.[1] ?? prompt.text;
    session.turns.push(prompt.text);
    fs.writeFileSync(store, JSON.stringify({ ...read(), [session.id]: session }));
    const call = { toolCallId: "t" + id, kind: "read", title: "View", rawInput: { path: file } };
    update({ sessionUpdate: "tool_call", status: "pending", ...call });
    send({ id: 900, method: "session/request_permission", params: { sessionId: session.id, toolCall: { ...call, locations: [{ path: file }] }, options: [{ optionId: "yes", kind: "allow_once" }, { optionId: "no", kind: "reject_once" }] } });
  } else if (method && handle[method]) send({ id, result: handle[method](params) });
  else if (id === 900) {
    say("agent_message_chunk", result.outcome.optionId === "yes" ? fs.readFileSync(file, "utf8") : "refused");
    send({ id: prompt.id, result: { stopReason: "end_turn" } });
  }
});
`;

describe.skipIf(process.platform === "win32")("files attached to a chat", () => {
  let dir: string;
  let http: Server;
  let bridge: BridgeWebSocketServer;
  let sent: Json[];
  let send: (message: Json) => void;

  beforeEach(async () => {
    dir = realpathSync(mkdtempSync(join(tmpdir(), "sozoro-attachments-")));
    mkdirSync(join(dir, "project"));
    const bin = join(dir, "copilot");
    writeFileSync(bin, CLI);
    chmodSync(bin, 0o755);
    vi.stubEnv("SOZORO_COPILOT_BIN", bin);
    const uploadStore = new UploadStore();
    http = createServer((req, res) => void uploadStore.handleRequest(req, res));
    await new Promise<void>((done) => http.listen(0, "127.0.0.1", done));
    bridge = new BridgeWebSocketServer({
      server: http,
      allowedDirs: [join(dir, "project")],
      uploadStore,
      fileUploadMaxBytes: 1000,
      detectAcpProvider: async (id) => id === "copilot",
      pinStore: new PinStore(join(dir, "pins")),
      sharedStateStore: new SharedStateStore(join(dir, "shared")),
    });
    sent = [];
    const ws = { readyState: WebSocket.OPEN, send: (body: string) => sent.push(JSON.parse(body)) } as unknown as WebSocket;
    (bridge as any).wss.clients.add(ws);
    send = (message) => {
      const parsed = parseClientMessage(JSON.stringify(message));
      if (!parsed) throw new Error(`invalid: ${JSON.stringify(message)}`);
      void (bridge as any).handleClientMessage(parsed, ws);
    };
    await (bridge as any).refreshAcpAvailability();
  });

  afterEach(async () => {
    bridge.close();
    http.closeAllConnections();
    http.close();
    vi.unstubAllEnvs();
    rmSync(dir, { recursive: true, force: true });
  });

  const next = async (match: (message: Json) => boolean, from = 0): Promise<Json> =>
    vi.waitFor(() => {
      const found = sent.slice(from).find(match);
      if (!found) throw new Error(`not yet: ${JSON.stringify(sent.slice(from)).slice(0, 2000)}`);
      return found;
    }, { timeout: 4_000, interval: 10 });

  const open = async (message: Json): Promise<string> => {
    const from = sent.length;
    send({ provider: "copilot", projectPath: join(dir, "project"), permissionMode: "default", ...message });
    const { sessionId } = await next((item) => item.subtype === "session_created", from);
    await next((item) => item.subtype === "init", from);
    return sessionId;
  };
  let uploads = 0;
  const prepare = async (sessionId: string, fields: Json = {}): Promise<Json> => {
    const requestId = `r${++uploads}`;
    const from = sent.length;
    send({
      type: "prepare_file_upload", purpose: "attachment", sessionId, projectPath: "/ignored", directoryPath: "",
      fileName: "売上 1.csv", sizeBytes: 5, conflictPolicy: "rename", requestId, ...fields,
    });
    return next((item) => item.requestId === requestId, from);
  };
  const upload = async (sessionId: string, content = "a,b,1"): Promise<Json> => {
    const ready = await prepare(sessionId, { sizeBytes: Buffer.byteLength(content) });
    const port = (http.address() as AddressInfo).port;
    const response = await fetch(`http://127.0.0.1:${port}${ready.uploadUrl}`, { method: "PUT", body: content });
    expect(response.status).toBe(201);
    const from = sent.length;
    send({
      type: "finalize_file_upload", uploadToken: ready.uploadToken, requestId: ready.requestId,
      sha256: createHash("sha256").update(content).digest("hex"),
    });
    await next((item) => item.type === "file_upload_complete", from);
    return ready;
  };
  const root = join(homedir(), ".ccpocket", "attachments");
  const folder = (sessionId: string) => bridge.sessionManager.get(sessionId)!.attachmentFolder!;

  it("lets the agent read them without asking, also after a resume", async () => {
    expect((bridge as any).protocolCapabilities()).toContain("file_attachments_v1");
    const sessionId = await open({ type: "start" });
    const { attachmentId, expiresAt } = await upload(sessionId);
    const path = realpathSync(join(root, folder(sessionId), attachmentId, "売上 1.csv"));

    let from = sent.length;
    send({ type: "input", sessionId, text: "Sum it up", clientMessageId: "m1", fileAttachments: [{ id: attachmentId }] });
    expect(await next((item) => item.type === "result", from)).toMatchObject({ result: "a,b,1" });
    expect(sent.slice(from).some((item) => item.type === "permission_request")).toBe(false);
    // The sender learns what the message has become.
    const echo = sent.slice(from).find((item) => item.type === "user_input")!;
    expect(echo.clientMessageId).toBe("m1");
    expect(echo.text).toMatch(/^Sum it up\n\n\[sozoro attachments\]\n/);
    expect(echo.text).toContain(`\n- ${path} (5 bytes, kept until ${expiresAt})`);

    const conversation = bridge.sessionManager.get(sessionId)!.claudeSessionId!;
    const used = folder(sessionId);
    from = sent.length;
    send({ type: "stop_session", sessionId });
    await vi.waitFor(() => expect(bridge.sessionManager.get(sessionId)).toBeUndefined());
    expect(existsSync(path)).toBe(true);
    const resumed = await open({ type: "resume_session", sessionId: conversation });
    expect(folder(resumed)).toBe(used);
    from = sent.length;
    send({ type: "input", sessionId: resumed, text: path });
    expect(await next((item) => item.type === "result", from)).toMatchObject({ result: "a,b,1" });
    expect(sent.slice(from).some((item) => item.type === "permission_request")).toBe(false);
  });

  it("asks before reading the files of another conversation", async () => {
    const other = await open({ type: "start" });
    const { attachmentId } = await upload(other);
    const sessionId = await open({ type: "start" });
    let from = sent.length;
    send({ type: "input", sessionId, text: join(realpathSync(root), folder(other), attachmentId, "売上 1.csv") });
    await next((item) => item.type === "permission_request", from);

    from = sent.length;
    send({ type: "input", sessionId, text: "Hi", clientMessageId: "m2", fileAttachments: [{ id: attachmentId }] });
    expect(await next((item) => item.type === "input_rejected", from)).toMatchObject({ clientMessageId: "m2" });
  });

  it("refuses names, sizes and sessions it cannot take", async () => {
    const sessionId = await open({ type: "start" });
    expect(await prepare(sessionId, { fileName: "../key" })).toMatchObject({ errorCode: "file_upload_not_allowed" });
    expect(await prepare(sessionId, { sizeBytes: 1001 })).toMatchObject({ errorCode: "file_upload_too_large" });
    expect(await prepare("gone")).toMatchObject({ errorCode: "file_upload_unavailable" });
    expect(existsSync(join(root, folder(sessionId)))).toBe(false);
  });

  it("goes on with the same files in a session that continues another", async () => {
    const sessionId = await open({ type: "start" });
    await upload(sessionId);
    const forked = bridge.sessionManager.create(
      join(dir, "project"), {}, undefined, undefined, "copilot", undefined,
      { attachmentFolder: folder(sessionId) }, {},
    );
    expect(folder(forked)).toBe(folder(sessionId));
    expect(folder(await open({ type: "start" }))).not.toBe(folder(sessionId));
  });
});

describe("attachment messages", () => {
  const valid = (message: Json) => parseClientMessage(JSON.stringify(message)) !== null;
  const prepare = {
    type: "prepare_file_upload", projectPath: "/p", directoryPath: "", fileName: "a", sizeBytes: 1,
    conflictPolicy: "rename", requestId: "r",
  };

  it("takes ids only, and a session for an attachment", () => {
    const id = `mjtz0000-${"a".repeat(24)}`;
    expect(valid({ type: "input", text: "", fileAttachments: [{ id }] })).toBe(true);
    expect(valid({ type: "input", text: "", fileAttachments: [{ id: "../../bridge-api-key" }] })).toBe(false);
    expect(valid({ type: "input", text: "", fileAttachments: Array(11).fill({ id }) })).toBe(false);
    expect(valid(prepare)).toBe(true);
    expect(valid({ ...prepare, purpose: "attachment", sessionId: "s" })).toBe(true);
    expect(valid({ ...prepare, purpose: "attachment" })).toBe(false);
    expect(valid({ ...prepare, sessionId: "s" })).toBe(false);
    expect(valid({ ...prepare, purpose: "other", sessionId: "s" })).toBe(false);
  });
});
