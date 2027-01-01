import { readsOnlyAttachments } from "./attachment-store.js";
import { randomBytes, randomUUID } from "node:crypto";
import { EventEmitter } from "node:events";
import { existsSync } from "node:fs";
import {
  cleanCommandOutput,
  describeAcpTool,
  elicitationContentFromAnswer,
  elicitationFieldsFromSchema,
  fileChangesFromContent,
  imageBlocksFromToolContent,
  isRecord,
  numberOr,
  stringOr,
  textFromToolContent,
  type AcpToolDescription,
  type ElicitationField,
} from "./acp-protocol.js";
import {
  AcpStartError,
  type AcpCatalog,
  type AcpProcessEvents,
  type AcpSessionProcess,
  type AcpSettings,
  type AcpStartOptions,
  type InputAdmission,
} from "./acp-provider.js";
import {
  AcpError,
  AcpRpcClient,
  buildAcpInitializeParams,
  StdioAcpTransport,
  type AcpTransport,
} from "./acp-transport.js";
import { copilotBin, copilotEnv } from "./copilot-cli.js";
import { CopilotSubagents } from "./copilot-subagents.js";
import {
  AGENT_MODE,
  APPROVAL_OPTION,
  AUTOPILOT_MODE,
  buildCopilotCatalog,
  COPILOT_MODE_SETTINGS,
  copilotPermissionMode,
  copilotPermissionModes,
  EFFORT_OPTION,
  MODE_LOOSENESS,
  MODE_OPTION,
  MODEL_OPTION,
  parseCopilotConfig,
  rememberCopilotEfforts,
  type CopilotConfigState,
} from "./copilot-config.js";
import {
  REQUEST_REFUSED,
  type AssistantContent,
  type MediaAttachmentInput,
  type PermissionMode,
  type ProcessStatus,
  type ServerMessage,
  type SubagentRef,
} from "./parser.js";
import { SESSION_TOOL_SERVER_NAME } from "./session-messaging.js";
import { imagePlaceholder, type SessionHistoryMessage } from "./sessions-index.js";
import { resolveBridgeCommand, type SessionEnvResolver } from "./session-shell-env.js";
import type { SessionToolServerSpec } from "./session-tool-relay.js";

export const COPILOT_CLI_NOT_FOUND_MESSAGE =
  "GitHub Copilot CLI (`copilot`) was not found on the Bridge machine. Install it and restart the Bridge.";
export const COPILOT_AUTH_REQUIRED_MESSAGE =
  "GitHub Copilot CLI is not signed in. Run `copilot login` on the Bridge machine, then try again.";

const CONTEXT_START = "\n[sozoro worker policy]\n";
const CONTEXT_END = "\n[/sozoro worker policy]";

/**
 * Follows the message of the user, because Copilot also uses it as the title.
 * Copilot would store an ACP resource as a file, which the model may not read.
 */
function initialContextBlock(context: string): string {
  return `${CONTEXT_START.trimStart()}${context}${CONTEXT_END}`;
}

/** A stored message as the user wrote it. */
function withoutInitialContext(text: string): string {
  const start = text.endsWith(CONTEXT_END) ? text.lastIndexOf(CONTEXT_START) : -1;
  return start < 0 ? text : text.slice(0, start);
}

/** From the answer to `/usage`. A total that lacks something reads differently. */
const AI_CREDITS = /^\s*Requests:\s+(\d+(?:\.\d+)?) AI Credits \(/m;
const USAGE_ANSWER = /^Session Usage\n[^]*\n\s*Requests:/;
/** The user names the session in the chat. */
const USER_RENAME = /^\s*\/rename\s/;

/** Copilot refuses a name with other characters or a longer one. */
const MAX_NAME_LENGTH = 100;

function storableName(name: string): string {
  const clean = name.replace(/"/g, "'").replace(/[\p{Cc}\s]+/gu, " ").trim();
  let short = "";
  for (const char of clean) {
    if (short.length + char.length > MAX_NAME_LENGTH) break;
    short += char;
  }
  return short.trim();
}

/** Copilot may have cut a title anywhere. */
export function titleWithoutInitialContext(title: string): string {
  const start = title.indexOf(CONTEXT_START);
  if (start >= 0) return title.slice(0, start);
  const lastLine = title.lastIndexOf("\n");
  const cut = lastLine >= 0 && title.length > lastLine + 1 && CONTEXT_START.startsWith(title.slice(lastLine));
  return cut ? title.slice(0, lastLine) : title;
}

/** Replaying a long conversation takes a while. */
const LOAD_TIMEOUT_MS = 10 * 60_000;

/** Slash commands run in Copilot itself and answer within milliseconds. */
const COMMAND_TIMEOUT_MS = 15_000;

/** Copilot announces its slash commands shortly after a session opens. */
const COMMANDS_WAIT_MS = 5_000;

/**
 * Other names the CLI has for its commands. Its server mode reports them
 * (`session.commands.list`), but ACP leaves them out of the announced list.
 * Commands of the terminal alone, like `/diff`, do not belong here: over ACP
 * their text goes to the model.
 */
const COMMAND_ALIASES: Readonly<Record<string, { command: string; note?: string }>> = {
  goal: { command: "autopilot", note: "turns approvals off" },
  loop: { command: "every" },
  yolo: { command: "allow-all" },
  cd: { command: "cwd" },
  models: { command: "model" },
  sessions: { command: "session" },
};

/** Copilot's extension for adding a message to the running turn. */
const STEERING_METHOD = "_session/steering";

type JsonObject = Record<string, unknown>;
type Images = Array<{ base64: string; mimeType: string }>;

export function createCopilotTransport(args: readonly string[] = []): AcpTransport {
  return new StdioAcpTransport((cwd, env) => {
    const bin = copilotBin();
    return {
      // With a session environment the lookup would follow that
      // environment's PATH; the CLI stays the one on the Bridge's PATH.
      command: env ? resolveBridgeCommand(bin) : bin,
      args: ["--acp", ...args],
      cwd,
      env: copilotEnv(env ?? process.env),
      cliNotFoundMessage: COPILOT_CLI_NOT_FOUND_MESSAGE,
    };
  });
}

export function isCopilotAuthError(err: unknown): boolean {
  return (
    err instanceof AcpError &&
    (err.code === -32000 || /authentication required/i.test(err.message))
  );
}

/** Copilot reports a created file with an empty `oldText` instead of none. */
function markCreatedFiles(update: JsonObject): JsonObject {
  if (!Array.isArray(update.content)) return update;
  return {
    ...update,
    content: update.content.map((block) =>
      isRecord(block) && block.type === "diff" && block.oldText === ""
        ? { ...block, oldText: null }
        : block,
    ),
  };
}

function questionInput(fields: ElicitationField[], message: string): JsonObject {
  return {
    ...(message ? { message } : {}),
    questions: fields.map((field) => ({
      id: field.id,
      question: field.question,
      header: "",
      options: field.options.map((option) => ({ label: option.label, description: "" })),
      multiSelect: field.type === "multi",
      // Free text is possible unless the schema offers options only.
      isOther: field.otherId !== undefined || field.options.length === 0,
    })),
  };
}

/**
 * A tool of the Bridge, whose server gets another name in every process (see
 * sessionToolServer). A stored conversation still has the earlier ones.
 */
const SESSION_TOOL_TITLE = new RegExp(`^${SESSION_TOOL_SERVER_NAME}-[0-9a-f]{8}-(\\w+)$`);

function describeCopilotTool(update: JsonObject, cwd: string): AcpToolDescription {
  const rawInput = isRecord(update.rawInput) ? update.rawInput : {};
  const title = stringOr(update.title);
  const sessionTool = update.kind !== "execute" && SESSION_TOOL_TITLE.exec(title)?.[1];
  if (sessionTool) {
    return {
      toolName: `mcp__${SESSION_TOOL_SERVER_NAME}__${sessionTool}`,
      input: { ...rawInput },
    };
  }
  if (title === "ask_user") {
    const fields = elicitationFieldsFromSchema(rawInput.requestedSchema);
    return {
      toolName: "AskUserQuestion",
      input: questionInput(fields, stringOr(rawInput.message).trim()),
    };
  }
  if (isSubAgentStart(rawInput)) return { toolName: "Agent", input: { ...rawInput } };
  const known = describeAcpTool(markCreatedFiles(update), cwd);
  if (known?.toolName === "Bash") {
    const description = stringOr(rawInput.description);
    return description
      ? { ...known, input: { ...known.input, description } }
      : known;
  }
  return known ?? {
    toolName: title || stringOr(update.kind, "other"),
    input: { ...rawInput },
  };
}

function rawToolOutput(update: JsonObject): string {
  const rawOutput = isRecord(update.rawOutput) ? update.rawOutput : {};
  return (
    textFromToolContent(update.content) ||
    stringOr(rawOutput.content) ||
    stringOr(rawOutput.message)
  );
}

/** Copilot titles its `task` tool with the description of the task. */
function isSubAgentStart(rawInput: JsonObject): boolean {
  return Boolean(stringOr(rawInput.agent_type)) && typeof rawInput.prompt === "string";
}

/**
 * Sub-agents report in the session of the agent that started them, several at
 * a time. What they write goes to that agent, which reads it with a tool.
 */
function subAgentId(update: JsonObject): string {
  const meta = isRecord(update._meta) ? update._meta["github.com/copilot"] : undefined;
  return isRecord(meta) ? stringOr(meta.agentId) : "";
}

function isFromSubAgent(update: JsonObject): boolean {
  return subAgentId(update) !== "";
}

/**
 * Status lines Copilot prints as if the agent had said them. Both repeat what
 * the client already shows (a file card, an interrupted turn) and are missing
 * from the stored conversation. Other notices stay visible.
 */
function isRedundantNotice(update: JsonObject, text: string): boolean {
  if (stringOr(update.messageId)) return false;
  return (
    text === "Info: Operation cancelled by user" ||
    /^Info: (?:\/|[A-Za-z]:\\)[^\n]*$/.test(text)
  );
}

interface PendingPermission {
  requestId: number | string;
  toolUseId: string;
  /** Tool call the request belongs to. */
  callId: string;
  toolName: string;
  input: JsonObject;
  options: Array<{ optionId: string; kind: string }>;
}

interface PendingQuestion {
  requestId: number | string;
  toolUseId: string;
  /** Tool call the question belongs to. */
  callId: string;
  input: JsonObject;
  fields: ElicitationField[];
}

interface ToolCallState extends AcpToolDescription {
  kind: string;
  title: string;
  /** The user's decision is already shown as this call's result. */
  settled: boolean;
  fromSubAgent: boolean;
}

interface HeldInput {
  text: string;
  images?: Images;
  /** For this turn only: see {@link CopilotProcess.steer}. */
  settled?: (read: boolean) => void;
}

/** One GitHub Copilot CLI session (`copilot --acp`). */
export class CopilotProcess
  extends EventEmitter<AcpProcessEvents>
  implements AcpSessionProcess
{
  sessionEnvResolver: SessionEnvResolver | null = null;
  /** The attachments of this conversation, which the agent may read without asking. */
  attachmentDirectory?: string;
  // Copilot reports no work that goes on after a turn.
  readonly waitingForBackground = false;

  private readonly createTransport: (args: readonly string[]) => AcpTransport;
  private readonly onlySessionTools: boolean;
  private sessionToolServer: SessionToolServerSpec | undefined;
  private readonly readyPromise: Promise<void>;
  private resolveReady!: () => void;
  private rejectReady!: (err: Error) => void;

  private rpc: AcpRpcClient | null = null;
  private cwd = "";
  private _status: ProcessStatus = "starting";
  private _sessionId: string | null = null;
  private state: CopilotConfigState | undefined;
  private agentVersion: string | undefined;
  private contextUsage: { used: number; size: number } | undefined;
  private contextUsageDirty = false;
  private aiCredits: number | undefined;
  private aiCreditsOutdated = false;
  /** Credits already in the totals per day. Undefined until a resumed session's are read. */
  private recordedCredits: number | undefined;
  /** Of the last turn. Copilot does not say what each model has used. */
  private usedModel: string | undefined;
  /** `/usage` got no answer in time. */
  private usageStalled = false;
  /** That answer can still come, and is not for the chat. */
  private usageExpected = false;
  private _supportsImages = false;
  private supportsSteering = false;
  private ready = false;
  private readonly tokenTotals = new Map<string, number>();
  private commands: { slashCommands: string[]; slashCommandDescriptions: Record<string, string> } = {
    slashCommands: [], slashCommandDescriptions: {},
  };
  /** Listed names that Copilot did not announce, with the command they stand for. */
  private commandAliases = new Map<string, string>();
  /** Resolves with the next list of slash commands. */
  private commandsAnnounced: (() => void) | undefined;
  /** What a slash command of the Bridge has answered so far; not for the chat. */
  private commandOutput: string | undefined;
  private resumed = false;
  private stopped = false;
  private exited = false;
  private replaying = false;
  private replayedUserTurns = 0;
  private replayedMessages = 0;
  /** Goes to the model with the next message, but is not shown in the chat. */
  private initialContext: string | undefined;

  private turnActive = false;
  /** A name that waits until no turn runs. */
  private newName: {
    name: string;
    settled: (stored: boolean) => void;
    /** If the `/rename` works that the user has sent, this name is outdated. */
    outdated?: boolean;
  } | undefined;
  /** The name the user asks for, if the turn is a `/rename` of theirs. */
  private userRename: string | undefined;
  private cancelRequested = false;
  private turnStartedAt = 0;
  private turnToolCalls = 0;
  private turnFileEdits = 0;
  private lastResultText = "";
  /** Copilot can report any of them as the title. */
  private readonly prompts = new Set<string>();
  /** Messages in the order they were sent, until Copilot has taken them. */
  private outbox: HeldInput[] = [];
  /** Messages added to the running turn that the model has not read yet. */
  private unread: HeldInput[] = [];
  /** Tells an answer for an earlier turn from one for the running turn. */
  private turn = 0;
  /** The first message of the outbox is being added to the running turn. */
  private steering = false;
  private steeringRefused = false;
  /** The user denied something since the model was last called. */
  private denied = false;
  /** Tool calls that have already asked the user something. */
  private readonly askedCalls = new Set<string>();

  private textBuffer = "";
  private thinkingBuffer = "";
  private bufferedMessageId: string | undefined;
  /** Tool calls of sub-agents that arrived while Copilot was writing. */
  private heldToolCalls: JsonObject[] = [];
  private readonly subAgents = new CopilotSubagents();
  /** Open tool calls, for the conversations of the sub-agents. */
  private readonly subAgentCalls = new Map<string, AcpToolDescription & { caller: string }>();
  private readonly toolCalls = new Map<string, ToolCallState>();
  private readonly pendingPermissions = new Map<string, PendingPermission>();
  private readonly pendingQuestions = new Map<string, PendingQuestion>();
  private changingPermissionMode = false;
  /** Changes the user makes during startup come after the start options. */
  private settingsQueue: Promise<unknown>;
  private openSettings!: () => void;
  private pendingChanges = 0;
  /** The latest mode change under way; resolves to why input must not follow it. */
  private modeChange: Promise<string | undefined> | undefined;
  private reportsApprovals = false;
  /** Lets input that waits elsewhere notice that the user pressed stop. */
  private interruptCount = 0;

  constructor(options?: {
    createTransport?: (args: readonly string[]) => AcpTransport;
    /** The agent can call the Bridge's tools and nothing else. */
    onlySessionTools?: boolean;
  }) {
    super();
    this.onlySessionTools = options?.onlySessionTools ?? false;
    this.createTransport = options?.createTransport ?? createCopilotTransport;
    this.readyPromise = new Promise<void>((resolve, reject) => {
      this.resolveReady = resolve;
      this.rejectReady = reject;
    });
    this.settingsQueue = new Promise<void>((resolve) => {
      this.openSettings = resolve;
    });
    // Callers that never wait must not see an unhandled rejection.
    this.readyPromise.catch(() => {});
  }

  waitUntilReady(): Promise<void> {
    return this.readyPromise;
  }

  get status(): ProcessStatus {
    return this._status;
  }

  get sessionId(): string | null {
    return this._sessionId;
  }

  get isRunning(): boolean {
    return this.rpc !== null && !this.stopped;
  }

  get isReady(): boolean {
    return this.ready;
  }

  get isReplaying(): boolean {
    return this.replaying;
  }

  get isTurnActive(): boolean {
    return this.turnActive;
  }

  get isWaitingForInput(): boolean {
    // A message that waits for a command of the Bridge starts the next turn.
    return this.ready && !this.turnActive && this.outbox.length === 0;
  }

  get supportsImages(): boolean {
    return this._supportsImages;
  }

  get model(): string | undefined {
    return this.state?.config.baseModel;
  }

  get permissionMode(): PermissionMode | undefined {
    return this.state && copilotPermissionMode(this.state);
  }

  get catalog(): AcpCatalog {
    return this.state
      ? buildCopilotCatalog(this.state, this.agentVersion)
      : { models: [], modelOptions: [], permissionModes: [] };
  }

  get settings(): AcpSettings {
    const permissionMode = this.permissionMode;
    return {
      ...this.catalog,
      thoughtLevels: [...(this.state?.config.thoughtLevels ?? [])],
      ...(permissionMode ? { permissionMode } : {}),
      ...(this.contextUsage ? { contextUsage: { ...this.contextUsage } } : {}),
      ...(this.aiCredits ? { aiCredits: this.aiCredits } : {}),
      supportsFork: false,
      supportsMediaAttachments: false,
    };
  }

  // ---- lifecycle ----------------------------------------------------------

  start(projectPath: string, options?: AcpStartOptions): void {
    if (this.rpc) return;
    this.cwd = projectPath;
    this.initialContext = options?.initialContext;
    this.resumed = options?.sessionId !== undefined;
    // From the start: new input must be recorded below the restored messages.
    this.replaying = this.resumed;
    this.stopped = false;
    this.exited = false;
    const server = options?.sessionToolServer;
    // A server of the same name in the user's own MCP settings would take the
    // place of this one, and the approval below knows a tool by that name.
    this.sessionToolServer = server && {
      ...server,
      name: `${server.name}-${randomBytes(4).toString("hex")}`,
    };
    const transport = this.createTransport(this.onlySessionTools ? this.restrictedArgs() : []);
    this.rpc = new AcpRpcClient(transport, {
      agentName: "GitHub Copilot",
      onNotification: (method, params) => {
        if (method === "session/update" && isRecord(params.update)) {
          this.handleUpdate(params.update);
        }
      },
      requests: {
        "session/request_permission": (id, params) => this.handlePermissionRequest(id, params),
        "elicitation/create": (id, params) => this.handleQuestion(id, params),
      },
    });
    transport.on("error", (err) => {
      if (this.ready) {
        // The connection is closed for good, whether or not an exit follows.
        const { rpc } = this;
        this.handleExit(null);
        rpc?.stop();
        return;
      }
      // A missing working directory fails the spawn with ENOENT as well.
      if (!existsSync(projectPath)) {
        this.failStart(`Project folder not found: ${projectPath}`);
        return;
      }
      const notFound = (err as NodeJS.ErrnoException).code === "ENOENT";
      this.failStart(
        notFound ? COPILOT_CLI_NOT_FOUND_MESSAGE : err.message,
        notFound ? "copilot_cli_not_found" : undefined,
      );
    });
    transport.on("exit", (code) => this.handleExit(code));
    const sessionEnv = this.sessionEnvResolver?.(projectPath);
    if (sessionEnv && sessionEnv !== process.env) {
      transport.start(projectPath, sessionEnv);
    } else {
      transport.start(projectPath);
    }
    void this.bootstrap(options).catch((err: unknown) => {
      const authRequired = isCopilotAuthError(err);
      this.failStart(
        authRequired
          ? COPILOT_AUTH_REQUIRED_MESSAGE
          : err instanceof Error ? err.message : String(err),
        authRequired ? "copilot_auth_required" : undefined,
      );
    });
  }

  private restrictedArgs(): string[] {
    const { name, toolNames, reviewedToolNames = [] } =
      this.sessionToolServer ?? { name: "", toolNames: [] };
    const tools = [...toolNames, ...reviewedToolNames].map((tool) => `${name}-${tool}`);
    return [
      "--disable-builtin-mcps",
      "--no-custom-instructions",
      // Without a value the option would allow everything.
      "--available-tools", ...(tools.length > 0 ? tools : [""]),
    ];
  }

  /** Copilot does not store them, so a resumed session needs them again. */
  private mcpServers(): JsonObject[] {
    const server = this.sessionToolServer;
    if (!server) return [];
    const { name, command, args, env } = server;
    return [{ name, command, args, env }];
  }

  private async bootstrap(options?: AcpStartOptions): Promise<void> {
    const initialized = await this.request(
      "initialize",
      // Without the form capability Copilot cannot ask the user questions.
      buildAcpInitializeParams({ elicitation: { form: {} } }),
    );
    const agentInfo = isRecord(initialized.agentInfo) ? initialized.agentInfo : {};
    this.agentVersion = stringOr(agentInfo.version) || undefined;
    const capabilities = isRecord(initialized.agentCapabilities)
      ? initialized.agentCapabilities
      : {};
    this._supportsImages =
      isRecord(capabilities.promptCapabilities) &&
      capabilities.promptCapabilities.image === true;
    if (options?.sessionId && capabilities.loadSession !== true) {
      throw new Error("This version of GitHub Copilot CLI cannot resume sessions");
    }
    const meta = isRecord(initialized._meta) ? initialized._meta : {};
    this.supportsSteering = isRecord(meta.steering) && meta.steering.supported === true;

    const session = options?.sessionId
      ? await this.load(options.sessionId)
      : await this.request(
        "session/new",
        { cwd: this.cwd, mcpServers: this.mcpServers() },
        undefined,
        (result) => this.applyConfig(result.configOptions),
      );
    this._sessionId = options?.sessionId ?? (stringOr(session.sessionId) || null);
    if (!this._sessionId) throw new Error("GitHub Copilot did not return a session id");

    await this.addFolders(options?.additionalDirectories ?? []);
    if (options) await this.applyStartOptions(options);
    this.openSettings();
    for (let queue; queue !== this.settingsQueue;) {
      queue = this.settingsQueue;
      await queue;
    }
    if (this.stopped) return;

    this.ready = true;
    this.emitMessage({
      type: "system",
      subtype: "init",
      sessionId: this._sessionId,
      provider: "copilot",
      ...(this.model ? { model: this.model } : {}),
      ...(this.permissionMode ? { permissionMode: this.permissionMode } : {}),
      acpSettings: this.settings,
      ...this.commands,
    });
    this.setStatus("idle");
    this.resolveReady();
    this.aiCreditsOutdated = this.resumed;
    this.recordedCredits = this.resumed ? undefined : 0;
    this.pump();
    this.storeName();
    this.scheduleAiCredits();
  }

  /**
   * Lets the session work outside its project. Copilot 1.0.129 ignores the
   * folders of `session/new` and `--add-dir` in ACP mode, but runs `/add-dir`
   * sent as a prompt. That calls no model and is not part of the conversation.
   * The folders are not stored with the session, so a resume adds them again.
   */
  private async addFolders(folders: string[]): Promise<void> {
    if (folders.length === 0) return;
    const failures: string[] = [];
    // Without the command, its text would be a prompt for the model.
    if (await this.hasCommand("add-dir")) {
      for (const folder of folders) {
        if (/[\r\n]/.test(folder)) {
          failures.push("GitHub Copilot cannot add a folder whose path contains a line break");
          continue;
        }
        const answer = await this.runCommand(`/add-dir "${folder}"`)
          .catch((err: unknown) => {
            // After a timeout the command may still be running.
            if (err instanceof AcpError) return err.message;
            throw err;
          });
        if (!answer.startsWith("Added directory")) {
          failures.push(`GitHub Copilot cannot work in ${folder}: ${answer || "no answer"}`);
        }
      }
    } else {
      failures.push("This version of GitHub Copilot CLI cannot work in more than one folder");
    }
    if (failures.length === 0 || this.stopped) return;
    // A stored conversation stays readable when one of its folders is gone.
    if (!this.resumed) throw new Error(failures.join("\n"));
    this.emitMessage({ type: "error", message: failures.join("\n") });
  }

  private async hasCommand(name: string): Promise<boolean> {
    const listed = () => this.commands.slashCommands.includes(name);
    const deadline = Date.now() + COMMANDS_WAIT_MS;
    while (!listed() && !this.stopped) {
      const remaining = deadline - Date.now();
      if (remaining <= 0) break;
      await new Promise<void>((resolve) => {
        const timer = setTimeout(resolve, remaining);
        this.commandsAnnounced = () => {
          clearTimeout(timer);
          resolve();
        };
      });
    }
    this.commandsAnnounced = undefined;
    return listed();
  }

  /**
   * Stores a name with the conversation, so that it also shows after the
   * session has ended and in Copilot's own terminal. ACP has no method for it,
   * but Copilot runs `/rename` sent as a prompt, without calling a model. That
   * would cancel a running turn, so the name waits for its end. Resolves to
   * false when Copilot did not store it, also when a newer name replaced it.
   * A `generated` name gives way to a `/rename` of the user that is under way.
   */
  rename(name: string, generated = false): Promise<boolean> {
    const storable = storableName(name);
    this.dropNewName();
    if (!storable || this.stopped) return Promise.resolve(false);
    return new Promise((settled) => {
      const outdated = generated && (this.outbox.some(({ text }) => USER_RENAME.test(text)) ||
        (this.turnActive && this.userRename !== undefined));
      this.newName = { name: storable, settled, outdated };
      this.storeName();
    });
  }

  private storeName(): void {
    if (!this.newName || !this.ready || this.stopped || this.turnActive) return;
    // Both go first, and call this again.
    if (this.pendingChanges > 0 || this.outbox.length > 0) return;
    const { name, settled } = this.newName;
    this.newName = undefined;
    // While this is under way no turn starts; see pump().
    this.changeSettings(async () => {
      // Without the command, its text would be a prompt for the model.
      const answer = await this.hasCommand("rename") && await this.runCommand(`/rename ${name}`);
      const stored = typeof answer === "string" && answer.startsWith("Session renamed");
      if (!stored) console.warn(`[copilot] The session name was not stored: ${answer || "no answer"}`);
      settled(stored);
    }).catch(() => settled(false));
  }

  private dropNewName(): void {
    this.newName?.settled(false);
    this.newName = undefined;
  }

  /** Input that waited for the same thing, but is not in the outbox yet, goes first. */
  private scheduleAiCredits(): void {
    if (this.aiCreditsOutdated) setImmediate(() => this.readAiCredits());
  }

  /**
   * ACP does not report what a conversation costs. Copilot answers `/usage`
   * at once, without calling a model or storing anything. Like a name it must
   * not cancel a turn or hold up a message.
   */
  private readAiCredits(): void {
    if (!this.aiCreditsOutdated || !this.ready || this.stopped || this.turnActive) return;
    // It would hold up a message after every turn.
    if (this.usageStalled) return;
    // All of these schedule this again.
    if (this.pendingChanges > 0 || this.outbox.length > 0) return;
    if (!this.commands.slashCommands.includes("usage")) return;
    this.aiCreditsOutdated = false;
    this.changeSettings(async () => {
      // Without an answer the last total would be too low.
      const answer = await this.runCommand("/usage").catch((err: unknown) => {
        this.usageStalled = this.usageExpected = !(err instanceof AcpError);
        return "";
      });
      if (this.stopped) return;
      const reported = AI_CREDITS.exec(answer)?.[1];
      if (reported !== undefined) this.recordCredits(Number(reported));
      const credits = Number(reported) || undefined;
      if (credits === this.aiCredits) return;
      this.aiCredits = credits;
      this.emitSettings();
    }).catch(() => {});
  }

  /** The amount alone: the tokens are recorded as each turn ends. */
  private recordCredits(total: number): void {
    const added = total - (this.recordedCredits ?? total);
    this.recordedCredits = total;
    if (added <= 0) return;
    this.emit("token_usage", {
      model: this.usedModel, inputTokens: 0, cachedInputTokens: 0, outputTokens: 0, usd: added * 0.01,
    });
  }

  /** Runs a slash command while no turn runs and returns what it answers. */
  private async runCommand(command: string): Promise<string> {
    this.commandOutput = "";
    try {
      const result = await this.request(
        "session/prompt",
        { sessionId: this._sessionId, prompt: promptBlocks({ text: command }) },
        COMMAND_TIMEOUT_MS,
      );
      // It uses none itself, but knows those of a turn that failed.
      this.takeTokens(result);
      return this.commandOutput.trim();
    } finally {
      this.commandOutput = undefined;
    }
  }

  private async applyStartOptions(options: AcpStartOptions): Promise<void> {
    const { model, thoughtLevel, permissionMode } = options;
    if (model) {
      // Even when it is reported as current: Copilot 1.0.129 moves a new
      // session to `auto` on the first prompt unless a model was set. Keep
      // Copilot's default when the plan no longer has the model.
      await this.setConfigOption(MODEL_OPTION, model).catch(() => {});
    }
    if (thoughtLevel) {
      // Levels differ per model; keep the one the model starts with.
      await this.applyThoughtLevel(thoughtLevel).catch(() => {});
    }
    if (!permissionMode) return;
    try {
      await this.applyPermissionMode(permissionMode);
    } catch (err) {
      if (this.stopped) return;
      // A stored session comes back with its approvals. Without the mode the
      // user asked for it has to be stricter, or it must not run.
      await this.requireAtMost(permissionMode);
      this.emitMessage({
        type: "error",
        message: `Could not start in the requested permission mode: ${
          err instanceof Error ? err.message : String(err)
        }`,
        errorCode: "set_permission_mode_rejected",
      });
    }
  }

  /** After a refused mode: whatever starts next must not be allowed more. */
  private async requireAtMost(mode: PermissionMode): Promise<void> {
    if (this.state?.approval && this.state.approval.current !== "off") {
      await this.setConfigOption(APPROVAL_OPTION, "off");
    }
    if (this.state?.mode?.current === AUTOPILOT_MODE) {
      await this.setConfigOption(MODE_OPTION, AGENT_MODE);
    }
    if (this.looseness > MODE_LOOSENESS[mode]) {
      throw new Error(`GitHub Copilot did not switch to the ${mode} mode`);
    }
  }

  private get looseness(): number {
    const mode = this.permissionMode;
    if (mode) return MODE_LOOSENESS[mode];
    // An unknown mode still asks while the approvals are known to be on. A new
    // session also does with a CLI that never reports them.
    const asks = this.state?.approval
      ? this.state.approval.current === "off"
      : !this.resumed && !this.reportsApprovals;
    return asks ? MODE_LOOSENESS.default : MODE_LOOSENESS.bypassPermissions;
  }

  private async load(sessionId: string): Promise<JsonObject> {
    this._sessionId = sessionId;
    try {
      return await this.request(
        "session/load",
        { sessionId, cwd: this.cwd, mcpServers: this.mcpServers() },
        LOAD_TIMEOUT_MS,
        (result) => this.applyConfig(result.configOptions),
      );
    } finally {
      this.flushAssistant();
      this.replaying = false;
      this.toolCalls.clear();
      this.endSubAgentCalls();
    }
  }

  stop(): void {
    this.refuseSteers();
    this.stopped = true;
    this.replaying = false;
    this.rejectReady(new Error("GitHub Copilot session stopped"));
    this.openSettings();
    this.commandsAnnounced?.();
    this.clearTurn();
    this.dropNewName();
    this.outbox = [];
    const rpc = this.rpc;
    this.rpc = null;
    rpc?.stop();
  }

  private clearTurn(): void {
    this.turnActive = false;
    this.cancelRequested = false;
    this.pendingPermissions.clear();
    this.pendingQuestions.clear();
    this.toolCalls.clear();
    this.turn++;
    this.steering = false;
    this.steeringRefused = false;
    this.unread = [];
    this.denied = false;
    this.askedCalls.clear();
    this.endSubAgentCalls();
  }

  /** A cancelled call gets no result. */
  private endSubAgentCalls(): void {
    const ended = this.subAgents.turnEnded();
    for (const [id, { caller }] of this.subAgentCalls) {
      if (ended(caller)) this.subAgentCalls.delete(id);
    }
  }

  private failStart(message: string, errorCode?: string): void {
    // After startup the exit handler reports how the session ended.
    if (this.stopped || this.ready) return;
    this.emitMessage({ type: "error", message, ...(errorCode ? { errorCode } : {}) });
    // Before stop(), which would report a generic "stopped" instead.
    this.rejectReady(new AcpStartError(message, errorCode));
    this.stop();
    this.setStatus("idle");
    this.emitExit(null);
  }

  private handleExit(code: number | null): void {
    if (!this.stopped && !this.ready) {
      this.failStart(`GitHub Copilot exited before the session was ready (code ${code})`);
      return;
    }
    // A message can also wait for a command of the Bridge.
    const interrupted = !this.stopped && (this.turnActive || this.outbox.length > 0);
    if (interrupted) this.flushAssistant();
    this.refuseSteers();
    this.rpc = null;
    this.stopped = true;
    this.ready = false;
    this.outbox = [];
    this.clearTurn();
    this.dropNewName();
    if (interrupted) {
      this.emitMessage({
        type: "result",
        subtype: "error",
        error: "GitHub Copilot exited unexpectedly",
        sessionId: this._sessionId ?? undefined,
      });
    }
    this.setStatus("idle");
    this.emitExit(code);
  }

  private emitExit(code: number | null): void {
    if (this.exited) return;
    this.exited = true;
    this.emit("exit", code);
  }

  // ---- input --------------------------------------------------------------

  /** Returns false when the process cannot take the input. */
  sendInput(text: string, images?: Images, attachments?: MediaAttachmentInput[]): boolean {
    if (this.stopped || !this.rpc) return false;
    if (attachments?.length) {
      this.emitMessage({
        type: "error",
        message: "GitHub Copilot sessions accept images, but no PDF, audio, or video files.",
      });
      return true;
    }
    if (this.newName && USER_RENAME.test(text)) this.newName.outdated = true;
    this.outbox.push({ text, ...(images?.length ? { images } : {}) });
    this.pump();
    return true;
  }

  /**
   * Adds a message to the running turn, or not at all: it never starts a turn.
   * Returns false when no message can be added now. Otherwise `settled` tells
   * once whether the model read it, which it does with its next call.
   */
  steer(text: string, images: Images | undefined, settled: (read: boolean) => void): boolean {
    if (!this.ready || this.stopped || !this.turnActive || !this.supportsSteering) return false;
    if (this.steeringRefused || this.cancelRequested || this.denied) return false;
    if ((images?.length && !this.supportsImages) || this.isSlashCommand(text)) return false;
    this.outbox.push({ text, ...(images?.length ? { images } : {}), settled });
    this.pump();
    return true;
  }

  /**
   * Gives back the messages for this turn only: all that the model has not
   * read, or those Copilot has not even confirmed.
   */
  refuseSteers(unconfirmedOnly = false): void {
    const held = [...(unconfirmedOnly ? [] : this.unread), ...this.outbox];
    if (!unconfirmedOnly) this.unread = this.unread.filter((input) => !input.settled);
    this.outbox = this.outbox.filter((input) => !input.settled);
    // The last one first: each goes back to the front of where it came from.
    for (const input of held.reverse()) input.settled?.(false);
  }

  /**
   * Hands the waiting messages to Copilot, one at a time and in order. Settings
   * changes under way go first.
   *
   * A second `session/prompt` would cancel the running turn. A message is added
   * to that turn instead, or waits for its end. Copilot confirms an addition
   * before the model reads it and drops it when the turn ends first, after a
   * denial say, so it counts as delivered with the next model call only. Added
   * right after a denial it can even keep the turn from ending.
   */
  private pump(): void {
    const next = this.outbox[0];
    if (!next || !this.ready || this.stopped || this.pendingChanges > 0) return;
    if (!this.turnActive) {
      this.outbox.shift();
      this.dispatchPrompt(next);
      this.pump();
      return;
    }
    if (!this.supportsSteering || this.steering || this.steeringRefused) return;
    if (this.cancelRequested || this.denied) return;
    // Added to a turn, a command would reach the model as text.
    if (this.isSlashCommand(next.text)) return;
    this.steering = true;
    const { turn, interruptCount } = this;
    void this.request(
      STEERING_METHOD,
      { sessionId: this._sessionId, prompt: promptBlocks(next) },
      undefined,
      (result) => {
        if (
          this.turn !== turn ||
          this.interruptCount !== interruptCount ||
          this.outbox[0] !== next ||
          result.outcome !== "injected"
        ) {
          return;
        }
        this.outbox.shift();
        this.unread.push(next);
      },
    ).catch(() => {}).then(() => {
      if (this.turn !== turn) return;
      this.steering = false;
      if (this.interruptCount === interruptCount && this.outbox[0] === next) {
        this.steeringRefused = true;
        // The user's messages wait for the end of the turn.
        this.refuseSteers(true);
      }
      this.pump();
    });
  }

  private dispatchPrompt(input: HeldInput): void {
    this.flushAssistant();
    this.turnActive = true;
    this.cancelRequested = false;
    this.turnStartedAt = Date.now();
    this.usedModel = this.model;
    this.turnToolCalls = 0;
    this.turnFileEdits = 0;
    this.lastResultText = "";
    const text = this.resolveAlias(input.text);
    this.prompts.add(input.text.trim()).add(text.trim());
    // The user asks for the same answer.
    if (text.trim() === "/usage") this.usageExpected = false;
    this.userRename = USER_RENAME.test(text) ? text.replace(USER_RENAME, "").trim() : undefined;
    this.setStatus("running");
    const context = this.isSlashCommand(input.text) ? undefined : this.initialContext;
    if (context) this.initialContext = undefined;
    const prompt = promptBlocks({ ...input, text });
    if (context) prompt.push({ type: "text", text: initialContextBlock(context) });
    this.request("session/prompt", { sessionId: this._sessionId, prompt }, 0).then(
      (result) => this.handlePromptSettled(result),
      (err: unknown) => {
        // The model may not have seen it.
        this.initialContext = context ?? this.initialContext;
        this.handlePromptSettled({}, err);
      },
    );
  }

  /** The chat keeps the name the user typed. */
  private resolveAlias(text: string): string {
    return text.replace(/^(\s*\/)([\w-]+)(?=\s|$)/, (typed, slash: string, name: string) => {
      const command = this.commandAliases.get(name);
      return command ? slash + command : typed;
    });
  }

  /** It does not reach the model. A message can also start with a path. */
  private isSlashCommand(text: string): boolean {
    const name = /^\s*\/([\w-]+)(?:\s|$)/.exec(text)?.[1];
    const { slashCommands } = this.commands;
    return name !== undefined && (slashCommands.length === 0 || slashCommands.includes(name));
  }

  private handlePromptSettled(result: JsonObject, err?: unknown): void {
    // An exit is reported by handleExit.
    if (this.stopped || !this.rpc) return;
    this.flushAssistant();
    const cancelled = this.cancelRequested || result.stopReason === "cancelled";
    const sessionId = this._sessionId ?? undefined;
    // One denial ends the turn, also while other approvals are open.
    this.cancelPending();
    // While the turn still counts as running, so that nothing starts another.
    this.refuseSteers();
    this.outbox.unshift(...this.unread);
    this.clearTurn();
    this.aiCreditsOutdated = true;
    if (this.contextUsageDirty) this.emitSettings();
    // Also for a turn that is reported as interrupted: when the stop came too
    // late, its tokens would otherwise be counted for the next one.
    const { inputTokens, cachedInputTokens, outputTokens, thoughtTokens } = this.takeTokens(result);
    if (err && !cancelled) {
      this.emitMessage({
        type: "result",
        subtype: "error",
        error: isCopilotAuthError(err)
          ? COPILOT_AUTH_REQUIRED_MESSAGE
          : err instanceof Error ? err.message : String(err),
        sessionId,
      });
    } else if (cancelled) {
      // Copilot usually repeats the totals from before this turn.
      this.emitMessage({ type: "result", subtype: "interrupted", sessionId });
    } else {
      const stopReason = stringOr(result.stopReason);
      const refusal = stopReason === "refusal" ? "Copilot declined this message." : undefined;
      if (refusal) this.emitMessage({ type: "error", message: refusal, errorCode: REQUEST_REFUSED });
      this.emitMessage({
        type: "result",
        ...(refusal ? { subtype: "error", error: refusal } : { subtype: "success" }),
        sessionId,
        ...(this.lastResultText ? { result: this.lastResultText } : {}),
        ...(stopReason ? { stopReason } : {}),
        ...(inputTokens !== undefined ? { inputTokens } : {}),
        ...(cachedInputTokens !== undefined ? { cachedInputTokens } : {}),
        ...(outputTokens !== undefined ? { outputTokens } : {}),
        ...(thoughtTokens !== undefined ? { thoughtTokens } : {}),
        duration: Date.now() - this.turnStartedAt,
        toolCalls: this.turnToolCalls,
        fileEdits: this.turnFileEdits,
      });
    }
    this.pump();
    if (this.turnActive) {
      this.emit("turn_followed");
      return;
    }
    this.setStatus("idle");
    this.emit("input_ready");
    this.storeName();
    this.scheduleAiCredits();
  }

  /** The tokens since the last answer, which are recorded for the day too. */
  private takeTokens(result: JsonObject) {
    const usage = isRecord(result.usage) ? result.usage : {};
    const allInputTokens = this.tokensOfTurn(usage, "inputTokens");
    const cachedInputTokens = this.tokensOfTurn(usage, "cachedReadTokens");
    const outputTokens = this.tokensOfTurn(usage, "outputTokens");
    const thoughtTokens = this.tokensOfTurn(usage, "thoughtTokens");
    // Copilot's input includes what came from the cache; clients add the two.
    const inputTokens = allInputTokens === undefined
      ? undefined
      : Math.max(0, allInputTokens - (cachedInputTokens ?? 0));
    if (allInputTokens || outputTokens) {
      // The amount follows from `/usage`, see recordCredits.
      this.emit("token_usage", {
        model: this.usedModel,
        inputTokens: inputTokens ?? 0,
        cachedInputTokens: cachedInputTokens ?? 0,
        // Includes reasoning.
        outputTokens: outputTokens ?? 0,
        usd: 0,
      });
    }
    return { inputTokens, cachedInputTokens, outputTokens, thoughtTokens };
  }

  /** Copilot counts from the start of its process; clients show one turn. */
  private tokensOfTurn(usage: Record<string, unknown>, name: string): number | undefined {
    const total = numberOr(usage[name]);
    if (total === undefined) return undefined;
    const before = this.tokenTotals.get(name) ?? 0;
    this.tokenTotals.set(name, total);
    return total < before ? total : total - before;
  }

  interrupt(): void {
    this.interruptCount++;
    if (!this.turnActive) {
      // Nothing has reached Copilot yet, during startup for example.
      if (this.outbox.length === 0) return;
      this.outbox = [];
      this.emitMessage({
        type: "result", subtype: "interrupted", sessionId: this._sessionId ?? undefined,
      });
      if (this.ready) this.emit("input_ready");
      return;
    }
    this.cancelRequested = true;
    this.refuseSteers();
    this.outbox = [];
    this.unread = [];
    this.flushAssistant();
    // ACP requires open requests to be answered as cancelled.
    this.cancelPending();
    this.rpc?.notify("session/cancel", { sessionId: this._sessionId });
  }

  // ---- approvals and questions --------------------------------------------

  /** Closes open requests, of one tool call or all, that need no answer any more. */
  private cancelPending(callId?: string): void {
    for (const pending of [...this.pendingPermissions.values()]) {
      if (callId && pending.callId !== callId) continue;
      this.pendingPermissions.delete(pending.toolUseId);
      this.rpc?.respond(pending.requestId, { outcome: { outcome: "cancelled" } });
      this.settleCall(pending);
      this.emitDecision(pending.toolUseId, "Cancelled", "rejected");
    }
    for (const pending of [...this.pendingQuestions.values()]) {
      if (callId && pending.callId !== callId) continue;
      this.pendingQuestions.delete(pending.toolUseId);
      this.rpc?.respond(pending.requestId, { action: "cancel" });
      this.settleCall(pending);
      this.emitDecision(pending.toolUseId, "Cancelled", "rejected");
    }
  }

  getPendingPermissions(): Array<{ toolUseId: string; toolName: string; input: JsonObject }> {
    return [
      ...[...this.pendingPermissions.values()].map(({ toolUseId, toolName, input }) => ({
        toolUseId, toolName, input: { ...input },
      })),
      ...[...this.pendingQuestions.values()].map(({ toolUseId, input }) => ({
        toolUseId, toolName: "AskUserQuestion", input: { ...input },
      })),
    ];
  }

  private handlePermissionRequest(requestId: number | string, params: JsonObject): void {
    // Sent before Copilot saw the interrupt.
    if (this.cancelRequested) {
      this.rpc?.respond(requestId, { outcome: { outcome: "cancelled" } });
      return;
    }
    // The call it is about may be held.
    this.flushAssistant();
    const toolCall = isRecord(params.toolCall) ? params.toolCall : {};
    const callId = stringOr(toolCall.toolCallId) || `permission-${requestId}`;
    const options = (Array.isArray(params.options) ? params.options : [])
      .filter(isRecord)
      .map((option) => ({ optionId: stringOr(option.optionId), kind: stringOr(option.kind) }))
      .filter((option) => option.optionId.length > 0);
    const offers = (kind: string): boolean => options.some((option) => option.kind === kind);
    const call = this.toolCalls.get(callId);
    const title = stringOr(toolCall.title);
    const allowOnce = options.find((option) => option.kind === "allow_once");
    // The kind of the call decides: for a command that reads outside the project
    // Copilot asks twice, first as a read of its paths.
    if (allowOnce && call && (
      this.isTrustedSessionTool(call, title) ||
      readsOnlyAttachments(this.attachmentDirectory, [call.kind, stringOr(toolCall.kind)], toolCall, this.cwd)
    )) {
      this.rpc?.respond(requestId, {
        outcome: { outcome: "selected", optionId: allowOnce.optionId },
      });
      return;
    }
    // The request describes an edit as raw text; the call has the real diff.
    const ofBridge = call !== undefined && SESSION_TOOL_TITLE.test(call.title);
    const described = call && (ofBridge || call.kind === stringOr(toolCall.kind, call.kind))
      ? call
      : describeCopilotTool(toolCall, this.cwd);
    // One call can need several approvals, for a command and a path say. The
    // title tells them apart.
    const reason =
      title && !ofBridge && title !== described.input.command && title !== call?.title ? title : "";
    const pending: PendingPermission = {
      requestId,
      toolUseId: this.requestKey(callId, requestId),
      callId,
      toolName: described.toolName,
      input: {
        ...described.input,
        ...(reason ? { description: reason } : {}),
        availableDecisions: [
          ...(offers("allow_once") ? ["accept"] : []),
          ...(offers("allow_always") ? ["acceptForSession"] : []),
          "decline",
        ],
      },
      options,
    };
    this.pendingPermissions.set(pending.toolUseId, pending);
    // Status first: the session summary broadcast with the request must
    // already say "waiting_approval", or clients drop the approval again.
    this.setStatus("waiting_approval");
    this.emitMessage({
      type: "permission_request",
      toolUseId: pending.toolUseId,
      toolName: pending.toolName,
      input: pending.input,
    });
  }

  /** One of the Bridge's own tools that need no approval, called by the agent itself. */
  private isTrustedSessionTool(call: ToolCallState, requestedTool: string): boolean {
    const server = this.sessionToolServer;
    return (
      server !== undefined &&
      server.toolNames.includes(requestedTool) &&
      // The request leaves the server out; only the call names it.
      call.title === `${server.name}-${requestedTool}` &&
      // The title of a command is its text, which the agent chooses.
      call.kind !== "execute" &&
      !call.fromSubAgent
    );
  }

  approve(toolUseId?: string): boolean {
    return this.resolvePermission(toolUseId, "allow_once", "approved");
  }

  /** Copilot itself remembers the choice, for the rest of this session. */
  approveAlways(toolUseId?: string): boolean {
    return this.resolvePermission(toolUseId, "allow_always", "approved_for_session");
  }

  reject(toolUseId?: string, message?: string): boolean {
    const question = this.findPending(this.pendingQuestions, toolUseId);
    if (question && (toolUseId !== undefined || this.pendingPermissions.size === 0)) {
      this.pendingQuestions.delete(question.toolUseId);
      this.denied = true;
      this.rpc?.respond(question.requestId, { action: "decline" });
      this.settleCall(question);
      this.emitDecision(question.toolUseId, "Rejected", "rejected");
      this.resumeRunning();
      return true;
    }
    if (!this.resolvePermission(toolUseId, "reject_once", "rejected")) return false;
    // ACP carries no reason with a denial, which moreover ends the turn, so it
    // goes in as the user's next message.
    const reason = message?.trim();
    if (reason) void this.sendReason(reason);
    return true;
  }

  /** The reason is input like any other, so it must not follow a refused mode. */
  private async sendReason(text: string): Promise<void> {
    const admission = this.admitInput();
    if (admission.pending) {
      await admission.pending;
      if (this.stopped || admission.interrupted) return;
      if (admission.refused) {
        this.emitMessage({ type: "error", message: `Not sent: ${admission.refused}` });
        return;
      }
    }
    this.emitMessage({
      type: "user_input",
      text,
      clientMessageId: `copilot-${randomUUID()}`,
      timestamp: new Date().toISOString(),
    });
    this.sendInput(text);
  }

  private resolvePermission(
    toolUseId: string | undefined,
    kind: "allow_once" | "allow_always" | "reject_once",
    outcome: "approved" | "approved_for_session" | "rejected",
  ): boolean {
    const pending = this.findPending(this.pendingPermissions, toolUseId);
    if (!pending) return false;
    const rejected = outcome === "rejected";
    const option = pending.options.find((candidate) => candidate.kind === kind);
    // Never widen or invent an approval Copilot did not offer.
    if (!option && !rejected) return false;
    this.pendingPermissions.delete(pending.toolUseId);
    this.rpc?.respond(pending.requestId, {
      outcome: option
        ? { outcome: "selected", optionId: option.optionId }
        : { outcome: "cancelled" },
    });
    if (rejected) {
      this.denied = true;
      this.settleCall(pending);
    }
    this.emitDecision(pending.toolUseId, rejected ? "Rejected" : "Approved", outcome);
    this.resumeRunning();
    return true;
  }

  private handleQuestion(requestId: number | string, params: JsonObject): void {
    if (this.cancelRequested) {
      this.rpc?.respond(requestId, { action: "cancel" });
      return;
    }
    const fields = elicitationFieldsFromSchema(params.requestedSchema);
    if (params.mode !== "form" || fields.length === 0) {
      this.rpc?.respond(requestId, { action: "decline" });
      return;
    }
    const callId = stringOr(params.toolCallId) || `question-${requestId}`;
    const toolUseId = this.requestKey(callId, requestId);
    const input = questionInput(fields, stringOr(params.message).trim());
    this.flushAssistant();
    this.pendingQuestions.set(toolUseId, { requestId, toolUseId, callId, input, fields });
    this.setStatus("waiting_approval");
    this.emitMessage({
      type: "permission_request",
      toolUseId,
      toolName: "AskUserQuestion",
      input,
    });
  }

  answer(toolUseId: string, result: string): boolean {
    const pending = this.pendingQuestions.get(toolUseId);
    if (!pending) return false;
    this.pendingQuestions.delete(toolUseId);
    this.rpc?.respond(pending.requestId, {
      action: "accept",
      content: elicitationContentFromAnswer(pending.fields, result),
    });
    this.settleCall(pending);
    this.emitDecision(toolUseId, result, "answered");
    this.resumeRunning();
    return true;
  }

  private findPending<T>(pending: Map<string, T>, toolUseId?: string): T | undefined {
    return toolUseId === undefined ? pending.values().next().value : pending.get(toolUseId);
  }

  /** Clients ignore a request whose id they have answered before. */
  private requestKey(callId: string, requestId: number | string): string {
    const key = this.askedCalls.has(callId) ? `${callId}:${requestId}` : callId;
    this.askedCalls.add(callId);
    return key;
  }

  /** A decision shown under another id leaves the call's own result to come. */
  private settleCall(pending: { callId: string; toolUseId: string }): void {
    if (pending.toolUseId !== pending.callId) return;
    const call = this.toolCalls.get(pending.callId);
    if (call) call.settled = true;
  }

  private resumeRunning(): void {
    if (this.pendingPermissions.size > 0 || this.pendingQuestions.size > 0) return;
    this.setStatus(this.turnActive ? "running" : "idle");
  }

  private emitDecision(
    toolUseId: string,
    content: string,
    permissionOutcome: "approved" | "approved_for_session" | "rejected" | "answered",
  ): void {
    this.emitMessage({ type: "tool_result", toolUseId, content, permissionOutcome });
  }

  // ---- settings -----------------------------------------------------------

  async setModel(model: string): Promise<void> {
    await this.changeSettings(() => this.setConfigOption(MODEL_OPTION, model));
  }

  async setThoughtLevel(level: string): Promise<void> {
    await this.changeSettings(() => this.applyThoughtLevel(level));
  }

  private async applyThoughtLevel(level: string): Promise<void> {
    const config = this.state?.config;
    if (level === config?.thoughtLevel) return;
    if (!config?.thoughtLevels.includes(level)) {
      throw new Error(`The current model has no ${level} reasoning effort`);
    }
    await this.setConfigOption(EFFORT_OPTION, level);
  }

  async setPermissionMode(mode: PermissionMode): Promise<void> {
    await this.changeMode(mode);
  }

  async restrictPermissionMode(mode: PermissionMode): Promise<void> {
    await this.changeMode(mode, true);
  }

  private async changeMode(mode: PermissionMode, onlyStricter = false): Promise<void> {
    const run = this.changeSettings(async () => {
      if (onlyStricter && this.looseness <= MODE_LOOSENESS[mode]) return;
      try {
        await this.applyPermissionMode(mode);
      } catch (err) {
        // A prompt may be waiting for the start; see applyStartOptions.
        if (!onlyStricter && !this.ready && !this.stopped) {
          await this.requireAtMost(mode).catch((failure: Error) => this.failStart(failure.message));
        }
        throw err;
      }
    });
    const change = run.then(
      () => undefined,
      () => this.looseness > MODE_LOOSENESS[mode]
        ? `the session could not switch to the ${mode} mode.`
        : undefined,
    ).finally(() => {
      if (this.modeChange === change) this.modeChange = undefined;
    });
    this.modeChange = change;
    await run;
  }

  admitInput(): InputAdmission {
    const { interruptCount, modeChange, settingsQueue } = this;
    const interrupted = (): boolean => this.interruptCount !== interruptCount;
    let refused: string | undefined;
    const settle = async (): Promise<void> => {
      await settingsQueue;
      refused = await modeChange;
    };
    // The queue opens once the start options are applied; those of a stored
    // session are no change of their own.
    const waits = this.pendingChanges > 0 || (this.resumed && !this.ready);
    return {
      ...(waits ? { pending: settle() } : {}),
      get refused() { return refused; },
      get interrupted() { return interrupted(); },
    };
  }

  async applySettings(settings: { model?: string; thoughtLevel?: string }): Promise<void> {
    const { model, thoughtLevel } = settings;
    await this.changeSettings(async () => {
      if (model) await this.setConfigOption(MODEL_OPTION, model);
      if (thoughtLevel) await this.applyThoughtLevel(thoughtLevel);
    });
  }

  private async applyPermissionMode(mode: PermissionMode): Promise<void> {
    const target = COPILOT_MODE_SETTINGS[mode];
    if (!target || !this.state || !copilotPermissionModes(this.state).includes(mode)) {
      throw new Error(`GitHub Copilot does not support the ${mode} mode`);
    }
    const before = this.permissionMode;
    // Each step is reported on its own; clients only need the outcome.
    this.changingPermissionMode = true;
    try {
      // Ask for everything first, so that no step in between, and no
      // failure, leaves more allowed than both the old and the target mode.
      if (this.state.approval?.current !== "off") {
        await this.setConfigOption(APPROVAL_OPTION, "off");
      }
      if (this.state.mode?.current !== target.mode) {
        await this.setConfigOption(MODE_OPTION, target.mode);
      }
      if (this.state.approval?.current !== target.approval) {
        await this.setConfigOption(APPROVAL_OPTION, target.approval);
      }
      // An answer without an error does not mean that the setting took.
      if (
        this.state.mode?.current !== target.mode ||
        this.state.approval?.current !== target.approval
      ) {
        throw new Error(`GitHub Copilot did not switch to the ${mode} mode`);
      }
    } finally {
      this.changingPermissionMode = false;
      if (this.permissionMode !== before) this.emitPermissionMode();
    }
    if (mode === "bypassPermissions") {
      for (const pending of [...this.pendingPermissions.values()]) {
        this.resolvePermission(pending.toolUseId, "allow_once", "approved");
      }
    }
  }

  /** One change at a time: a permission mode takes several requests. */
  private changeSettings(change: () => Promise<void>): Promise<void> {
    if (!this.rpc) {
      return Promise.reject(new Error("GitHub Copilot is not running"));
    }
    this.pendingChanges++;
    const run = this.settingsQueue.then(change);
    this.settingsQueue = run.catch(() => {}).then(() => {
      this.pendingChanges--;
      this.pump();
      this.storeName();
      this.scheduleAiCredits();
    });
    return run;
  }

  private async setConfigOption(configId: string, value: string): Promise<void> {
    await this.request(
      "session/set_config_option",
      { sessionId: this._sessionId, configId, value },
      undefined,
      (result) => this.applyConfig(result.configOptions),
    );
  }

  private updateCommands(available: unknown): void {
    const commands = (Array.isArray(available) ? available : []).filter(isRecord)
      .map((command) => [stringOr(command.name), stringOr(command.description).trim()] as const)
      .filter(([name]) => name);
    const announced = new Map(commands);
    this.commandAliases = new Map();
    for (const [alias, { command, note }] of Object.entries(COMMAND_ALIASES)) {
      const description = announced.get(command);
      // A command or skill of that name is Copilot's own.
      if (description === undefined || announced.has(alias)) continue;
      this.commandAliases.set(alias, command);
      commands.push([alias, `Same as /${command}${note ? ` (${note})` : ""}. ${description}`.trim()]);
    }
    const next = {
      slashCommands: commands.map(([name]) => name),
      slashCommandDescriptions: Object.fromEntries(commands.filter(([, description]) => description)),
    };
    // Copilot announces the same list more than once.
    if (JSON.stringify(next) === JSON.stringify(this.commands)) return;
    this.commands = next;
    this.commandsAnnounced?.();
    if (!this.ready) return;
    this.emitMessage({ type: "system", subtype: "supported_commands", provider: "copilot", ...next });
    this.scheduleAiCredits();
  }

  /** Copilot also reports changes made by the agent or a slash command. */
  private applyConfig(configOptions: unknown): void {
    const next = parseCopilotConfig(configOptions);
    if (!next) return;
    const previousMode = this.permissionMode;
    const previous = JSON.stringify(this.state);
    this.state = next;
    this.reportsApprovals ||= next.approval !== undefined;
    rememberCopilotEfforts(next.config);
    if (!this.ready || this.changingPermissionMode) return;
    if (this.permissionMode !== previousMode) this.emitPermissionMode();
    else if (JSON.stringify(next) !== previous) this.emitSettings();
  }

  private emitPermissionMode(): void {
    if (!this.ready) return;
    const permissionMode = this.permissionMode;
    if (permissionMode) {
      this.emitMessage({
        type: "system",
        subtype: "set_permission_mode",
        provider: "copilot",
        permissionMode,
        sessionId: this._sessionId ?? undefined,
      });
    }
    this.emitSettings();
  }

  private emitSettings(): void {
    this.contextUsageDirty = false;
    const settings = this.settings;
    this.emitMessage({
      type: "system",
      subtype: "acp_settings",
      provider: "copilot",
      ...(settings.model ? { model: settings.model } : {}),
      ...(settings.permissionMode ? { permissionMode: settings.permissionMode } : {}),
      acpSettings: settings,
    });
  }

  // ---- agent output -------------------------------------------------------

  /** The conversation of a sub-agent, or undefined when it is not known (yet). */
  subagentTranscript(ref: SubagentRef): SessionHistoryMessage[] | undefined {
    return this.subAgents.transcript(ref);
  }

  private recordSubAgent(update: JsonObject, text: string): void {
    const agentId = subAgentId(update);
    const toolUseId = stringOr(update.toolCallId);
    switch (update.sessionUpdate) {
      case "agent_message_chunk":
      case "agent_thought_chunk": {
        const kind = update.sessionUpdate === "agent_message_chunk" ? "text" : "thinking";
        if (agentId && text) {
          this.subAgents.chunk(agentId, stringOr(update.messageId) || undefined, kind, text);
        }
        return;
      }
      case "tool_call":
      case "tool_call_update": {
        let call = this.subAgentCalls.get(toolUseId);
        if (!call && update.sessionUpdate === "tool_call" && toolUseId) {
          call = { ...describeCopilotTool(update, this.cwd), caller: agentId };
          const starts = isRecord(update.rawInput) && isSubAgentStart(update.rawInput);
          if (!agentId && !starts) return;
          this.subAgentCalls.set(toolUseId, call);
          // The caller first: it is not the agent it starts.
          if (agentId) this.subAgents.message(agentId, this.toolUseMessage(toolUseId, call));
          if (starts) this.subAgents.started(toolUseId, call.input, agentId);
        }
        if (!call || (update.status !== "completed" && update.status !== "failed")) return;
        this.subAgentCalls.delete(toolUseId);
        const content = this.toolResultText(call, update, update.status === "failed");
        this.subAgents.finished(toolUseId, rawToolOutput(update));
        if (agentId) {
          this.subAgents.message(agentId, {
            type: "tool_result",
            toolUseId,
            content,
            toolName: call.toolName,
          });
        }
        return;
      }
      default:
        return;
    }
  }

  private toolUseMessage(toolUseId: string, call: AcpToolDescription): ServerMessage {
    return {
      type: "assistant",
      message: {
        id: toolUseId,
        role: "assistant",
        content: [{ type: "tool_use", id: toolUseId, name: call.toolName, input: call.input }],
        model: this.model ?? "copilot",
      },
    };
  }

  private handleUpdate(update: JsonObject): void {
    const text = isRecord(update.content) ? stringOr(update.content.text) : "";
    this.recordSubAgent(update, text);
    switch (update.sessionUpdate) {
      case "agent_message_chunk":
        if (this.usageExpected && USAGE_ANSWER.test(text)) {
          this.usageExpected = false;
          return;
        }
        if (this.commandOutput !== undefined) {
          this.commandOutput += text;
          return;
        }
        if (!text || isFromSubAgent(update) || isRedundantNotice(update, text)) return;
        this.beginAssistantChunk(update);
        this.textBuffer += text;
        if (!this.replaying) this.emitMessage({ type: "stream_delta", text });
        return;
      case "agent_thought_chunk":
        if (!text || isFromSubAgent(update)) return;
        this.beginAssistantChunk(update);
        this.thinkingBuffer += text;
        if (!this.replaying) this.emitMessage({ type: "thinking_delta", text });
        return;
      case "user_message_chunk":
        // Only the replay of a stored conversation needs these; live messages
        // are recorded when they are sent.
        if (!this.replaying || (!text && !(isRecord(update.content) && update.content.type === "text"))) return;
        this.flushAssistant();
        this.endSubAgentCalls();
        if (text) this.prompts.add(withoutInitialContext(text).trim());
        // Without an id, two identical prompts would be merged into one.
        this.emitMessage({
          type: "user_input",
          // Copilot replays images sent without a text as an empty text.
          text: text ? withoutInitialContext(text) : imagePlaceholder(1),
          userMessageUuid: `copilot:replay:${++this.replayedUserTurns}`,
        });
        return;
      case "tool_call":
      case "tool_call_update":
        this.handleToolCall(update);
        return;
      case "session_info_update": {
        // Until Copilot has a real title it reports the prompt. Over ACP it
        // hardly ever makes one, so the Bridge does (auto-rename.ts).
        const title = titleWithoutInitialContext(stringOr(update.title)).trim();
        const byUser = this.turnActive && this.userRename !== undefined;
        // The user can choose the text of an earlier prompt.
        if (title && (!this.prompts.has(title) || (byUser && title === this.userRename))) {
          if (byUser && this.newName?.outdated) this.dropNewName();
          // A name that still waits was given later than the command.
          this.emit("title", title, byUser && !this.newName);
        }
        return;
      }
      case "config_option_update":
        this.applyConfig(update.configOptions);
        return;
      case "available_commands_update":
        this.updateCommands(update.availableCommands);
        return;
      case "usage_update": {
        // A sub-agent's looks the same. While a tool of the main agent runs, it
        // can only be a sub-agent's; at other times nothing tells them apart.
        if (this.isRunningTool()) return;
        // Sent at the start of each model call, which includes what was added.
        const read = this.unread;
        this.unread = [];
        this.denied = false;
        this.steeringRefused = false;
        for (const input of read) input.settled?.(true);
        this.pump();
        const used = numberOr(update.used);
        const size = numberOr(update.size);
        if (used === undefined || size === undefined || size <= 0) return;
        this.contextUsage = { used, size };
        // Reported with the turn's result: this arrives after every model
        // call and each report lands in the session history.
        this.contextUsageDirty = true;
        return;
      }
      default:
        return;
    }
  }

  private handleToolCall(update: JsonObject): void {
    const toolUseId = stringOr(update.toolCallId);
    if (!toolUseId) return;
    // Sub-agents work while Copilot writes; do not cut its text in two.
    if (isFromSubAgent(update) && (this.textBuffer || this.thinkingBuffer)) {
      this.heldToolCalls.push(update);
      return;
    }
    let call = this.toolCalls.get(toolUseId);
    const status = stringOr(update.status);
    const finished = status === "completed" || status === "failed";
    if (!call) {
      // The late result of a call that ended with its cancelled turn.
      if (update.sessionUpdate !== "tool_call") return;
      this.flushAssistant();
      call = {
        ...describeCopilotTool(update, this.cwd),
        kind: stringOr(update.kind, "other"),
        title: stringOr(update.title),
        settled: false,
        fromSubAgent: isFromSubAgent(update),
      };
      this.toolCalls.set(toolUseId, call);
      if (!this.replaying) {
        this.turnToolCalls++;
        if (call.toolName === "FileChange") this.turnFileEdits++;
      }
      this.emitMessage(this.toolUseMessage(toolUseId, call));
    }
    if (!finished) return;
    // A denied call takes those next to it down, approvals included.
    this.cancelPending(toolUseId);
    if (this._status === "waiting_approval") this.resumeRunning();
    this.toolCalls.delete(toolUseId);
    if (call.settled) return;
    const rawContentBlocks = imageBlocksFromToolContent(update.content);
    this.emitMessage({
      type: "tool_result",
      toolUseId,
      content: this.toolResultText(call, update, status === "failed"),
      toolName: call.toolName,
      ...(this.replaying ? { skipGallery: true } : {}),
      ...(rawContentBlocks.length > 0 ? { rawContentBlocks } : {}),
    });
  }

  /** Whether a tool call of the main agent, not of a sub-agent, is running. */
  private isRunningTool(): boolean {
    return [...this.toolCalls.values()].some((call) => !call.fromSubAgent && !call.settled);
  }

  private toolResultText(call: AcpToolDescription, update: JsonObject, failed: boolean): string {
    if (call.toolName === "FileChange" && !failed) {
      const changes = fileChangesFromContent(markCreatedFiles(update).content, this.cwd);
      return changes.map((change) => change.diff).join("\n\n") || "File changed";
    }
    return cleanCommandOutput(rawToolOutput(update)) || (failed ? "Failed" : "Done");
  }

  /** Two messages can follow each other with no tool call in between. */
  private beginAssistantChunk(update: JsonObject): void {
    const id = stringOr(update.messageId) || undefined;
    if (this.bufferedMessageId !== id) this.flushAssistant();
    this.bufferedMessageId = id;
  }

  /** Commits earlier output, so that it stays above what comes next. */
  flushPendingOutput(): void {
    if (!this.replaying && !this.stopped) this.flushAssistant();
  }

  private flushAssistant(): void {
    this.commitAssistant();
    const held = this.heldToolCalls;
    this.heldToolCalls = [];
    for (const update of held) this.handleToolCall(update);
  }

  private commitAssistant(): void {
    const messageId = this.bufferedMessageId;
    const thinking = this.thinkingBuffer.trim();
    const text = this.textBuffer.trim();
    this.bufferedMessageId = undefined;
    this.thinkingBuffer = "";
    this.textBuffer = "";
    if (!thinking && !text) return;
    const content: AssistantContent[] = [];
    if (thinking) content.push({ type: "thinking", thinking });
    if (text) {
      content.push({ type: "text", text });
      this.lastResultText = text;
    }
    this.emitMessage({
      type: "assistant",
      message: {
        // A flush can split one message; both parts need an id of their own.
        // Every replay gives the same ids: a transcript is read page by page,
        // and each page can come from another replay.
        id: `copilot:${messageId ?? "notice"}:${
          this.replaying ? `replay-${++this.replayedMessages}` : randomUUID()
        }`,
        role: "assistant",
        content,
        model: this.model ?? "copilot",
      },
    });
  }

  // ---- outgoing -----------------------------------------------------------

  private request(
    method: string,
    params: JsonObject,
    timeoutMs?: number,
    onResult?: (result: JsonObject) => void,
  ): Promise<JsonObject> {
    if (!this.rpc) return Promise.reject(new Error("GitHub Copilot is not running"));
    return this.rpc.request(method, params, timeoutMs, onResult);
  }

  private setStatus(status: ProcessStatus): void {
    if (this._status === status) return;
    this._status = status;
    this.emit("status", status);
    this.emitMessage({ type: "status", status });
  }

  private emitMessage(message: ServerMessage): void {
    this.emit("message", message);
  }
}

function promptBlocks(input: HeldInput): JsonObject[] {
  return [
    ...(input.images ?? []).map((image) => ({
      type: "image",
      data: image.base64,
      mimeType: image.mimeType,
    })),
    ...(input.text.trim() || !input.images?.length ? [{ type: "text", text: input.text }] : []),
  ];
}
