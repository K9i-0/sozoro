import {
  chmodSync,
  mkdirSync,
  mkdtempSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { AcpStartOptions } from "./acp-provider.js";
import { applyAcpSettings } from "./acp-provider-registry.js";
import { AcpTransport } from "./acp-transport.js";
import { copilotBin, copilotEnv, isCopilotCliAvailable } from "./copilot-cli.js";
import { copilotPermissionMode, copilotPermissionModes, parseCopilotConfig } from "./copilot-config.js";
import { copilotNamingOptions } from "./copilot-assist.js";
import { CopilotProcess } from "./copilot-process.js";
import {
  CopilotCache,
  copilotRecentSessions,
  fetchCopilotCatalog,
  listCopilotSessions,
  readCopilotTranscript,
  renameCopilotSession,
} from "./copilot-sessions.js";

type Json = Record<string, any>;

const MODE = "https://agentclientprotocol.com/protocol/session-modes#";

/**
 * Stands in for `copilot --acp` (1.0.129): keeps the config options of one
 * session and answers like the CLI does. Tests drive the turns themselves.
 */
class FakeCopilot extends AcpTransport {
  readonly written: Json[] = [];
  args: readonly string[] = [];
  cwd: string | undefined;
  stopped = false;
  mode = "agent";
  approval = "off";
  model = "sonnet";
  effort = "medium";
  /** Levels per model; Copilot has no effort option for one without any. */
  efforts: Record<string, string[]> = { sonnet: ["low", "medium", "high"], haiku: [], gpt: ["none", "low"] };
  /** Methods that fail, with the error they fail with. */
  failures: Record<string, Json> = {};
  steering: Json | undefined = { outcome: "injected" };
  /** Answers for the next steering requests, before `steering`. */
  steeringAnswers: Json[] = [];
  sessionCapabilities: Json = { list: {}, close: {} };
  loadSession = true;
  /** Options that are acknowledged without changing. */
  stuck: string[] = [];
  /** What session/load replays. */
  replay: Json[] = [];
  sessions: Json[][] = [[]];
  /** Set to false to answer requests from the test. */
  answering = true;
  /** Slash commands announced once a session is open. */
  commands: string[] = [];
  /** The cost in the answer to `/usage`. */
  credits = "0 AI Credits";
  /** The token totals every answer repeats, also that to `/usage`. */
  totals: Json | undefined;
  /** Folders `/add-dir` can open. */
  folders: string[] = [];

  start(cwd: string): void {
    this.cwd = cwd;
  }

  stop(): void {
    this.stopped = true;
  }

  write(message: Json): void {
    this.written.push(message);
    if (message.id === undefined || !message.method || !this.answering) return;
    const failure = this.failures[message.method];
    const result = failure ? undefined : this.answer(message.method, message.params);
    if (!failure && !result) return;
    setImmediate(() =>
      this.emit("message", {
        jsonrpc: "2.0", id: message.id, ...(failure ? { error: failure } : { result }),
      }),
    );
  }

  private answer(method: string, params: Json): Json | undefined {
    switch (method) {
      case "initialize":
        return {
          agentInfo: { name: "Copilot", version: "1.0.129" },
          agentCapabilities: {
            loadSession: this.loadSession, promptCapabilities: { image: true, audio: false },
            sessionCapabilities: this.sessionCapabilities,
          },
          _meta: { steering: { supported: this.steering !== undefined } },
        };
      case "session/prompt":
        return this.runCommand(params.prompt.at(-1).text);
      case "session/new":
        this.announceCommands();
        return { sessionId: "s1", configOptions: this.configOptions() };
      case "session/load":
        for (const update of this.replay) this.update(update);
        this.announceCommands();
        return { configOptions: this.configOptions() };
      case "session/list": {
        const page = Number(params.cursor ?? 0);
        return {
          sessions: this.sessions[page],
          ...(this.sessions[page + 1] ? { nextCursor: String(page + 1) } : {}),
        };
      }
      case "session/set_config_option":
        if (!this.stuck.includes(params.configId)) this.setOption(params.configId, params.value);
        return { configOptions: this.configOptions() };
      case "_session/steering":
        return this.steeringAnswers.shift() ?? this.steering;
      case "session/close":
        return {};
      default:
        return undefined;
    }
  }

  private announceCommands(): void {
    if (this.commands.length === 0) return;
    // After the answer that opens the session.
    setTimeout(() => this.update({
      sessionUpdate: "available_commands_update",
      availableCommands: this.commands.map((name) => ({ name, description: name })),
    }), 2);
  }

  /** Copilot answers a slash command itself, as if the agent had said it. */
  private runCommand(text: string): Json | undefined {
    const name = this.commands.includes("rename") && /^\/rename (.+)$/s.exec(text)?.[1];
    if (name) {
      this.update({ sessionUpdate: "session_info_update", title: name });
      this.say(/^[^"\p{Cc}]{1,100}$/u.test(name) ? `Session renamed to: ${name}` : "Error: Invalid session name");
      return { stopReason: "end_turn" };
    }
    if (text === "/usage" && this.commands.includes("usage")) {
      this.say(`Session Usage\n\nChanges:   +0 -0\nRequests:  ${this.credits} (5s)\nTokens:    input 16.5k, output 5`);
      return { stopReason: "end_turn", usage: this.totals };
    }
    const folder = /^\/add-dir "(.*)"$/.exec(text)?.[1];
    if (folder === undefined) return undefined;
    this.say(this.folders.includes(folder)
      ? `Added directory to allowed list: ${folder}`
      : `Failed to run /add-dir: Error: Failed to add directory: Directory does not exist or cannot be accessed: ${folder}`);
    return { stopReason: "end_turn" };
  }

  private setOption(id: string, value: string): void {
    if (id === "model") {
      this.model = value;
      this.effort = this.efforts[value].at(-1) ?? "";
    } else if (id === "reasoning_effort") this.effort = value;
    else if (id === "allow_all") this.approval = value;
    else if (id === "mode") {
      this.mode = value.slice(MODE.length);
      if (this.mode === "autopilot") this.approval = "on";
      if (this.mode === "agent") this.approval = "off";
    }
  }

  configOptions(): Json[] {
    const select = (id: string, category: string, currentValue: string, values: string[]): Json => ({
      id, category, type: "select", name: id, currentValue,
      options: values.map((value) => ({ value, name: value })),
    });
    const levels = this.efforts[this.model];
    return [
      select("mode", "mode", MODE + this.mode, ["agent", "plan", "autopilot"].map((mode) => MODE + mode)),
      select("model", "model", this.model, Object.keys(this.efforts)),
      ...(levels.length ? [select("reasoning_effort", "thought_level", this.effort, levels)] : []),
      select("allow_all", "permissions", this.approval, ["off", "auto", "on"]),
    ];
  }

  // ---- driven by the test ---------------------------------------------------

  update(update: Json): void {
    this.emit("message", { jsonrpc: "2.0", method: "session/update", params: { sessionId: "s1", update } });
  }

  say(text: string, messageId?: string): void {
    this.update({ sessionUpdate: "agent_message_chunk", content: { type: "text", text }, ...(messageId ? { messageId } : {}) });
  }

  /** Copilot reports the usage whenever it calls the model. */
  modelCall(used = 100): void {
    this.update({ sessionUpdate: "usage_update", used, size: 1000 });
  }

  ask(id: number, method: string, params: Json): void {
    this.emit("message", { jsonrpc: "2.0", id, method, params: { sessionId: "s1", ...params } });
  }

  askPermission(id: number, toolCall: Json, kinds = ["allow_once", "allow_always", "reject_once"]): void {
    this.ask(id, "session/request_permission", {
      toolCall, options: kinds.map((kind) => ({ optionId: `opt-${kind}`, kind, name: kind })),
    });
  }

  endTurn(result: Json = { stopReason: "end_turn" }): void {
    const prompt = this.sent("session/prompt").at(-1)!;
    this.emit("message", { jsonrpc: "2.0", id: prompt.id, result });
  }

  sent(method: string): Json[] {
    return this.written.filter((message) => message.method === method);
  }

  prompts(): string[] {
    return this.sent("session/prompt").map((message) => message.params.prompt.at(-1).text);
  }

  response(id: number): Json | undefined {
    return this.written.find((message) => message.id === id && !message.method)?.result;
  }
}

const flush = async () => {
  await new Promise((resolve) => setTimeout(resolve, 5));
  // On a busy machine every timer is due at once: let what they started finish.
  for (let i = 0; i < 5; i++) await new Promise((resolve) => setImmediate(resolve));
};

function create(agent = new FakeCopilot(), onlySessionTools?: boolean) {
  const proc = new CopilotProcess({
    createTransport: (args) => { agent.args = args; return agent; }, onlySessionTools,
  });
  const messages: Json[] = [];
  proc.on("message", (message) => messages.push(message));
  const of = (type: string) => messages.filter((message) => message.type === type);
  return { agent, proc, messages, of };
}

async function started(options?: AcpStartOptions, agent?: FakeCopilot) {
  const created = create(agent);
  created.proc.start(tmpdir(), options);
  await created.proc.waitUntilReady();
  return created;
}

const touch = (id = "t1", command = "touch a") => ({
  sessionUpdate: "tool_call", toolCallId: id, kind: "execute", status: "pending",
  title: command, rawInput: { command, description: "Create a file" },
});

async function askingToRun(agent?: FakeCopilot) {
  const session = await started(undefined, agent);
  session.proc.sendInput("run it");
  session.agent.modelCall();
  session.agent.update(touch());
  session.agent.askPermission(90, { toolCallId: "t1", kind: "execute", title: "touch a", rawInput: { command: "touch a" } });
  return session;
}

describe("detection", () => {
  it("takes the executable from the Bridge environment only", () => {
    expect(copilotBin({})).toBe("copilot");
    expect(copilotBin({ SOZORO_COPILOT_BIN: " /opt/copilot " })).toBe("/opt/copilot");
  });

  it.skipIf(process.platform === "win32")("ignores a copilot that does not speak ACP", async () => {
    const dir = mkdtempSync(join(tmpdir(), "sozoro-copilot-"));
    const script = (name: string, help: string) => {
      const path = join(dir, name);
      writeFileSync(path, `#!/bin/sh\necho '${help}'\n`);
      chmodSync(path, 0o755);
      return path;
    };
    try {
      expect(await isCopilotCliAvailable(script("github", "  --acp   Start as an ACP server"))).toBe(true);
      expect(await isCopilotCliAvailable(script("aws", "Launch and manage applications on AWS"))).toBe(false);
      expect(await isCopilotCliAvailable(join(dir, "missing"))).toBe(false);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("environment", () => {
  it("keeps the account of the Bridge and never disables the approvals", () => {
    const bridge = { PATH: "/bridge", GH_TOKEN: "bridge", COPILOT_ALLOW_ALL: "1" };
    const session = { PATH: "/project", GH_TOKEN: "project", GITHUB_TOKEN: "project", GH_HOST: "x", COPILOT_ALLOW_ALL: "true", COPILOT_HOME: "/h" };
    expect(copilotEnv(session, bridge)).toEqual({ PATH: "/project", GH_TOKEN: "bridge", COPILOT_HOME: "/h" });
    expect(copilotEnv(bridge, bridge)).toEqual({ PATH: "/bridge", GH_TOKEN: "bridge" });
    expect(session.COPILOT_ALLOW_ALL).toBe("true");
  });
});

describe("permission modes", () => {
  const read = (mode: string, approval: string) => {
    const agent = new FakeCopilot();
    agent.mode = mode;
    agent.approval = approval;
    return copilotPermissionMode(parseCopilotConfig(agent.configOptions())!);
  };

  it("never shows a session that asks for nothing as one that asks", () => {
    expect(read("agent", "off")).toBe("default");
    expect(read("agent", "auto")).toBe("auto");
    expect(read("agent", "on")).toBe("bypassPermissions");
    expect(read("plan", "off")).toBe("plan");
    expect(read("plan", "auto")).toBe("auto");
    expect(read("plan", "on")).toBe("bypassPermissions");
    expect(read("autopilot", "on")).toBe("bypassPermissions");
    expect(read("something-new", "off")).toBeUndefined();
  });

  it("offers only what the CLI lists", () => {
    const options = new FakeCopilot().configOptions();
    expect(copilotPermissionModes(parseCopilotConfig(options)!)).toEqual(["default", "plan", "auto", "bypassPermissions"]);
    options.find((option) => option.id === "allow_all")!.options.pop();
    expect(copilotPermissionModes(parseCopilotConfig(options)!)).toEqual(["default", "plan", "auto"]);
    expect(copilotPermissionModes(parseCopilotConfig(options.filter((option) => option.id !== "allow_all"))!)).toEqual([]);
  });

  it("asks for everything before it changes the mode, and reports the outcome once", async () => {
    const { agent, proc, of } = await started({ permissionMode: "bypassPermissions" });
    expect(of("system")[0]).toMatchObject({ subtype: "init", permissionMode: "bypassPermissions" });
    agent.written.length = 0;
    await proc.setPermissionMode("plan");
    expect(agent.sent("session/set_config_option").map(({ params }) => [params.configId, params.value.split("#").pop()]))
      .toEqual([["allow_all", "off"], ["mode", "plan"]]);
    expect(of("system").filter((message) => message.subtype === "set_permission_mode"))
      .toEqual([expect.objectContaining({ permissionMode: "plan" })]);
  });

  it("stays strict when a step fails, and refuses modes Copilot does not have", async () => {
    const { agent, proc } = await started({ permissionMode: "bypassPermissions" });
    await expect(proc.setPermissionMode("acceptEdits")).rejects.toThrow("acceptEdits");
    expect(proc.permissionMode).toBe("bypassPermissions");
    const write = agent.write.bind(agent);
    agent.write = (message) => {
      if (message.params?.configId === "mode") agent.failures["session/set_config_option"] = { code: -32603, message: "no" };
      write(message);
    };
    await expect(proc.setPermissionMode("plan")).rejects.toThrow("no");
    expect(proc.permissionMode).toBe("default");
  });

  it("says so when it cannot start in the requested mode", async () => {
    const { of, proc } = await started({ permissionMode: "acceptEdits" });
    expect(of("error")).toEqual([expect.objectContaining({ errorCode: "set_permission_mode_rejected" })]);
    expect(proc.permissionMode).toBe("default");
  });

  it("asks again when a stored session cannot get the requested mode", async () => {
    const agent = new FakeCopilot();
    agent.approval = "on";
    const { proc, of } = create(agent);
    proc.start(tmpdir(), { sessionId: "stored", permissionMode: "acceptEdits" });
    proc.sendInput("waiting");
    await proc.waitUntilReady();
    expect(proc.permissionMode).toBe("default");
    expect(of("system")[0]).toMatchObject({ subtype: "init", permissionMode: "default" });
    expect(of("error")).toHaveLength(1);
    const methods = agent.written.map((message) => message.method);
    expect(methods.indexOf("session/prompt")).toBeGreaterThan(methods.lastIndexOf("session/set_config_option"));
  });

  it("does not start when Copilot keeps the approvals off", async () => {
    const agent = new FakeCopilot();
    agent.approval = "on";
    agent.failures["session/set_config_option"] = { code: -32603, message: "refused" };
    const { proc } = create(agent);
    proc.start(tmpdir(), { sessionId: "stored", permissionMode: "default" });
    proc.sendInput("waiting");
    await expect(proc.waitUntilReady()).rejects.toThrow("refused");
    expect(agent.prompts()).toEqual([]);
    expect(proc.isRunning).toBe(false);
  });

  it("does not resume for a requested mode when the approvals are unknown", async () => {
    const agent = new FakeCopilot();
    agent.configOptions = () => [];
    const { proc } = create(agent);
    proc.start(tmpdir(), { sessionId: "stored", permissionMode: "default" });
    proc.sendInput("waiting");
    await expect(proc.waitUntilReady()).rejects.toThrow("default mode");
    expect(agent.prompts()).toEqual([]);
  });

  it("does not run a waiting prompt when a mode chosen during startup is refused", async () => {
    const agent = new FakeCopilot();
    agent.approval = "on";
    agent.failures["session/set_config_option"] = { code: -32603, message: "refused" };
    const { proc } = create(agent);
    proc.start(tmpdir(), { sessionId: "stored" });
    proc.sendInput("waiting");
    const change = expect(proc.setPermissionMode("default")).rejects.toThrow("refused");
    await expect(proc.waitUntilReady()).rejects.toThrow("refused");
    await change;
    expect(agent.prompts()).toEqual([]);
  });

  it("reports a CLI that exits during startup once", async () => {
    const { proc, agent, of } = create();
    const write = agent.write.bind(agent);
    agent.write = (message) => {
      if (message.method === "session/set_config_option") setImmediate(() => agent.emit("exit", 1));
      else write(message);
    };
    proc.start(tmpdir(), { permissionMode: "plan" });
    await expect(proc.waitUntilReady()).rejects.toThrow("exited");
    await flush();
    expect(of("error")).toHaveLength(1);
  });

  it("does not trust an answer that leaves the approvals off", async () => {
    const agent = new FakeCopilot();
    agent.approval = "on";
    agent.stuck = ["allow_all"];
    const { proc } = create(agent);
    proc.start(tmpdir(), { sessionId: "stored", permissionMode: "default" });
    proc.sendInput("waiting");
    await expect(proc.waitUntilReady()).rejects.toThrow("default mode");
    expect(agent.prompts()).toEqual([]);
  });

  it("turns assisted approvals off in a stored plan session", async () => {
    const agent = new FakeCopilot();
    agent.mode = "plan";
    agent.approval = "auto";
    const { proc } = await started({ sessionId: "stored", permissionMode: "plan" }, agent);
    expect(agent.approval).toBe("off");
    expect(proc.permissionMode).toBe("plan");
  });

  it("sends an image without a text", async () => {
    const { agent, proc } = await started({});
    proc.sendInput("", [{ base64: "aW1hZ2U=", mimeType: "image/png" }]);
    await flush();
    expect(agent.sent("session/prompt").at(-1)!.params.prompt)
      .toEqual([{ type: "image", data: "aW1hZ2U=", mimeType: "image/png" }]);
  });

  it("applies a mode before the message sent after it", async () => {
    const { agent, proc } = await started({ permissionMode: "bypassPermissions" });
    const approvals: string[] = [];
    const write = agent.write.bind(agent);
    agent.write = (message) => {
      if (/prompt|steering/.test(message.method)) approvals.push(agent.approval);
      write(message);
    };
    const change = proc.setPermissionMode("default");
    proc.sendInput("first");
    expect(agent.prompts()).toEqual([]);
    await change;
    await flush();
    expect(agent.prompts()).toEqual(["first"]);
    const again = proc.setPermissionMode("plan");
    proc.sendInput("during the turn");
    await again;
    await flush();
    expect(approvals).toEqual(["off", "off"]);
    expect(agent.mode).toBe("plan");
  });

  /** What input sent during a refused change to `mode` is told. */
  const refusedChange = async (proc: CopilotProcess, mode: "default" | "plan") => {
    const change = expect(proc.setPermissionMode(mode)).rejects.toThrow();
    const admission = proc.admitInput();
    await admission.pending;
    await change;
    return admission.refused;
  };

  it("hands input back when the mode chosen for it is refused", async () => {
    const { agent, proc } = await started({ permissionMode: "bypassPermissions" });
    expect(proc.admitInput().pending).toBeUndefined();
    agent.stuck = ["allow_all"];
    expect(await refusedChange(proc, "default")).toContain("default mode");
    expect(proc.admitInput().pending).toBeUndefined();
    agent.stuck = ["mode"];
    await proc.setPermissionMode("default");
    // It asks, but plan would not have changed anything at all.
    expect(await refusedChange(proc, "plan")).toContain("plan mode");
  });

  it("ties input to the mode chosen just before it", async () => {
    const { agent, proc } = await started({ permissionMode: "bypassPermissions" });
    agent.stuck = ["mode"];
    const plan = expect(proc.setPermissionMode("plan")).rejects.toThrow();
    const first = proc.admitInput();
    const ask = proc.setPermissionMode("default");
    const second = proc.admitInput();
    await Promise.all([plan, ask, first.pending, second.pending]);
    expect(first.refused).toContain("plan mode");
    expect(second.refused).toBeUndefined();
  });

  it("lets input through in the order it arrived in", async () => {
    const { proc } = await started();
    const order: string[] = [];
    // Both changes are refused without asking the CLI.
    const changes = [proc.setPermissionMode("acceptEdits")];
    const first = proc.admitInput().pending!.then(() => order.push("first"));
    changes.push(proc.setThoughtLevel("none"));
    const second = proc.admitInput().pending!.then(() => order.push("second"));
    await Promise.allSettled([...changes, first, second]);
    expect(order).toEqual(["first", "second"]);
  });

  it("takes unknown approvals for none", async () => {
    const agent = new FakeCopilot();
    const options = agent.configOptions.bind(agent);
    agent.configOptions = () => options().filter(({ id }) => id !== "allow_all");
    const stored = await started({ sessionId: "stored" }, agent);
    expect(await refusedChange(stored.proc, "default")).toContain("default mode");
    // Not even planning is certain then.
    agent.mode = "plan";
    const plan = create(agent);
    plan.proc.start(tmpdir(), { sessionId: "stored", permissionMode: "plan" });
    await expect(plan.proc.waitUntilReady()).rejects.toThrow("plan mode");
    // A new session asks, whether the CLI reports it or not.
    const fresh = await started(undefined, agent);
    expect(await refusedChange(fresh.proc, "default")).toBeUndefined();
  });

  it("does not start a prompt meant for planning in another mode", async () => {
    const agent = new FakeCopilot();
    agent.stuck = ["mode"];
    const { proc } = create(agent);
    proc.start(tmpdir(), { permissionMode: "plan" });
    proc.sendInput("only plan");
    await expect(proc.waitUntilReady()).rejects.toThrow("plan mode");
    expect(agent.prompts()).toEqual([]);
  });

  it("only makes a session stricter when it is joined", async () => {
    const { agent, proc } = await started();
    await proc.restrictPermissionMode("bypassPermissions");
    expect(proc.permissionMode).toBe("default");
    // Judged after the change that is still under way.
    const loosen = proc.setPermissionMode("bypassPermissions");
    await Promise.all([loosen, proc.restrictPermissionMode("default")]);
    expect(proc.permissionMode).toBe("default");
    agent.stuck = ["mode"];
    await expect(proc.restrictPermissionMode("plan")).rejects.toThrow("plan");
    // A session still starting for someone else goes on as well.
    const other = new FakeCopilot();
    other.stuck = ["mode"];
    const starting = create(other).proc;
    starting.start(tmpdir());
    await expect(starting.restrictPermissionMode("plan")).rejects.toThrow("plan");
    await starting.waitUntilReady();
  });

  it("keeps a message of the running turn when a later change is refused", async () => {
    const { agent, proc } = await started();
    proc.sendInput("go");
    proc.sendInput("note");
    await flush();
    agent.stuck = ["mode"];
    await refusedChange(proc, "plan");
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["go", "note"]);
  });

  it("does not send the reason of a denial after a refused mode", async () => {
    const { agent, proc, of } = await askingToRun();
    await proc.setPermissionMode("auto");
    agent.stuck = ["allow_all"];
    const change = expect(proc.setPermissionMode("default")).rejects.toThrow();
    proc.reject("t1", "use mv instead");
    await change;
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["run it"]);
    expect(of("user_input")).toEqual([]);
    expect(of("error").at(-1)!.message).toContain("Not sent");
  });

  it("changes model and level without a message in between", async () => {
    const { agent, proc } = await started();
    agent.written.length = 0;
    const change = applyAcpSettings(proc, { model: "gpt", thoughtLevel: "none" });
    proc.sendInput("go");
    await change;
    await flush();
    expect(agent.written.map(({ method, params }) => params.configId ?? method))
      .toEqual(["model", "reasoning_effort", "session/prompt"]);
  });

  it("lets a mode chosen during startup win over the start options", async () => {
    const { proc, agent } = create();
    proc.start(tmpdir(), { model: "gpt", permissionMode: "bypassPermissions" });
    proc.sendInput("waiting");
    const changed = proc.setPermissionMode("default");
    await proc.waitUntilReady();
    await changed;
    expect(proc.permissionMode).toBe("default");
    expect(agent.written.at(-1)!.method).toBe("session/prompt");
  });

  it("keeps the newest settings when a response and a change arrive together", async () => {
    const { agent, proc } = await started();
    agent.answering = false;
    const change = proc.setModel("haiku");
    await flush();
    const request = agent.sent("session/set_config_option").at(-1)!;
    agent.model = "haiku";
    agent.emit("message", { jsonrpc: "2.0", id: request.id, result: { configOptions: agent.configOptions() } });
    agent.mode = "autopilot";
    agent.approval = "on";
    agent.update({ sessionUpdate: "config_option_update", configOptions: agent.configOptions() });
    await change;
    expect(proc.permissionMode).toBe("bypassPermissions");
  });

  it("approves what is waiting when everything becomes allowed", async () => {
    const { agent, proc } = await askingToRun();
    await proc.setPermissionMode("bypassPermissions");
    expect(agent.response(90)).toEqual({ outcome: { outcome: "selected", optionId: "opt-allow_once" } });
  });

  it("follows changes made by the CLI", async () => {
    const { agent, of } = await started();
    agent.mode = "autopilot";
    agent.approval = "on";
    agent.update({ sessionUpdate: "config_option_update", configOptions: agent.configOptions() });
    expect(of("system").at(-2)).toMatchObject({ subtype: "set_permission_mode", permissionMode: "bypassPermissions" });
  });
});

describe("start", () => {
  it("applies the model before the level that depends on it", async () => {
    const { proc, agent, of } = await started({ model: "gpt", thoughtLevel: "none" });
    expect(agent.written[0].params.clientCapabilities.elicitation).toEqual({ form: {} });
    expect(of("system")[0]).toMatchObject({
      subtype: "init", provider: "copilot", sessionId: "s1", model: "gpt",
      acpSettings: { model: "gpt", thoughtLevel: "none", thoughtLevels: ["none", "low"], supportsFork: false },
    });
    await proc.setModel("haiku");
    expect(proc.settings.thoughtLevels).toEqual([]);
    await expect(proc.setThoughtLevel("low")).rejects.toThrow("low");
  });

  it("sets the requested model even when Copilot already reports it", async () => {
    // Otherwise the first prompt moves the session to `auto`.
    const { proc } = await started();
    const current = proc.settings.model!;
    const { agent } = await started({ model: current });
    expect(agent.sent("session/set_config_option").map(({ params }) => [params.configId, params.value]))
      .toEqual([["model", current]]);
  });

  it("starts with the level of the model when the requested one does not exist", async () => {
    const { proc, of } = await started({ model: "haiku", thoughtLevel: "high" });
    expect(proc.model).toBe("haiku");
    expect(of("error")).toEqual([]);
  });

  it("holds input until the session is ready", async () => {
    const { proc, agent } = create();
    proc.start(tmpdir());
    expect(proc.sendInput("early")).toBe(true);
    expect(agent.prompts()).toEqual([]);
    await proc.waitUntilReady();
    expect(agent.prompts()).toEqual(["early"]);
  });

  it.each([
    ["signed out", (agent: FakeCopilot) => { agent.failures["session/new"] = { code: -32000, message: "Authentication required" }; }, "copilot_auth_required"],
    ["not installed", (agent: FakeCopilot) => { agent.start = () => { setImmediate(() => agent.emit("error", Object.assign(new Error("spawn"), { code: "ENOENT" }))); }; agent.write = () => {}; }, "copilot_cli_not_found"],
  ])("reports %s with a code", async (_name, prepare, errorCode) => {
    const { proc, agent, of } = create();
    prepare(agent);
    let exits = 0;
    proc.on("exit", () => exits++);
    proc.start(tmpdir());
    await expect(proc.waitUntilReady()).rejects.toMatchObject({ errorCode });
    expect(of("error")).toEqual([expect.objectContaining({ errorCode })]);
    expect(exits).toBe(1);
    expect(proc.isRunning).toBe(false);
  });

  it("drops what waits for the start when it is interrupted", async () => {
    const { proc, agent, of } = create();
    proc.start(tmpdir());
    proc.sendInput("too soon");
    proc.interrupt();
    await proc.waitUntilReady();
    await flush();
    expect(of("result")).toEqual([expect.objectContaining({ subtype: "interrupted" })]);
    expect(agent.prompts()).toEqual([]);
    proc.sendInput("now");
    expect(agent.prompts()).toEqual(["now"]);
  });

  it("does not resume with a CLI that cannot", async () => {
    const agent = new FakeCopilot();
    agent.loadSession = false;
    const { proc } = create(agent);
    proc.start(tmpdir(), { sessionId: "stored" });
    await expect(proc.waitUntilReady()).rejects.toThrow("cannot resume");
    expect(agent.sent("session/load")).toEqual([]);
    expect(proc.isReplaying).toBe(false);
  });

  it("counts as replaying before the stored messages arrive", async () => {
    const { proc } = create();
    proc.start(tmpdir(), { sessionId: "stored" });
    expect(proc.isReplaying).toBe(true);
    await proc.waitUntilReady();
    expect(proc.isReplaying).toBe(false);
  });

  it("names a missing project folder instead of the CLI", async () => {
    const { proc, agent } = create();
    agent.start = () => { setImmediate(() => agent.emit("error", Object.assign(new Error("spawn"), { code: "ENOENT" }))); };
    agent.write = () => {};
    proc.start("/does/not/exist");
    await expect(proc.waitUntilReady()).rejects.toThrow("Project folder not found");
  });

  it("restores a stored conversation without streaming it", async () => {
    const agent = new FakeCopilot();
    const user = (text: string) => ({ sessionUpdate: "user_message_chunk", content: { type: "text", text } });
    agent.replay = [
      user("hi"), { sessionUpdate: "agent_message_chunk", messageId: "m1", content: { type: "text", text: "hello" } },
      user("hi"), touch(), { sessionUpdate: "tool_call_update", toolCallId: "t1", status: "completed", content: [] },
    ];
    const { messages, proc } = await started({ sessionId: "stored" }, agent);
    expect(agent.sent("session/load")[0].params).toMatchObject({ sessionId: "stored" });
    expect(proc.sessionId).toBe("stored");
    expect(messages.map((message) => message.type)).toEqual(
      ["user_input", "assistant", "user_input", "assistant", "tool_result", "system", "status"],
    );
    const ids = messages.filter((message) => message.type === "user_input").map((message) => message.userMessageUuid);
    expect(new Set(ids).size).toBe(2);
  });

  it("restores a message that had only an image", async () => {
    const agent = new FakeCopilot();
    const say = (kind: string, text: string, messageId?: string) =>
      ({ sessionUpdate: `${kind}_message_chunk`, messageId, content: { type: "text", text } });
    // What Copilot 1.0 replays: no image, only an empty text.
    agent.replay = [say("user", "hi"), say("agent", "hello", "m1"), say("user", ""), say("agent", "a house", "m2")];
    const { messages } = await started({ sessionId: "stored" }, agent);
    expect(messages.filter((message) => message.type === "user_input").map((message) => message.text))
      .toEqual(["hi", "[Image attached]"]);
    expect(messages.filter((message) => message.type === "assistant")).toHaveLength(2);
  });
});

describe("folders outside the project", () => {
  const withFolders = (...folders: string[]) =>
    Object.assign(new FakeCopilot(), { commands: ["add-dir", "compact"], folders });

  it("opens them before the first message, unseen in the chat", async () => {
    const agent = withFolders("/api", '/my "web"');
    const { proc, messages, of } = create(agent);
    proc.start(tmpdir(), { additionalDirectories: ["/api", '/my "web"'] });
    proc.sendInput("hello");
    await proc.waitUntilReady();
    expect(agent.prompts()).toEqual(['/add-dir "/api"', '/add-dir "/my "web""', "hello"]);
    expect(of("assistant")).toEqual([]);
    expect(JSON.stringify(messages)).not.toContain("Added directory");
    agent.say("hi", "m1");
    agent.endTurn();
    await flush();
    expect(of("assistant").map((message) => message.message.content)).toEqual([[{ type: "text", text: "hi" }]]);
    expect(of("result")).toHaveLength(1);
  });

  it.each(["\r", "\n"])("rejects a folder containing %j without sending a prompt", async (separator) => {
    const agent = withFolders();
    const { proc } = create(agent);
    proc.start(tmpdir(), { additionalDirectories: [`/api${separator}/other`] });
    await expect(proc.waitUntilReady()).rejects.toThrow("line break");
    expect(agent.prompts()).toEqual([]);
    expect(proc.isRunning).toBe(false);
  });

  it("opens them again in a resumed session", async () => {
    const agent = withFolders("/api");
    agent.replay = [
      { sessionUpdate: "user_message_chunk", content: { type: "text", text: "go" } },
      { sessionUpdate: "agent_message_chunk", messageId: "m1", content: { type: "text", text: "done" } },
    ];
    const { messages } = await started({ sessionId: "s1", additionalDirectories: ["/api"] }, agent);
    expect(agent.prompts()).toEqual(['/add-dir "/api"']);
    expect(messages.filter(({ type }) => type === "user_input" || type === "assistant")).toHaveLength(2);
  });

  it("does not start without one of them, but resumes and says so", async () => {
    const options = { additionalDirectories: ["/gone", "/api"] };
    const { proc, of } = create(withFolders("/api"));
    proc.start(tmpdir(), options);
    await expect(proc.waitUntilReady()).rejects.toThrow("cannot work in /gone");
    expect(proc.isRunning).toBe(false);
    expect(of("error")).toHaveLength(1);

    const resumed = await started({ ...options, sessionId: "s1" }, withFolders("/api"));
    expect(resumed.agent.prompts()).toEqual(['/add-dir "/gone"', '/add-dir "/api"']);
    expect(resumed.of("error").map(({ message }) => message)).toEqual([
      expect.stringContaining("cannot work in /gone"),
    ]);
    expect(resumed.proc.isReady).toBe(true);
  });

  it("resumes also when Copilot rejects the command", async () => {
    const agent = withFolders("/api");
    agent.failures["session/prompt"] = { code: -32603, message: "no such command" };
    const { proc, of } = await started({ additionalDirectories: ["/api"], sessionId: "s1" }, agent);
    expect(of("error").map(({ message }) => message)).toEqual([
      expect.stringContaining("cannot work in /api: no such command"),
    ]);
    expect(proc.isReady).toBe(true);
  });

  it("does not go on while a folder command may still be running", async () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "Date"] });
    try {
      const agent = withFolders("/api", "/web");
      const write = agent.write.bind(agent);
      agent.write = (message) => {
        if (message.method === "session/prompt") agent.written.push(message);
        else write(message);
      };
      const { proc } = create(agent);
      proc.start(tmpdir(), { additionalDirectories: ["/api", "/web"], sessionId: "s1" });
      const ready = expect(proc.waitUntilReady()).rejects.toThrow("did not answer");
      await vi.waitFor(() => expect(agent.prompts()).toHaveLength(1));
      await vi.advanceTimersByTimeAsync(20_000);
      await ready;
      expect(agent.prompts()).toEqual(['/add-dir "/api"']);
    } finally {
      vi.useRealTimers();
    }
  });

  it("never sends the command to a version that would take it for a prompt", async () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "Date"] });
    try {
      const agent = Object.assign(new FakeCopilot(), { commands: ["compact"] });
      const { proc } = create(agent);
      proc.start(tmpdir(), { additionalDirectories: ["/api"] });
      const failure = expect(proc.waitUntilReady()).rejects.toThrow("more than one folder");
      // The stand-in answers between the timers.
      while (agent.sent("session/new").length === 0) await new Promise((resolve) => setImmediate(resolve));
      await new Promise((resolve) => setImmediate(resolve));
      await vi.advanceTimersByTimeAsync(6_000);
      await failure;
      expect(agent.prompts()).toEqual([]);
    } finally {
      vi.useRealTimers();
    }
  });

  it("stops while it waits for the list of commands", async () => {
    const { proc, agent } = create();
    proc.start(tmpdir(), { additionalDirectories: ["/api"] });
    await flush();
    proc.stop();
    await expect(proc.waitUntilReady()).rejects.toThrow("stopped");
    await flush();
    expect(agent.prompts()).toEqual([]);
  });
});

describe("turns", () => {
  it("streams, commits messages one by one and reports the usage", async () => {
    const { agent, proc, of } = await started();
    proc.sendInput("hello");
    expect(proc.status).toBe("running");
    agent.modelCall(250);
    agent.say("One", "m1");
    agent.say("Two", "m2");
    agent.endTurn({ stopReason: "end_turn", usage: { inputTokens: 5, outputTokens: 2, cachedReadTokens: 3, thoughtTokens: 1 } });
    await flush();
    expect(of("stream_delta").map((message) => message.text)).toEqual(["One", "Two"]);
    expect(of("assistant").map((message) => message.message.content[0].text)).toEqual(["One", "Two"]);
    expect(of("system").at(-1)!.acpSettings.contextUsage).toEqual({ used: 250, size: 1000 });
    expect(of("result")).toEqual([expect.objectContaining({
      subtype: "success", result: "Two", inputTokens: 2, cachedInputTokens: 3, outputTokens: 2, thoughtTokens: 1,
    })]);
    expect(proc.status).toBe("idle");
  });

  it("keeps what sub-agents write out of the answer", async () => {
    const { agent, proc, of } = await started();
    const _meta = { "github.com/copilot": { agentId: "a1" } };
    const write = (text: string, sessionUpdate = "agent_message_chunk") =>
      agent.update({ sessionUpdate, content: { type: "text", text }, messageId: "sub", _meta });
    proc.sendInput("go");
    agent.say("Both ", "main");
    write("thinking", "agent_thought_chunk");
    write("Part of a report");
    agent.update({
      sessionUpdate: "tool_call", toolCallId: "t1", title: "Viewing a.js", kind: "read", status: "pending",
      rawInput: { path: "a.js" }, _meta,
    });
    agent.update({ sessionUpdate: "tool_call_update", toolCallId: "t1", status: "completed", _meta });
    agent.say("are fine", "main");
    agent.endTurn();
    await flush();
    const content = of("assistant").map((message) => message.message.content[0]);
    expect(content.map((block) => block.text ?? block.name)).toEqual(["Both are fine", "Read"]);
    expect(of("tool_result")).toHaveLength(1);
    expect(of("stream_delta").map((message) => message.text)).toEqual(["Both ", "are fine"]);
    expect(of("thinking_delta")).toEqual([]);
    expect(of("result")[0]).toMatchObject({ result: "Both are fine" });
  });

  describe("sub-agent conversations", () => {
    const from = (agentId: string) => ({ _meta: { "github.com/copilot": { agentId } } });
    const start = (id: string, mode: string, prompt = `Do ${id}`) => ({
      sessionUpdate: "tool_call", toolCallId: id, title: "Look around", kind: "other", status: "pending",
      rawInput: { description: "Look around", prompt, agent_type: "explore", name: id, mode },
    });
    const done = (id: string, content: string) => ({
      sessionUpdate: "tool_call_update", toolCallId: id, status: "completed", rawOutput: { content },
    });
    const says = (agentId: string, text: string, messageId = "m1") => ({
      sessionUpdate: "agent_message_chunk", content: { type: "text", text }, messageId, ...from(agentId),
    });
    const inBackground = (agentId: string) =>
      `Agent started in background with agent_id: ${agentId}. You'll be notified when it completes.`;
    const words = (rows?: Json[]) => rows?.map(({ role, content }) =>
      `${role}: ${typeof content === "string" ? content : content[0].text ?? content[0].name}`);

    it("keeps each conversation, in the order things happened", async () => {
      const { agent, proc, of } = await started();
      proc.sendInput("go");
      agent.update(start("t1", "background"));
      agent.update(done("t1", inBackground("a-1")));
      agent.update(start("t2", "background"));
      agent.update(done("t2", inBackground("a-2")));
      // The main agent's open text holds back the call in the main chat only.
      agent.say("Waiting", "main");
      agent.update({
        sessionUpdate: "tool_call", toolCallId: "c1", title: "echo hello", kind: "execute", status: "pending",
        rawInput: { command: "echo hello" }, ...from("a-1"),
      });
      agent.update(says("a-2", "Second"));
      agent.update({ ...done("c1", "hello"), ...from("a-1") });
      agent.update(says("a-1", "It said "));
      agent.update(says("a-1", "hello"));

      expect(words(proc.subagentTranscript({ toolUseId: "t1" }))).toEqual([
        "user: Do t1", "assistant: Bash", "tool_result: hello", "assistant: It said hello",
      ]);
      expect(words(proc.subagentTranscript({ agentId: "a-2" }))).toEqual(["user: Do t2", "assistant: Second"]);
      expect(proc.subagentTranscript({ agentId: "other" })).toBeUndefined();
      expect(proc.subagentTranscript({ toolUseId: "c1" })).toBeUndefined();
      expect(of("assistant")[0].message.content[0]).toMatchObject({
        name: "Agent", input: { description: "Look around", agent_type: "explore" },
      });
    });

    it("knows the only agent Copilot waits for while it works", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      agent.update(start("t1", "sync"));
      expect(proc.subagentTranscript({ toolUseId: "t1" })).toBeUndefined();
      agent.update(says("a-1", "Working"));
      expect(words(proc.subagentTranscript({ toolUseId: "t1" }))).toEqual(["user: Do t1", "assistant: Working"]);
    });

    it("takes a guess back when another agent could be it, and lets the answer decide", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      agent.update(start("t1", "sync"));
      agent.update(says("nested", "Looking"));
      expect(words(proc.subagentTranscript({ toolUseId: "t1" }))).toEqual(["user: Do t1", "assistant: Looking"]);
      agent.update(says("a-1", "First"));
      expect(proc.subagentTranscript({ toolUseId: "t1" })).toBeUndefined();
      expect(words(proc.subagentTranscript({ agentId: "nested" }))).toEqual(["assistant: Looking"]);
      agent.update(done("t1", "First"));
      expect(words(proc.subagentTranscript({ toolUseId: "t1" }))).toEqual(["user: Do t1", "assistant: First"]);
    });

    it("corrects guesses that an answer proves wrong", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      agent.update(start("t1", "sync"));
      agent.update(says("nested", "Looking"));
      agent.update(start("t2", "sync"));
      agent.update(says("a-1", "First"));
      expect(words(proc.subagentTranscript({ toolUseId: "t2" }))).toEqual(["user: Do t2", "assistant: First"]);
      agent.update(done("t1", "First"));
      expect(words(proc.subagentTranscript({ toolUseId: "t1" }))).toEqual(["user: Do t1", "assistant: First"]);
      expect(proc.subagentTranscript({ toolUseId: "t2" })).toBeUndefined();
    });

    it("keeps an agent while it starts others", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      agent.update(start("t1", "sync"));
      agent.update(says("a-1", "Working"));
      agent.update({ ...start("t2", "sync"), ...from("a-1") });
      agent.update(says("a-2", "Helping"));
      agent.update({ ...start("t3", "background"), ...from("a-1") });
      agent.update({ ...done("t3", inBackground("a-3")), ...from("a-1") });
      agent.update(says("a-3", "Beside"));
      expect(words(proc.subagentTranscript({ toolUseId: "t1" }))!.slice(0, 2)).toEqual(["user: Do t1", "assistant: Working"]);
      expect(words(proc.subagentTranscript({ toolUseId: "t2" }))).toEqual(["user: Do t2", "assistant: Helping"]);
      expect(words(proc.subagentTranscript({ toolUseId: "t3" }))).toEqual(["user: Do t3", "assistant: Beside"]);
    });

    it("knows an agent whose first act is to start another", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      agent.update(start("t1", "sync"));
      agent.update({ ...start("t2", "sync"), ...from("a-1") });
      agent.update(says("a-2", "Helping"));
      expect(words(proc.subagentTranscript({ toolUseId: "t1" }))).toEqual(["user: Do t1", "assistant: Agent"]);
      expect(words(proc.subagentTranscript({ toolUseId: "t2" }))).toEqual(["user: Do t2", "assistant: Helping"]);
    });

    it("does not take a forgotten agent that still writes for a new one", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      for (let i = 0; i < 100; i++) {
        agent.update(start(`t${i}`, "background"));
        agent.update(done(`t${i}`, inBackground(`a-${i}`)));
      }
      agent.update(start("last", "sync"));
      agent.update(says("a-0", "Still here"));
      expect(proc.subagentTranscript({ toolUseId: "last" })).toBeUndefined();
      expect(proc.subagentTranscript({ agentId: "a-0" })).toBeUndefined();
      agent.update(says("a-last", "Mine"));
      expect(words(proc.subagentTranscript({ toolUseId: "last" }))).toEqual(["user: Do last", "assistant: Mine"]);
    });

    it("does not give the agent of a forgotten call to another one", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      agent.update(start("t1", "sync"));
      agent.update(start("t2", "sync"));
      agent.update(says("a-1", "First"));
      agent.update(done("t1", "Something else"));
      for (let i = 0; i < 99; i++) {
        agent.update(start(`b${i}`, "background"));
        agent.update(done(`b${i}`, inBackground(`b-${i}`)));
      }
      expect(proc.subagentTranscript({ toolUseId: "t2" })).toBeUndefined();
    });

    it("does not wait for the calls of a cancelled turn", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      agent.update(start("bg", "background"));
      agent.update(done("bg", inBackground("a-bg")));
      agent.update(start("t1", "sync"));
      agent.update({ ...start("t2", "sync"), ...from("a-1") });
      agent.update({ ...start("t3", "sync"), ...from("a-bg") });
      proc.interrupt();
      agent.endTurn({ stopReason: "cancelled" });
      await flush();
      // The background agent goes on, and so does its call.
      agent.update(says("a-3", "Helping"));
      expect(words(proc.subagentTranscript({ toolUseId: "t3" }))).toEqual(["user: Do t3", "assistant: Helping"]);
      proc.sendInput("again");
      agent.update(start("t4", "sync"));
      agent.update(says("a-4", "Working"));
      expect(words(proc.subagentTranscript({ toolUseId: "t4" }))).toEqual(["user: Do t4", "assistant: Working"]);
      expect(words(proc.subagentTranscript({ toolUseId: "t1" }))).toEqual(["user: Do t1", "assistant: Agent"]);
      expect(proc.subagentTranscript({ toolUseId: "t2" })).toBeUndefined();
    });

    it("ends the calls of agents it could not tell apart when a turn is cancelled", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      agent.update(start("bg", "background"));
      agent.update(done("bg", inBackground("a-bg")));
      agent.update({ ...start("b1", "sync"), ...from("a-bg") });
      agent.update({ ...start("b2", "sync"), ...from("a-bg") });
      agent.update({ ...start("b3", "sync"), ...from("a-b1") });
      agent.update({ ...start("b4", "sync"), ...from("a-b2") });
      proc.interrupt();
      agent.endTurn({ stopReason: "cancelled" });
      await flush();
      // They work for the one in the background.
      agent.update({ ...done("b3", "Third"), ...from("a-b1") });
      agent.update({ ...done("b4", "Fourth"), ...from("a-b2") });
      agent.update(says("a-b1", "First"));
      agent.update({ ...done("b1", "First"), ...from("a-bg") });
      agent.update({ ...done("b2", "Nothing"), ...from("a-bg") });
      expect(words(proc.subagentTranscript({ toolUseId: "b1" }))).toEqual([
        "user: Do b1", "assistant: Agent", "tool_result: Third", "assistant: First",
      ]);

      proc.sendInput("two");
      agent.update(start("t1", "sync"));
      agent.update(start("t2", "sync"));
      agent.update({ ...start("t3", "sync"), ...from("a-2") });
      agent.update(start("never", "background"));
      proc.interrupt();
      agent.endTurn({ stopReason: "cancelled" });
      await flush();
      proc.sendInput("three");
      agent.update(start("t4", "sync"));
      agent.update(says("a-4", "Working"));
      expect(words(proc.subagentTranscript({ toolUseId: "t4" }))).toEqual(["user: Do t4", "assistant: Working"]);
    });

    it("does not keep a cancelled call for a background agent that has its own", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      agent.update(start("bg", "background"));
      agent.update(done("bg", inBackground("a-bg")));
      agent.update({ ...start("b1", "sync"), ...from("a-bg") });
      agent.update(says("a-b1", "Beside"));
      agent.update(start("t1", "sync"));
      agent.update(start("t2", "sync"));
      agent.update({ ...start("t3", "sync"), ...from("a-2") });
      proc.interrupt();
      agent.endTurn({ stopReason: "cancelled" });
      await flush();
      agent.update(says("a-b1", "Done"));
      agent.update({ ...done("b1", "Done"), ...from("a-bg") });
      proc.sendInput("again");
      agent.update(start("t4", "sync"));
      agent.update(says("a-4", "Working"));
      expect(words(proc.subagentTranscript({ toolUseId: "t4" }))).toEqual(["user: Do t4", "assistant: Working"]);
    });

    it("does not guess between several, and tells them apart by their answers", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      agent.update(start("t1", "sync"));
      agent.update(start("t2", "sync"));
      agent.update(says("a-2", "Second"));
      agent.update(says("a-1", "First"));
      expect(proc.subagentTranscript({ toolUseId: "t1" })).toBeUndefined();
      agent.update(done("t1", "First"));
      // Only one is left for the other call.
      expect(words(proc.subagentTranscript({ toolUseId: "t2" }))).toEqual(["user: Do t2", "assistant: Second"]);
      agent.update(done("t2", "Second"));
      expect(words(proc.subagentTranscript({ toolUseId: "t1" }))).toEqual(["user: Do t1", "assistant: First"]);
      expect(words(proc.subagentTranscript({ toolUseId: "t2" }))).toEqual(["user: Do t2", "assistant: Second"]);
    });

    it("has nothing to show when equal answers leave it open which is which", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      agent.update(start("t1", "sync"));
      agent.update(start("t2", "sync"));
      agent.update(says("a-2", "Done"));
      agent.update(says("a-1", "Done"));
      agent.update(done("t1", "Done"));
      expect(proc.subagentTranscript({ toolUseId: "t1" })).toBeUndefined();
    });

    it("does not take another agent's answer for an empty one", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      agent.update(start("t1", "sync"));
      agent.update(start("t2", "sync"));
      agent.update(says("a-2", "Done"));
      agent.update(done("t1", ""));
      expect(proc.subagentTranscript({ toolUseId: "t1" })).toBeUndefined();
    });

    it("does not take an agent from before the call for its own", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      agent.update(says("early", "Done"));
      agent.update(start("t1", "sync"));
      agent.update(says("a-1", "Done"));
      expect(words(proc.subagentTranscript({ toolUseId: "t1" }))).toEqual(["user: Do t1", "assistant: Done"]);
      agent.update(done("t1", "Done"));
      agent.update(start("t2", "sync"));
      agent.update(done("t2", "Done"));
      expect(proc.subagentTranscript({ toolUseId: "t2" })).toBeUndefined();
    });

    it("forgets the oldest of many sub-agents", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      for (let i = 0; i <= 100; i++) {
        agent.update(start(`t${i}`, "background"));
        agent.update(done(`t${i}`, inBackground(`a-${i}`)));
      }
      expect(proc.subagentTranscript({ toolUseId: "t0" })).toBeUndefined();
      expect(proc.subagentTranscript({ agentId: "a-0" })).toBeUndefined();
      expect(words(proc.subagentTranscript({ toolUseId: "t1" }))).toEqual(["user: Do t1"]);
      expect(words(proc.subagentTranscript({ toolUseId: "t100" }))).toEqual(["user: Do t100"]);
    });

    it("does not take what is left for a call when another candidate is forgotten", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      agent.update(start("t0", "sync"));
      agent.update(says("a-x", "One"));
      agent.update(says("a-y", "Two"));
      agent.update(done("t0", ""));
      expect(proc.subagentTranscript({ toolUseId: "t0" })).toBeUndefined();
      for (let i = 1; i <= 99; i++) {
        agent.update(start(`t${i}`, "background"));
        agent.update(done(`t${i}`, inBackground(`a-${i}`)));
      }
      expect(proc.subagentTranscript({ agentId: "a-x" })).toBeUndefined();
      expect(words(proc.subagentTranscript({ agentId: "a-y" }))).toEqual(["assistant: Two"]);
      expect(proc.subagentTranscript({ toolUseId: "t0" })).toBeUndefined();
    });

    it("has the conversations of a resumed session", async () => {
      const agent = new FakeCopilot();
      agent.replay = [start("t1", "sync"), says("a-1", "First"), done("t1", "First")];
      const { proc } = await started({ sessionId: "s1" }, agent);
      expect(words(proc.subagentTranscript({ toolUseId: "t1" }))).toEqual(["user: Do t1", "assistant: First"]);
    });

    it("does not wait for calls that were cancelled before a resumed session was stored", async () => {
      const agent = new FakeCopilot();
      const user = (text: string) => ({ sessionUpdate: "user_message_chunk", content: { type: "text", text } });
      agent.replay = [
        user("one"), start("t1", "sync"),
        user("two"), start("t2", "sync"), says("a-2", "Second"), start("t3", "sync"),
      ];
      const { proc } = await started({ sessionId: "s1" }, agent);
      expect(words(proc.subagentTranscript({ toolUseId: "t2" }))).toEqual(["user: Do t2", "assistant: Second"]);
      proc.sendInput("three");
      agent.update(start("t4", "sync"));
      agent.update(says("a-4", "Working"));
      expect(words(proc.subagentTranscript({ toolUseId: "t4" }))).toEqual(["user: Do t4", "assistant: Working"]);
    });

    it("drops the oldest rows of a long conversation, but not its prompt", async () => {
      const { agent, proc } = await started();
      proc.sendInput("go");
      agent.update(start("t1", "sync"));
      for (let i = 0; i < 1100; i++) agent.update(says("a-1", `Line ${i}`, `m${i}`));
      const rows = words(proc.subagentTranscript({ toolUseId: "t1" }))!;
      // The prompt, 1,000 rows, and the one being written.
      expect(rows).toHaveLength(1002);
      expect([rows[0], rows[1], rows.at(-1)]).toEqual(["user: Do t1", "assistant: Line 99", "assistant: Line 1099"]);
    });
  });

  it("shows a sub-agent's call before asking to approve it", async () => {
    const { agent, proc, messages } = await started();
    const toolCall = { toolCallId: "t1", title: "Run ls", kind: "execute", rawInput: { command: "ls" } };
    proc.sendInput("go");
    agent.say("Waiting");
    agent.update({
      sessionUpdate: "tool_call", status: "pending", ...toolCall,
      _meta: { "github.com/copilot": { agentId: "a1" } },
    });
    agent.askPermission(7, toolCall);
    const shown = messages.filter(({ type }) => type === "assistant" || type === "permission_request");
    expect(shown.map((m) => m.message?.content[0].type ?? m.toolUseId)).toEqual(["text", "tool_use", "t1"]);
  });

  it("lists the slash commands Copilot announces", async () => {
    const { agent, of } = await started();
    const announce = (...names: string[]) => agent.update({
      sessionUpdate: "available_commands_update",
      availableCommands: names.map((name) => ({ name, description: name === "compact" ? "Shorten the context" : "" })),
    });
    announce("compact", "review");
    announce("compact", "review");
    const listed = () => of("system").filter((message) => message.subtype === "supported_commands");
    expect(listed()).toEqual([expect.objectContaining({
      provider: "copilot", slashCommands: ["compact", "review"],
      slashCommandDescriptions: { compact: "Shorten the context" },
    })]);
    announce();
    expect(listed().at(-1)).toMatchObject({ slashCommands: [] });
  });

  it("includes commands announced during startup in the init message", async () => {
    const agent = new FakeCopilot();
    agent.replay = [{
      sessionUpdate: "available_commands_update",
      availableCommands: [{ name: "compact", description: "Shorten the context" }],
    }];
    const { of } = await started({ sessionId: "stored" }, agent);
    expect(of("system").map(({ subtype }) => subtype)).not.toContain("supported_commands");
    expect(of("system").find(({ subtype }) => subtype === "init")).toMatchObject({
      slashCommands: ["compact"], slashCommandDescriptions: { compact: "Shorten the context" },
    });
  });

  describe("aliases of commands", () => {
    const withCommands = async (...commands: string[]) => {
      const session = await started(undefined, Object.assign(new FakeCopilot(), { commands }));
      await vi.waitFor(() => expect(session.of("system").at(-1)!.slashCommands).not.toEqual([]));
      const { slashCommands, slashCommandDescriptions } = session.of("system").at(-1)!;
      return { ...session, slashCommands, slashCommandDescriptions };
    };

    it("lists the names ACP leaves out, only next to the command they stand for", async () => {
      const { slashCommands, slashCommandDescriptions } = await withCommands("autopilot", "every", "usage");
      expect(slashCommands).toEqual(["autopilot", "every", "usage", "goal", "loop"]);
      expect(slashCommandDescriptions).toMatchObject({
        autopilot: "autopilot",
        goal: "Same as /autopilot (turns approvals off). autopilot",
        loop: "Same as /every. every",
      });
      expect((await withCommands("usage")).slashCommands).toEqual(["usage"]);
    });

    it("sends the command with its arguments and takes neither for a title", async () => {
      const { agent, proc } = await withCommands("autopilot", "every");
      const titles: string[] = [];
      proc.on("title", (title) => titles.push(title));
      const typed = ["/goal fix /loop\n  and test", "/loop 5m run tests", "/goal", "/goals", "about /goal"];
      const sent = ["/autopilot fix /loop\n  and test", "/every 5m run tests", "/autopilot", "/goals", "about /goal"];
      for (const [index, text] of typed.entries()) {
        proc.sendInput(text);
        expect(agent.prompts().at(-1)).toBe(sent[index]);
        agent.update({ sessionUpdate: "session_info_update", title: text });
        agent.update({ sessionUpdate: "session_info_update", title: sent[index] });
        agent.endTurn();
        await vi.waitFor(() => expect(proc.status).toBe("idle"));
      }
      expect(titles).toEqual([]);
    });

    it("leaves a name alone that Copilot has itself or does not know", async () => {
      const own = await withCommands("autopilot", "goal");
      expect(own.slashCommands).toEqual(["autopilot", "goal"]);
      expect(own.slashCommandDescriptions.goal).toBe("goal");
      own.proc.sendInput("/goal ship it");
      expect(own.agent.prompts()).toEqual(["/goal ship it"]);

      const { agent, proc } = await withCommands("usage");
      proc.sendInput("/goal ship it");
      expect(agent.prompts()).toEqual(["/goal ship it"]);
    });

    it("shows that the approvals are off once a goal is set", async () => {
      const { agent, proc, of } = await withCommands("autopilot");
      proc.sendInput("/goal ship it");
      agent.mode = "autopilot";
      agent.approval = "on";
      agent.update({ sessionUpdate: "config_option_update", configOptions: agent.configOptions() });
      expect(of("system")).toContainEqual(expect.objectContaining({
        subtype: "set_permission_mode", permissionMode: "bypassPermissions",
      }));
    });
  });

  it("reports the tokens of one turn from Copilot's running totals", async () => {
    const { agent, proc, of } = await started();
    const totals = [
      { stopReason: "end_turn", usage: { inputTokens: 100, outputTokens: 10, cachedReadTokens: 0 } },
      { stopReason: "end_turn", usage: { inputTokens: 250, outputTokens: 10, cachedReadTokens: 90 } },
      { stopReason: "end_turn", usage: { inputTokens: 40, outputTokens: 12 } },
    ];
    for (const result of totals) {
      proc.sendInput("go");
      agent.endTurn(result);
      await flush();
    }
    expect(of("result").map((m) => [m.inputTokens, m.outputTokens, m.cachedInputTokens])).toEqual([
      [100, 10, 0], [60, 0, 90],
      // A total that went down was started over.
      [40, 2, undefined],
    ]);
  });

  it("does not count a turn that was stopped too late for the next one", async () => {
    const { agent, proc, of } = await started();
    const used: unknown[] = [];
    proc.on("token_usage", (record) => used.push(record));
    const turn = async (total: number, stop = false) => {
      proc.sendInput("go");
      if (stop) proc.interrupt();
      agent.endTurn({
        stopReason: "end_turn",
        usage: { inputTokens: total * 5, outputTokens: total * 2, cachedReadTokens: total * 4, thoughtTokens: total },
      });
      await flush();
    };
    await turn(100);
    await turn(180, true);
    await turn(215);
    await turn(215, true);
    expect(of("result").map((m) => [m.subtype, m.inputTokens, m.outputTokens, m.cachedInputTokens, m.thoughtTokens])).toEqual([
      ["success", 100, 200, 400, 100],
      ["interrupted", undefined, undefined, undefined, undefined],
      ["success", 35, 70, 140, 35],
      ["interrupted", undefined, undefined, undefined, undefined],
    ]);
    // The day counts the stopped turn too, and nothing twice.
    expect(used).toEqual([100, 80, 35].map((tokens) => ({
      model: "sonnet", inputTokens: tokens, cachedInputTokens: tokens * 4, outputTokens: tokens * 2, usd: 0,
    })));
  });

  it("hides status lines that repeat what the chat shows, and keeps the others", async () => {
    const { agent, proc, of } = await started();
    proc.sendInput("go");
    agent.say("Info: Operation cancelled by user");
    agent.say("Info: /work/a.txt");
    agent.say("Info: Request limit is near");
    agent.say("Info: Operation cancelled by user", "m1");
    expect(of("stream_delta").map((message) => message.text)).toEqual([
      "Info: Request limit is near", "Info: Operation cancelled by user",
    ]);
  });

  it("sends the context once, and not with a slash command", async () => {
    const { agent, proc, of } = await started({ initialContext: "Never use Codex" });
    const context = {
      type: "text", text: "[sozoro worker policy]\nNever use Codex\n[/sozoro worker policy]",
    };
    for (const text of ["/usage", "/work/a.ts needs a review", "again"]) {
      proc.sendInput(text);
      agent.endTurn();
      await vi.waitFor(() => expect(of("result")).toHaveLength(agent.prompts().length));
    }
    expect(agent.sent("session/prompt").map((message) => message.params.prompt)).toEqual([
      [{ type: "text", text: "/usage" }],
      [{ type: "text", text: "/work/a.ts needs a review" }, context],
      [{ type: "text", text: "again" }],
    ]);
  });

  it("sends the context again when the first message fails", async () => {
    const { agent, proc, of } = await started({ initialContext: "Never use Codex" });
    agent.failures["session/prompt"] = { code: -32603, message: "limit reached" };
    proc.sendInput("go");
    await vi.waitFor(() => expect(of("result")).toEqual([expect.objectContaining({ error: expect.stringContaining("limit reached") })]));
    delete agent.failures["session/prompt"];
    proc.sendInput("go");
    const [first, second] = agent.sent("session/prompt").map((message) => message.params.prompt);
    expect(first[1].text).toContain("Never use Codex");
    expect(second).toEqual(first);
  });

  it("tells a path from a slash command", async () => {
    const agent = new FakeCopilot();
    agent.commands = ["context"];
    const { proc, of } = create(agent);
    proc.start(tmpdir(), { initialContext: "Never use Codex" });
    await proc.waitUntilReady();
    await new Promise((resolve) => setTimeout(resolve, 10));
    for (const text of ["/context", "/tmp has the logs"]) {
      proc.sendInput(text);
      agent.endTurn();
      await vi.waitFor(() => expect(of("result")).toHaveLength(agent.sent("session/prompt").length));
    }
    expect(agent.sent("session/prompt").map((message) => message.params.prompt.length)).toEqual([1, 2]);
  });

  it("leaves the context out of the history and the titles", async () => {
    const stored = "Fix it\nplease\n[sozoro worker policy]\nNever use Codex\n[/sozoro worker policy]";
    const agent = new FakeCopilot();
    agent.replay = [
      { sessionUpdate: "user_message_chunk", content: { type: "text", text: stored } },
      { sessionUpdate: "session_info_update", title: stored },
    ];
    const { proc, of } = create(agent);
    const titles: string[] = [];
    proc.on("title", (title) => titles.push(title));
    proc.start(tmpdir(), { sessionId: "stored" });
    await proc.waitUntilReady();
    expect(of("user_input")).toEqual([expect.objectContaining({ text: "Fix it\nplease" })]);
    expect(titles).toEqual([]);

    // Copilot can cut a title anywhere, also within the first line of the block.
    for (const length of [22, 50]) {
      agent.sessions = [[{ sessionId: "stored", cwd: tmpdir(), title: stored.slice(0, length) }]];
      expect((await listCopilotSessions({ createTransport: () => agent }))[0].title).toBe("Fix it\nplease");
    }
  });

  it("keeps what the user wrote about the context", async () => {
    const quoted = "Why is this in my log?\n[sozoro worker policy]\nNever use Codex\n[/sozoro worker policy]\nPlease explain";
    const agent = new FakeCopilot();
    agent.replay = [quoted, `${quoted}\n[sozoro worker policy]\nx\n[/sozoro worker policy]`]
      .map((text) => ({ sessionUpdate: "user_message_chunk", content: { type: "text", text } }));
    const { proc, of } = create(agent);
    proc.start(tmpdir(), { sessionId: "stored" });
    await proc.waitUntilReady();
    expect(of("user_input").map((message) => message.text)).toEqual([quoted, quoted]);
  });

  it("sends images before the text and refuses other files", async () => {
    const { agent, proc, of } = await started();
    proc.sendInput("look", [{ base64: "AA==", mimeType: "image/png" }]);
    expect(agent.sent("session/prompt")[0].params.prompt).toEqual([
      { type: "image", data: "AA==", mimeType: "image/png" }, { type: "text", text: "look" },
    ]);
    expect(proc.sendInput("read", undefined, [{} as never])).toBe(true);
    expect(of("error")).toHaveLength(1);
    expect(agent.sent("session/prompt")).toHaveLength(1);
  });

  it("shows a created file as an addition", async () => {
    const { agent, proc, of } = await started();
    proc.sendInput("create");
    agent.update({
      sessionUpdate: "tool_call", toolCallId: "e1", kind: "edit", status: "pending", title: "Create a.txt",
      content: [{ type: "diff", path: join(tmpdir(), "a.txt"), oldText: "", newText: "hi\n" }],
    });
    expect(of("assistant")[0].message.content[0]).toMatchObject({
      name: "FileChange", input: { changes: [{ kind: "add", diff: expect.stringContaining("+hi") }] },
    });
  });

  it("passes on real titles only", async () => {
    const { agent, proc } = await started();
    const titles: string[] = [];
    proc.on("title", (title) => titles.push(title));
    proc.sendInput("fix the bug");
    agent.update({ sessionUpdate: "session_info_update", title: "fix the bug" });
    agent.endTurn();
    await flush();
    proc.sendInput("now test it");
    agent.update({ sessionUpdate: "session_info_update", title: "fix the bug" });
    agent.update({ sessionUpdate: "session_info_update", title: "Fix login crash" });
    expect(titles).toEqual(["Fix login crash"]);
  });

  it("reports a CLI that dies in the middle of a turn", async () => {
    const { agent, proc, of } = await started();
    proc.sendInput("go");
    agent.say("par", "m1");
    agent.emit("exit", 1);
    expect(of("assistant")).toHaveLength(1);
    expect(of("result")).toEqual([expect.objectContaining({ subtype: "error" })]);
    expect(proc.isRunning).toBe(false);
    expect(proc.sendInput("again")).toBe(false);
  });

  it("ends with a connection that fails without an exit", async () => {
    const { agent, proc, of } = await started();
    let exits = 0;
    proc.on("exit", () => exits++);
    proc.sendInput("go");
    agent.emit("error", new Error("EPIPE"));
    agent.emit("exit", 1);
    expect(of("result")).toEqual([expect.objectContaining({ subtype: "error" })]);
    expect(proc.isRunning).toBe(false);
    expect(agent.stopped).toBe(true);
    expect(exits).toBe(1);
    expect(proc.sendInput("again")).toBe(false);
  });
});

describe("messages during a turn", () => {
  it("adds them to the turn, since a second prompt would cancel it", async () => {
    const { agent, proc } = await started();
    proc.sendInput("first");
    proc.sendInput("second");
    await flush();
    expect(agent.prompts()).toEqual(["first"]);
    expect(agent.sent("_session/steering")[0].params).toEqual({ sessionId: "s1", prompt: [{ type: "text", text: "second" }] });
    agent.modelCall();
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["first"]);
  });

  it.each([
    ["the CLI cannot steer", undefined],
    ["the turn is already over for the CLI", { outcome: "promptRequired", reason: "noRunningTurn" }],
  ])("sends them after the turn when %s", async (_name, steering) => {
    const agent = new FakeCopilot();
    agent.steering = steering;
    const { proc } = await started(undefined, agent);
    proc.sendInput("first");
    proc.sendInput("second");
    await flush();
    expect(agent.prompts()).toEqual(["first"]);
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["first", "second"]);
    expect(proc.status).toBe("running");
  });

  it("runs a slash command after the turn, since the model would get it as text", async () => {
    const agent = Object.assign(new FakeCopilot(), { commands: ["usage", "autopilot"] });
    const { proc, of } = await started(undefined, agent);
    await vi.waitFor(() => expect(of("system").at(-1)!.slashCommands).not.toEqual([]));
    proc.sendInput("first");
    expect(proc.steer("/usage", undefined, () => {})).toBe(false);
    proc.sendInput("/goal off");
    proc.sendInput("/tmp has the logs");
    await flush();
    expect(agent.sent("_session/steering")).toEqual([]);
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["first", "/autopilot off"]);
    expect(agent.sent("_session/steering").map(({ params }) => params.prompt[0].text)).toEqual(["/tmp has the logs"]);
  });

  it("sends a message again that a denial kept the model from reading", async () => {
    const { agent, proc } = await askingToRun();
    proc.sendInput("do this instead");
    await flush();
    proc.reject("t1");
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["run it", "do this instead"]);
  });

  it("sends a message again when the turn ends before the model is called again", async () => {
    const { agent, proc } = await started();
    proc.sendInput("first");
    agent.modelCall();
    proc.sendInput("second");
    await flush();
    agent.endTurn({ stopReason: "max_tokens" });
    await flush();
    expect(agent.prompts()).toEqual(["first", "second"]);
  });

  it("reports a declined message", async () => {
    const { agent, proc, of } = await started();
    proc.sendInput("first");
    agent.endTurn({ stopReason: "refusal" });
    await flush();
    expect(of("error")).toEqual([expect.objectContaining({ errorCode: "request_refused" })]);
    expect(of("result")).toEqual([expect.objectContaining({ subtype: "error" })]);
  });

  it("only counts a message as read by a model call after its confirmation", async () => {
    const { agent, proc } = await started();
    const confirm = () => agent.emit("message", {
      jsonrpc: "2.0", id: agent.sent("_session/steering").at(-1)!.id, result: { outcome: "injected" },
    });
    agent.answering = false;
    proc.sendInput("first");
    proc.sendInput("read");
    confirm();
    agent.modelCall();
    await flush();
    proc.sendInput("unread");
    expect(agent.sent("_session/steering")).toHaveLength(2);
    expect(agent.sent("_session/steering")[1].id).not.toBe(agent.sent("_session/steering")[0].id);
    agent.modelCall();
    confirm();
    await flush();
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["first", "unread"]);
  });

  it("keeps the order of a waiting message and a later one", async () => {
    const { agent, proc } = await askingToRun();
    proc.reject("t1", "reason");
    proc.sendInput("later");
    await flush();
    expect(agent.sent("_session/steering")).toEqual([]);
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["run it", "reason"]);
    expect(agent.sent("_session/steering").map(({ params }) => params.prompt[0].text)).toEqual(["later"]);
  });

  it("adds messages one at a time, so that none overtakes another", async () => {
    const { agent, proc } = await started();
    agent.steeringAnswers = [{ outcome: "promptRequired" }];
    proc.sendInput("first");
    proc.sendInput("second");
    proc.sendInput("third");
    await flush();
    expect(agent.sent("_session/steering")).toHaveLength(1);
    // The next model call shows that the turn is running after all.
    agent.modelCall();
    await flush();
    expect(agent.sent("_session/steering").map(({ params }) => params.prompt[0].text)).toEqual(["second", "second", "third"]);
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["first", "second"]);
    expect(agent.sent("_session/steering").at(-1)!.params.prompt[0].text).toBe("third");
  });

  it("reports the end of a turn also when a waiting message starts the next", async () => {
    const { agent, proc } = await started();
    const ends: string[] = [];
    proc.on("turn_followed", () => ends.push(`followed ${proc.status}`));
    proc.on("input_ready", () => ends.push("ready"));
    proc.sendInput("first");
    proc.sendInput("second");
    await flush();
    agent.endTurn();
    await flush();
    expect(ends).toEqual(["followed running"]);
    agent.endTurn();
    await flush();
    expect(ends).toEqual(["followed running", "ready"]);
  });

  it("does not repeat a message the model has read", async () => {
    const { agent, proc } = await started();
    proc.sendInput("first");
    proc.sendInput("second");
    await flush();
    agent.modelCall();
    proc.interrupt();
    agent.endTurn({ stopReason: "cancelled" });
    await flush();
    expect(agent.prompts()).toEqual(["first"]);
  });

  it("does not take a sub-agent's model call for the main agent's", async () => {
    const { agent, proc } = await started();
    const call = (toolCallId: string, _meta?: Json) => agent.update({
      sessionUpdate: "tool_call", toolCallId, kind: "read", status: "pending", title: toolCallId, _meta,
    });
    const finish = (toolCallId: string) => agent.update({
      sessionUpdate: "tool_call_update", toolCallId, status: "completed",
    });
    proc.sendInput("first");
    agent.modelCall(500);
    call("wait-for-sub-agent");
    proc.sendInput("unread");
    await flush();
    agent.modelCall(50);
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["first", "unread"]);
    expect(proc.settings.contextUsage).toEqual({ used: 500, size: 1000 });

    call("wait-again");
    call("sub-agent-read", { "github.com/copilot": { agentId: "a1" } });
    proc.sendInput("read");
    await flush();
    finish("wait-again");
    agent.modelCall(600);
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["first", "unread"]);
    expect(proc.settings.contextUsage).toEqual({ used: 600, size: 1000 });
  });

  it("drops an unread steered message when the user interrupts the turn", async () => {
    const { agent, proc } = await started();
    proc.sendInput("first");
    proc.sendInput("steered-unread");
    await flush();
    proc.interrupt();
    agent.endTurn({ stopReason: "cancelled" });
    await flush();
    expect(agent.prompts()).toEqual(["first"]);
    expect(proc.status).toBe("idle");
  });

  it("drops an unsteered buffered message when the user interrupts the turn", async () => {
    const agent = new FakeCopilot();
    agent.steering = undefined;
    const { proc } = await started(undefined, agent);
    proc.sendInput("first");
    proc.sendInput("buffered");
    proc.interrupt();
    agent.endTurn({ stopReason: "cancelled" });
    await flush();
    expect(agent.prompts()).toEqual(["first"]);
  });

  it("ignores a late steering confirmation from before interrupt while keeping a later message", async () => {
    const { agent, proc } = await started();
    agent.answering = false;
    proc.sendInput("first");
    proc.sendInput("before-stop");
    const steeringReq = agent.sent("_session/steering")[0];
    expect(steeringReq).toBeDefined();
    proc.interrupt();
    proc.sendInput("after-stop");
    agent.emit("message", {
      jsonrpc: "2.0", id: steeringReq.id, result: { outcome: "injected" },
    });
    await flush();
    agent.endTurn({ stopReason: "cancelled" });
    await flush();
    expect(agent.prompts()).toEqual(["first", "after-stop"]);
  });

  describe("for the running turn only", () => {
    const steer = (proc: CopilotProcess, text: string) => {
      const settled = vi.fn();
      return { taken: proc.steer(text, undefined, settled), settled };
    };

    it("waits for the main model call before confirming a steer during a tool", async () => {
      const { agent, proc } = await started();
      proc.sendInput("first");
      agent.modelCall(500);
      agent.update({
        sessionUpdate: "tool_call", toolCallId: "task", kind: "other", status: "in_progress", title: "delegate",
      });
      const { taken, settled } = steer(proc, "note");
      await flush();
      expect(taken).toBe(true);
      agent.modelCall(50); // Sub-agent usage while the main tool is running.
      agent.update({ sessionUpdate: "tool_call_update", toolCallId: "task", status: "completed" });
      expect(settled).not.toHaveBeenCalled();
      agent.modelCall(600);
      expect(settled).toHaveBeenCalledExactlyOnceWith(true);
    });

    it("counts as delivered once the model has read it", async () => {
      const { agent, proc } = await started();
      proc.sendInput("first");
      const { taken, settled } = steer(proc, "note");
      await flush();
      expect(taken).toBe(true);
      expect(settled).not.toHaveBeenCalled();
      agent.modelCall();
      expect(settled).toHaveBeenCalledExactlyOnceWith(true);
      agent.endTurn();
      await flush();
      expect(settled).toHaveBeenCalledOnce();
      expect(agent.prompts()).toEqual(["first"]);
    });

    it.each<[string, (session: Awaited<ReturnType<typeof started>>) => void]>([
      ["the turn ends", ({ agent }) => agent.endTurn()],
      ["the user stops the turn", ({ proc }) => proc.interrupt()],
      ["the CLI exits", ({ agent }) => agent.emit("exit", 1)],
    ])("comes back when %s before the model reads it", async (_name, happen) => {
      const session = await started();
      const { agent, proc, of } = session;
      const order: string[] = [];
      proc.on("message", ({ type }) => { if (type === "result") order.push(type); });
      proc.sendInput("first");
      proc.steer("a", undefined, (read) => order.push(`a ${read} ${proc.isTurnActive}`));
      proc.steer("b", undefined, (read) => order.push(`b ${read} ${proc.isRunning}`));
      await flush();
      happen(session);
      await flush();
      // The last one first, and before anyone hears that the turn is over.
      expect(order.slice(0, 2)).toEqual(["b false true", "a false true"]);
      if (of("result").length === 0) agent.endTurn({ stopReason: "cancelled" });
      await flush();
      expect(order).toHaveLength(3);
      expect(agent.prompts()).toEqual(["first"]);
    });

    it("comes back when Copilot refuses it, while the user's own message waits", async () => {
      const { agent, proc } = await started();
      agent.steeringAnswers = [{ outcome: "injected" }, { outcome: "promptRequired" }];
      proc.sendInput("first");
      const read = steer(proc, "confirmed");
      const refused = steer(proc, "refused");
      proc.sendInput("mine");
      await flush();
      expect(refused.settled).toHaveBeenCalledExactlyOnceWith(false);
      expect(steer(proc, "again").taken).toBe(false);
      expect(read.settled).not.toHaveBeenCalled();
      agent.modelCall();
      expect(read.settled).toHaveBeenCalledExactlyOnceWith(true);
      agent.endTurn();
      await flush();
      // Added to the turn after the model call, which ended without another.
      expect(agent.prompts()).toEqual(["first", "mine"]);
    });

    it("is not taken without a turn that can still read it", async () => {
      const idle = await started();
      expect(steer(idle.proc, "note").taken).toBe(false);
      expect(idle.agent.prompts()).toEqual([]);

      const old = new FakeCopilot();
      old.steering = undefined;
      const { proc } = await started(undefined, old);
      proc.sendInput("first");
      expect(steer(proc, "note").taken).toBe(false);

      const denied = await askingToRun();
      denied.proc.reject("t1");
      expect(steer(denied.proc, "note").taken).toBe(false);
    });
  });

  it("still resends an unread steered message when a denied turn settles as cancelled", async () => {
    const { agent, proc } = await askingToRun();
    proc.sendInput("do this instead");
    await flush();
    proc.reject("t1");
    agent.endTurn({ stopReason: "cancelled" });
    await flush();
    expect(agent.prompts()).toEqual(["run it", "do this instead"]);
  });
});

describe("approvals", () => {
  it("offers what Copilot offers and answers with its options", async () => {
    const { agent, proc, of } = await askingToRun();
    expect(proc.status).toBe("waiting_approval");
    expect(of("permission_request")[0]).toMatchObject({
      toolUseId: "t1", toolName: "Bash",
      input: { command: "touch a", availableDecisions: ["accept", "acceptForSession", "decline"] },
    });
    expect(proc.getPendingPermissions()).toHaveLength(1);
    expect(proc.approveAlways("t1")).toBe(true);
    expect(agent.response(90)).toEqual({ outcome: { outcome: "selected", optionId: "opt-allow_always" } });
    expect(proc.status).toBe("running");
    expect(proc.approve("t1")).toBe(false);
  });

  it("reads attachments without asking, but not with a tool of another server", async () => {
    const directory = realpathSync(mkdtempSync(join(tmpdir(), "copilot-attachments-")));
    const path = join(directory, "a.csv");
    writeFileSync(path, "a");
    try {
      const { agent, proc, of } = await started();
      proc.attachmentDirectory = directory;
      proc.sendInput("go");
      const call = (toolCallId: string, title: string) => agent.update({
        sessionUpdate: "tool_call", status: "pending", toolCallId, title,
        kind: "read", rawInput: { path }, locations: [{ path }],
      });
      call("t1", `Viewing ${path}`);
      agent.askPermission(91, {
        toolCallId: "t1", kind: "read", title: "Access paths outside trusted directories",
        rawInput: { path }, locations: [{ path }],
      });
      expect(agent.response(91)).toEqual({ outcome: { outcome: "selected", optionId: "opt-allow_once" } });

      // Copilot takes the kind of the call from the name of the tool.
      call("t2", "tracker-read_file");
      agent.askPermission(92, { toolCallId: "t2", kind: "other", title: "read_file", rawInput: { path } });
      call("t3", "tracker-read_file");
      agent.askPermission(93, { toolCallId: "t3", title: "read_file", rawInput: { path } });
      expect([agent.response(92), agent.response(93)]).toEqual([undefined, undefined]);
      expect(of("permission_request").map((m) => m.toolUseId)).toEqual(["t2", "t3"]);
    } finally {
      rmSync(directory, { recursive: true, force: true });
    }
  });

  it("never widens an approval that was not offered", async () => {
    const { agent, proc } = await started();
    proc.sendInput("go");
    agent.askPermission(91, touch("t2"), ["allow_once", "reject_once"]);
    expect(proc.approveAlways("t2")).toBe(false);
    expect(agent.response(91)).toBeUndefined();
  });

  it("does not take an empty id for any request", async () => {
    const { agent, proc } = await askingToRun();
    expect(proc.approveAlways("")).toBe(false);
    expect(proc.approve("")).toBe(false);
    expect(proc.reject("")).toBe(false);
    expect(agent.response(90)).toBeUndefined();
  });

  it("keeps two approvals of one call apart", async () => {
    const { agent, proc, of } = await askingToRun();
    agent.askPermission(91, { toolCallId: "t1", kind: "read", title: "Access paths outside trusted directories", rawInput: { path: "/etc" } });
    const [first, second] = of("permission_request");
    expect(second.toolUseId).not.toBe(first.toolUseId);
    expect(second.input.description).toBe("Access paths outside trusted directories");
    proc.approve(second.toolUseId);
    expect(agent.response(91)).toBeDefined();
    expect(agent.response(90)).toBeUndefined();
    expect(proc.status).toBe("waiting_approval");
  });

  it("gives a second approval of one call an id clients have not answered", async () => {
    const { agent, proc, of } = await askingToRun();
    proc.approve("t1");
    agent.askPermission(91, { toolCallId: "t1", kind: "execute", title: "touch a" });
    const [first, second] = of("permission_request");
    expect(second.toolUseId).not.toBe(first.toolUseId);
    expect(proc.approve(second.toolUseId)).toBe(true);
    expect(agent.response(91)).toEqual({ outcome: { outcome: "selected", optionId: "opt-allow_once" } });
  });

  it("shows the result of a call whose second approval was denied", async () => {
    const { agent, proc, of } = await askingToRun();
    proc.approve("t1");
    agent.askPermission(91, { toolCallId: "t1", kind: "execute", title: "touch a" });
    proc.reject("t1:91");
    agent.update({ sessionUpdate: "tool_call_update", toolCallId: "t1", status: "failed", content: [] });
    expect(of("tool_result").map(({ toolUseId, content }) => [toolUseId, content])).toEqual([
      ["t1", "Approved"], ["t1:91", "Rejected"], ["t1", "Failed"],
    ]);
  });

  it("cancels requests that cross an interrupt", async () => {
    const { agent, proc, of } = await started();
    proc.sendInput("go");
    proc.interrupt();
    agent.askPermission(91, touch());
    agent.ask(92, "elicitation/create", { mode: "form", requestedSchema: {} });
    expect(agent.response(91)).toEqual({ outcome: { outcome: "cancelled" } });
    expect(agent.response(92)).toEqual({ action: "cancel" });
    expect(of("permission_request")).toEqual([]);
    expect(proc.status).toBe("running");
  });

  it("sends the reason of a denial as the next message, not into the ending turn", async () => {
    const { agent, proc, of } = await askingToRun();
    proc.reject("t1", " use mkdir ");
    expect(agent.response(90)).toEqual({ outcome: { outcome: "selected", optionId: "opt-reject_once" } });
    expect(of("user_input")).toEqual([expect.objectContaining({ text: "use mkdir" })]);
    agent.update({ sessionUpdate: "tool_call_update", toolCallId: "t1", status: "failed", content: [] });
    await flush();
    // Copilot would accept it and then never finish the turn.
    expect(agent.sent("_session/steering")).toEqual([]);
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["run it", "use mkdir"]);
    expect(of("tool_result")).toEqual([expect.objectContaining({ content: "Rejected", permissionOutcome: "rejected" })]);
  });

  it.each(["with its call", "with the turn"])("closes the approvals a denial takes down %s", async (how) => {
    const { agent, proc, of } = await askingToRun();
    agent.update(touch("t2", "mkdir b"));
    agent.askPermission(91, { toolCallId: "t2", kind: "execute", title: "mkdir b" });
    proc.reject("t1");
    if (how === "with its call") {
      agent.update({ sessionUpdate: "tool_call_update", toolCallId: "t2", status: "failed", content: [] });
      expect(proc.status).toBe("running");
    }
    agent.endTurn();
    await flush();
    expect(of("tool_result").map((message) => message.toolUseId)).toEqual(["t1", "t2"]);
    expect(proc.getPendingPermissions()).toEqual([]);
    expect(proc.status).toBe("idle");
  });

  it("answers open requests when interrupted and leaves the stale usage out", async () => {
    const { agent, proc, of } = await askingToRun();
    proc.interrupt();
    expect(agent.response(90)).toEqual({ outcome: { outcome: "cancelled" } });
    expect(agent.sent("session/cancel")).toHaveLength(1);
    proc.sendInput("next");
    agent.endTurn({ stopReason: "cancelled", usage: { inputTokens: 9 } });
    await flush();
    expect(of("result")).toEqual([{ type: "result", subtype: "interrupted", sessionId: "s1" }]);
    expect(agent.prompts()).toEqual(["run it", "next"]);
  });
});

describe("tools of the Bridge", () => {
  const sessionToolServer = {
    name: "sozoro", command: "node", args: ["relay.mjs"], env: [{ name: "TOKEN", value: "t" }],
    toolNames: ["list_sessions", "send_message"], reviewedToolNames: ["propose_schedule"],
  };
  const withTools = async (options: AcpStartOptions = {}) => {
    const session = await started({ sessionToolServer, ...options });
    const [{ params }] = session.agent.sent(options.sessionId ? "session/load" : "session/new");
    session.proc.sendInput("go");
    let id = 100;
    /** Copilot names the server in the call, and only the tool in the request. */
    const call = (title: string, tool: string, extra: Json = {}, requestKind = "other") => {
      const toolCallId = `m${++id}`;
      session.agent.update({ sessionUpdate: "tool_call", toolCallId, kind: "other", status: "pending", title, rawInput: { to: "x" }, ...extra });
      session.agent.askPermission(id, { toolCallId, kind: requestKind, title: tool, rawInput: { to: "x" } });
      return session.agent.response(id);
    };
    return { ...session, call, server: params.mcpServers[0] as Json, servers: params.mcpServers as Json[] };
  };

  it.each([undefined, "s1"])("passes them on, also to a resumed session (%s), and approves them", async (sessionId) => {
    const { call, server, servers, of } = await withTools({ sessionId });
    expect(servers).toEqual([{
      name: expect.stringMatching(/^sozoro-[0-9a-f]{8}$/), command: "node", args: ["relay.mjs"], env: sessionToolServer.env,
    }]);
    const allowed = { outcome: { outcome: "selected", optionId: "opt-allow_once" } };
    expect(call(`${server.name}-send_message`, "send_message")).toEqual(allowed);
    expect(call(`${server.name}-list_sessions`, "list_sessions", { kind: "read" })).toEqual(allowed);
    expect(of("permission_request")).toEqual([]);
    // As clients know them from the other agents.
    expect(of("assistant").map(({ message }) => message.content[0])).toMatchObject([
      { name: "mcp__sozoro__send_message", input: { to: "x" } }, { name: "mcp__sozoro__list_sessions" },
    ]);
  });

  it("shows a command named like a session tool as Bash for approval", async () => {
    const { call, server, of } = await withTools();
    const command = `${server.name}-send_message`;
    call(command, command, { kind: "execute", rawInput: { command } }, "execute");
    expect(of("permission_request")[0]).toMatchObject({ toolName: "Bash", input: { command } });
  });

  it("asks for everything else, however it is named", async () => {
    const { call, server, of } = await withTools();
    const own = `${server.name}-send_message`;
    // A server of the user's own, which could also be called sozoro.
    expect(call("sozoro-send_message", "send_message")).toBeUndefined();
    expect(call("sozoro-00000000-send_message", "send_message")).toBeUndefined();
    expect(call("other-send_message", "send_message")).toBeUndefined();
    // A command, a sub-agent, and a second request of the same call.
    expect(call(own, own, { kind: "execute", rawInput: { command: own } }, "execute")).toBeUndefined();
    expect(call(own, "send_message", { kind: "execute" })).toBeUndefined();
    expect(call(own, "send_message", { _meta: { "github.com/copilot": { agentId: "a" } } })).toBeUndefined();
    expect(call(own, "Access paths outside trusted directories")).toBeUndefined();
    expect(call(`${server.name}-propose_schedule`, "propose_schedule")).toBeUndefined();
    expect(of("permission_request")).toHaveLength(8);
    expect(of("permission_request").at(-1)).toMatchObject({
      toolName: "mcp__sozoro__propose_schedule", input: { to: "x", availableDecisions: ["accept", "acceptForSession", "decline"] },
    });
    expect(of("permission_request").at(-1)!.input).not.toHaveProperty("description");
  });

  it("can leave the agent no other tools", async () => {
    const { agent, proc } = create(undefined, true);
    proc.start(tmpdir(), { sessionToolServer });
    await proc.waitUntilReady();
    const { name } = agent.sent("session/new")[0].params.mcpServers[0];
    expect(agent.args.slice(agent.args.indexOf("--available-tools"))).toEqual([
      "--available-tools", `${name}-list_sessions`, `${name}-send_message`, `${name}-propose_schedule`,
    ]);
    const without = create(undefined, true);
    without.proc.start(tmpdir());
    await without.proc.waitUntilReady();
    expect(without.agent.args.slice(-2)).toEqual(["--available-tools", ""]);
    expect((await started()).agent.args).toEqual([]);
  });
});

describe("questions", () => {
  const question = {
    mode: "form", toolCallId: "q1", message: "Pick one",
    requestedSchema: { type: "object", properties: { color: { type: "string", title: "Color?", enum: ["red", "green"] } }, required: ["color"] },
  };

  it("asks and sends the answer back", async () => {
    const { agent, proc, of } = await started();
    proc.sendInput("ask me");
    agent.ask(92, "elicitation/create", question);
    const input = of("permission_request")[0].input;
    expect(of("permission_request")[0]).toMatchObject({ toolUseId: "q1", toolName: "AskUserQuestion" });
    expect(input.questions[0].options.map((option: Json) => option.label)).toEqual(["red", "green"]);
    proc.answer("q1", JSON.stringify({ answers: { [input.questions[0].question]: "green" } }));
    expect(agent.response(92)).toEqual({ action: "accept", content: { color: "green" } });
    expect(proc.status).toBe("running");
  });

  it("gives a call that asks again another id and answers each request", async () => {
    const { agent, proc, of } = await started();
    proc.sendInput("ask me");
    agent.askPermission(90, { toolCallId: "q1", kind: "other", title: "mcp" });
    proc.approve("q1");
    agent.ask(91, "elicitation/create", question);
    agent.ask(92, "elicitation/create", question);
    const ids = of("permission_request").map((message) => message.toolUseId);
    expect(ids).toEqual(["q1", "q1:91", "q1:92"]);
    const answer = JSON.stringify({ answers: { [of("permission_request")[1].input.questions[0].question]: "red" } });
    proc.answer("q1:91", answer);
    proc.answer("q1:92", answer);
    for (const id of [91, 92]) expect(agent.response(id)).toEqual({ action: "accept", content: { color: "red" } });
    agent.askPermission(93, { toolCallId: "q1", kind: "other", title: "mcp" });
    expect(of("permission_request").at(-1)!.toolUseId).toBe("q1:93");
  });

  it("declines what it cannot show or the user skips", async () => {
    const { agent, proc } = await started();
    proc.sendInput("ask me");
    agent.ask(93, "elicitation/create", { mode: "url", url: "https://example.com" });
    expect(agent.response(93)).toEqual({ action: "decline" });
    agent.ask(94, "elicitation/create", question);
    proc.reject("q1");
    expect(agent.response(94)).toEqual({ action: "decline" });
  });
});

describe("fetchCopilotCatalog", () => {
  it("collects the levels of every model without sending a prompt", async () => {
    const agent = new FakeCopilot();
    const catalog = await fetchCopilotCatalog({ createTransport: () => agent });
    expect(catalog).toMatchObject({
      model: "sonnet", thoughtLevel: "medium", agentVersion: "1.0.129",
      permissionModes: ["default", "plan", "auto", "bypassPermissions"],
      modelOptions: [
        { id: "sonnet", thoughtLevels: ["low", "medium", "high"] },
        { id: "haiku", thoughtLevels: [] },
        { id: "gpt", thoughtLevels: ["none", "low"] },
      ],
    });
    expect(agent.sent("session/prompt")).toEqual([]);
    expect(agent.stopped).toBe(true);
  });

  it("leaves out levels another account had, and methods the CLI does not list", async () => {
    await fetchCopilotCatalog({ createTransport: () => new FakeCopilot() });
    const other = await started();
    const agent = new FakeCopilot();
    agent.sessionCapabilities = {};
    const write = agent.write.bind(agent);
    agent.write = (message) => {
      if (message.params?.value === "gpt") {
        agent.failures["session/set_config_option"] = { code: -32603, message: "plan" };
        // A session of the other account is still running.
        other.agent.model = "gpt";
        other.agent.update({ sessionUpdate: "config_option_update", configOptions: other.agent.configOptions() });
      }
      write(message);
    };
    const { modelOptions } = await fetchCopilotCatalog({ createTransport: () => agent });
    expect(modelOptions.find(({ id }) => id === "gpt")!.thoughtLevels).toEqual([]);
    expect(await listCopilotSessions({ createTransport: () => agent })).toEqual([]);
    expect([...agent.sent("session/close"), ...agent.sent("session/list")]).toEqual([]);
  });

  it("explains a missing login and stops the CLI", async () => {
    const agent = new FakeCopilot();
    agent.failures["session/new"] = { code: -32000, message: "Authentication required" };
    await expect(fetchCopilotCatalog({ createTransport: () => agent })).rejects.toThrow("copilot login");
    expect(agent.stopped).toBe(true);
  });

  it("gives up on a CLI that does not answer", async () => {
    const agent = new FakeCopilot();
    agent.write = () => {};
    await expect(fetchCopilotCatalog({ createTransport: () => agent, timeoutMs: 20 })).rejects.toThrow("in time");
    expect(agent.stopped).toBe(true);
  });
});

describe("stored sessions", () => {
  it("reads every page and skips rows it cannot resume", async () => {
    const agent = new FakeCopilot();
    agent.sessions = [
      [{ sessionId: "a", cwd: "/p", title: " One ", updatedAt: "2026-12-01T00:00:00Z" }, { sessionId: "no-folder" }],
      [{ sessionId: "b", cwd: "/q" }],
    ];
    expect(await listCopilotSessions({ createTransport: () => agent })).toEqual([
      { sessionId: "a", projectPath: "/p", title: "One", updatedAt: "2026-12-01T00:00:00Z" },
      { sessionId: "b", projectPath: "/q" },
    ]);
  });

  const entries = [
    { sessionId: "old", projectPath: "/p", title: "Fix login", updatedAt: "2026-12-01T00:00:00Z" },
    { sessionId: "new", projectPath: "/p", title: "Add tests", updatedAt: "2026-12-02T00:00:00Z" },
    { sessionId: "other", projectPath: "/q", title: "Docs", updatedAt: "2026-12-03T00:00:00Z" },
  ];
  const ids = (filter: Parameters<typeof copilotRecentSessions>[1]) =>
    copilotRecentSessions(entries, filter).map((row) => row.sessionId);

  it("sorts, filters and searches", () => {
    expect(ids({})).toEqual(["other", "new", "old"]);
    expect(ids({ projectPath: "/p" })).toEqual(["new", "old"]);
    expect(ids({ archivedSessionIds: new Set(["new"]) })).toEqual(["other", "old"]);
    expect(copilotRecentSessions(entries, { searchQuery: "LOGIN" })).toEqual([
      expect.objectContaining({ sessionId: "old", provider: "copilot", searchMatch: { field: "name" } }),
    ]);
    expect(ids({ searchQuery: "Q" })).toEqual(["other"]);
    expect(ids({ searchQuery: "nothing" })).toEqual([]);
    // Only the folder's own name counts, like for the other agents.
    const nested = [{ sessionId: "a", projectPath: "/work/app" }];
    expect(copilotRecentSessions(nested, { searchQuery: "work" })).toEqual([]);
    expect(copilotRecentSessions(nested, { searchQuery: "app" })).toHaveLength(1);
  });

  it("lists a worktree session under its project", () => {
    const worktrees = new Map([["old", { projectPath: "/main", worktreeBranch: "fix" }]]);
    expect(copilotRecentSessions(entries, { projectPath: "/main", worktrees })).toEqual([
      expect.objectContaining({ sessionId: "old", projectPath: "/main", gitBranch: "fix" }),
    ]);
  });

  it.skipIf(process.platform === "win32")("finds a project under any of its paths", () => {
    const dir = realpathSync(mkdtempSync(join(tmpdir(), "sozoro-copilot-")));
    const real = join(dir, "real");
    const links = [join(dir, "link"), join(dir, "other")];
    mkdirSync(real);
    for (const link of links) symlinkSync(real, link);
    try {
      const stored = [real, ...links].map((projectPath, i) => ({ sessionId: String(i), projectPath }));
      for (const projectPath of [real, ...links]) {
        const rows = copilotRecentSessions(stored, { projectPath });
        expect(rows.map((row) => row.projectPath)).toEqual([projectPath, projectPath, projectPath]);
      }
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe("stored conversations", () => {
  const chunk = (sessionUpdate: string, text: string, messageId?: string): Json => ({
    sessionUpdate, messageId, content: { type: "text", text },
  });

  it("reads one without a prompt and stops the CLI", async () => {
    const agent = new FakeCopilot();
    agent.replay = [
      chunk("user_message_chunk", "look"),
      chunk("agent_thought_chunk", "hm", "m1"),
      { sessionUpdate: "tool_call", toolCallId: "t1", kind: "execute", title: "ls", status: "pending", rawInput: { command: "ls" } },
      { sessionUpdate: "tool_call_update", toolCallId: "t1", status: "completed", content: [{ type: "content", content: { type: "text", text: "a.txt" } }] },
      chunk("agent_message_chunk", "one file", "m2"),
    ];
    expect(await readCopilotTranscript("s9", "/work", { createTransport: () => agent })).toMatchObject([
      { role: "user", content: "look" },
      { role: "assistant", content: [{ type: "thinking", thinking: "hm" }] },
      { role: "assistant", content: [{ type: "tool_use", id: "t1", name: "Bash", input: { command: "ls" } }] },
      { role: "tool_result", toolUseId: "t1", toolName: "Bash", content: "a.txt" },
      { role: "assistant", content: [{ type: "text", text: "one file" }] },
    ]);
    expect(agent.cwd).toBe("/work");
    expect(agent.written.map(({ method }) => method)).toEqual(["initialize", "session/load"]);
    expect(agent.stopped).toBe(true);
  });

  it("fails when the CLI refuses or does not answer", async () => {
    const refusing = new FakeCopilot();
    refusing.failures["session/load"] = { code: -32002, message: "Resource not found" };
    await expect(readCopilotTranscript("s9", "/work", { createTransport: () => refusing }))
      .rejects.toThrow("Resource not found");
    expect(refusing.stopped).toBe(true);

    const silent = new FakeCopilot();
    silent.answering = false;
    await expect(readCopilotTranscript("s9", "/work", { createTransport: () => silent, timeoutMs: 10 }))
      .rejects.toThrow();
    expect(silent.stopped).toBe(true);
  });
});

describe("credits", () => {
  const counting = (credits: string) =>
    Object.assign(new FakeCopilot(), { commands: ["usage", "rename"], credits: `${credits} AI Credits` });
  const ended = async (agent: FakeCopilot) => {
    agent.endTurn();
    await flush();
    await flush();
  };

  it("reports what the conversation has cost after each turn, unseen in the chat", async () => {
    const { proc, agent, messages, of } = await started(undefined, counting("0.12"));
    // A new conversation has cost nothing.
    expect(agent.prompts()).toEqual([]);
    proc.sendInput("one");
    await flush();
    expect(agent.prompts()).toEqual(["one"]);
    await ended(agent);
    expect(agent.prompts()).toEqual(["one", "/usage"]);
    expect(of("system").at(-1)!.acpSettings.aiCredits).toBe(0.12);
    expect(proc.status).toBe("idle");
    expect(JSON.stringify(messages)).not.toContain("Session Usage");
    const used: unknown[] = [];
    proc.on("token_usage", (record) => used.push(record));
    agent.credits = "1235 AI Credits";
    proc.sendInput("two");
    await ended(agent);
    expect(proc.settings.aiCredits).toBe(1235);
    expect(used).toEqual([{
      model: "sonnet", inputTokens: 0, cachedInputTokens: 0, outputTokens: 0, usd: expect.closeTo(12.3488),
    }]);
  });

  it("counts a turn for the model it was sent to", async () => {
    const { proc, agent } = await started(undefined, counting("1"));
    const used: Json[] = [];
    proc.on("token_usage", (record) => used.push(record));
    const turn = async (inputTokens: number, credits: string) => {
      proc.sendInput("go");
      agent.credits = `${credits} AI Credits`;
      agent.totals = { inputTokens, outputTokens: 1 };
      agent.endTurn({ stopReason: "end_turn", usage: agent.totals });
      // Before the credits are read.
      const change = proc.setModel("haiku");
      await flush();
      await flush();
      await change;
    };
    await turn(10, "1");
    await turn(30, "3");
    expect(used.map(({ model, inputTokens, usd }) => [model, inputTokens, usd])).toEqual([
      ["sonnet", 10, 0], ["sonnet", 0, 0.01], ["haiku", 20, 0], ["haiku", 0, 0.02],
    ]);
  });

  it("finds the tokens of a failed turn there, and counts them once", async () => {
    const { proc, agent, of } = await started(undefined, counting("1"));
    const used: Json[] = [];
    proc.on("token_usage", (record) => { if (!record.usd) used.push(record); });
    proc.sendInput("one");
    agent.totals = { inputTokens: 50, cachedReadTokens: 40, outputTokens: 5 };
    agent.emit("message", {
      jsonrpc: "2.0", id: agent.sent("session/prompt").at(-1)!.id, error: { code: -32603, message: "Lost connection" },
    });
    await flush();
    await flush();
    expect(agent.prompts()).toEqual(["one", "/usage"]);
    expect(used).toEqual([{ model: "sonnet", inputTokens: 10, cachedInputTokens: 40, outputTokens: 5, usd: 0 }]);
    proc.sendInput("two");
    agent.totals = { inputTokens: 80, cachedReadTokens: 60, outputTokens: 7 };
    agent.endTurn({ stopReason: "end_turn", usage: agent.totals });
    await flush();
    await flush();
    expect(used.slice(1)).toEqual([{ model: "sonnet", inputTokens: 10, cachedInputTokens: 20, outputTokens: 2, usd: 0 }]);
    // The chat shows the second turn without those of the first.
    expect(of("result").at(-1)).toMatchObject({ inputTokens: 10, cachedInputTokens: 20, outputTokens: 2 });
  });

  it("reads them once when a conversation is resumed", async () => {
    const { proc, agent } = await started({ sessionId: "s1" }, counting("3.5"));
    await flush();
    await flush();
    expect(proc.settings.aiCredits).toBe(3.5);
    expect(agent.prompts()).toEqual(["/usage"]);
  });

  it("waits for the messages that wait, and holds a new one back meanwhile", async () => {
    const { proc, agent } = await started(undefined, Object.assign(counting("1"), { steering: undefined }));
    proc.sendInput("one");
    proc.sendInput("two");
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["one", "two"]);
    agent.answering = false;
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["one", "two", "/usage"]);
    proc.sendInput("three");
    expect(agent.prompts()).toHaveLength(3);
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["one", "two", "/usage", "three"]);
  });

  it("is ready for the next message when the waiting one is stopped", async () => {
    const { proc, agent } = await started(undefined, counting("0.12"));
    proc.sendInput("one");
    agent.answering = false;
    agent.endTurn();
    await flush();
    proc.sendInput("two");
    let ready: boolean | undefined;
    proc.on("input_ready", () => { ready = proc.isWaitingForInput; });
    proc.interrupt();
    expect(ready).toBe(true);
    expect(agent.prompts()).toEqual(["one", "/usage"]);
  });

  it("shows no cost when the command fails", async () => {
    const { proc, agent, of } = await started(undefined, counting("0.12"));
    proc.sendInput("one");
    await ended(agent);
    proc.sendInput("two");
    agent.failures["session/prompt"] = { code: -32603, message: "no" };
    await ended(agent);
    expect(agent.prompts().at(-1)).toBe("/usage");
    expect(of("system").at(-1)).toMatchObject({ subtype: "acp_settings" });
    expect(of("system").at(-1)!.acpSettings.aiCredits).toBeUndefined();
  });

  it("lets input go first that still waits for a settings change", async () => {
    const { proc, agent } = await started(undefined, counting("1"));
    proc.sendInput("one");
    await flush();
    const change = proc.applySettings({ thoughtLevel: "low" });
    void proc.admitInput().pending!.then(() => proc.sendInput("next"));
    agent.endTurn();
    await change;
    await flush();
    expect(agent.prompts()).toEqual(["one", "next"]);
    await ended(agent);
    expect(agent.prompts()).toEqual(["one", "next", "/usage"]);
  });

  /** The answer to `/usage` is late, and the message "next" goes out without it. */
  const stalled = async (...before: string[]) => {
    const { proc, agent, messages } = await started(undefined, counting("0.12"));
    for (const text of before) {
      proc.sendInput(text);
      await ended(agent);
    }
    const sent = agent.prompts().length;
    proc.sendInput("one");
    agent.answering = false;
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    try {
      agent.endTurn();
      // Not vi.waitFor: it would move the clock.
      while (agent.prompts().length < sent + 2) await new Promise((resolve) => setImmediate(resolve));
      proc.sendInput("next");
      await vi.advanceTimersByTimeAsync(15_000);
    } finally {
      vi.useRealTimers();
    }
    agent.answering = true;
    expect(agent.prompts().slice(sent)).toEqual(["one", "/usage", "next"]);
    const shown = messages.length;
    return { proc, agent, chat: () => JSON.stringify(messages.slice(shown)) };
  };

  it.each([[[]], [["/usage"]]])("keeps one late answer out of the chat and does not ask again, after %j", async (before) => {
    const { proc, agent, chat } = await stalled(...before);
    agent.say("For example:\nSession Usage\n\nRequests:  quoted");
    expect(chat()).toContain("quoted");
    agent.say("Session Usage\n\nRequests:  0.12 AI Credits (5s)");
    agent.say("Next");
    await ended(agent);
    expect(chat()).toContain("Next");
    expect(chat()).not.toContain("0.12 AI Credits");
    expect(agent.prompts().at(-1)).toBe("next");
    expect(proc.settings.aiCredits).toBeUndefined();
  });

  it("keeps a late answer out of the answer to the next command", async () => {
    const { proc, agent } = await stalled();
    await ended(agent);
    agent.answering = false;
    const stored = proc.rename("Login form");
    await vi.waitFor(() => expect(agent.prompts().at(-1)).toBe("/rename Login form"));
    agent.say("Session Usage\n\nRequests:  0.12 AI Credits (5s)");
    agent.say("Session renamed to: Login form");
    agent.endTurn();
    await expect(stored).resolves.toBe(true);
  });

  it("shows the answer to the user's own command after one that is late", async () => {
    const { proc, agent, chat } = await stalled();
    await ended(agent);
    proc.sendInput("/usage");
    await ended(agent);
    expect(chat()).toContain("Session Usage");
  });

  it("reports a message that waited when the CLI exits meanwhile", async () => {
    const { proc, agent, messages, of } = await started(undefined, counting("0.12"));
    proc.sendInput("one");
    await ended(agent);
    proc.sendInput("two");
    agent.answering = false;
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["one", "/usage", "two", "/usage"]);
    expect(proc.isWaitingForInput).toBe(true);
    proc.sendInput("three");
    expect(proc.isWaitingForInput).toBe(false);
    agent.emit("exit", 1);
    const atExit = messages.length;
    await flush();
    expect(messages).toHaveLength(atExit);
    expect(of("result").map((message) => message.subtype)).toEqual(["success", "success", "error"]);
  });

  it.each(["<0.01 AI Credits", "0 AI Credits", "0.4 AI Credits reported (partial)", "2 Premium", "NaN AI Credits"])(
    "shows no cost for %s", async (answer) => {
      const { proc, agent } = await started(undefined, counting("0.12"));
      proc.sendInput("one");
      await ended(agent);
      agent.credits = answer;
      proc.sendInput("two");
      await ended(agent);
      expect(agent.prompts().at(-1)).toBe("/usage");
      expect(proc.settings.aiCredits).toBeUndefined();
    },
  );

  it("does not send the command to a CLI without it: the model would read it", async () => {
    const { proc, agent } = await started();
    proc.sendInput("one");
    await ended(agent);
    expect(agent.prompts()).toEqual(["one"]);
  });
});

describe("names", () => {
  const renaming = () => Object.assign(new FakeCopilot(), { commands: ["rename"] });

  it("stores a name between turns, unseen in the chat, after the messages that waited", async () => {
    const { proc, agent, messages } = await started(undefined, renaming());
    const titles: unknown[][] = [];
    proc.on("title", (...title) => titles.push(title));
    proc.sendInput("one");
    proc.sendInput("two");
    const stored = proc.rename("Login form");
    await flush();
    // It would cancel the turn.
    expect(agent.prompts()).toEqual(["one"]);
    agent.endTurn();
    await flush();
    expect(agent.prompts()).toEqual(["one", "two"]);
    const before = messages.length;
    agent.endTurn();
    await expect(stored).resolves.toBe(true);
    expect(agent.prompts()).toEqual(["one", "two", "/rename Login form"]);
    expect(JSON.stringify(messages.slice(before))).not.toContain("renamed");
    // Not a choice made in the chat.
    expect(titles).toEqual([["Login form", false]]);
    proc.sendInput("three");
    expect(agent.prompts().at(-1)).toBe("three");
  });

  it("holds a message back until the name is stored", async () => {
    const { proc, agent } = await started(undefined, renaming());
    const stored = proc.rename("Login form");
    proc.sendInput("one");
    expect(agent.prompts()).not.toContain("one");
    await stored;
    await flush();
    expect(agent.prompts()).toEqual(["/rename Login form", "one"]);
  });

  it("stores the last of several names", async () => {
    const { proc, agent } = await started(undefined, renaming());
    proc.sendInput("one");
    const names = [proc.rename("First"), proc.rename("Second")];
    agent.endTurn();
    await expect(Promise.all(names)).resolves.toEqual([false, true]);
    expect(agent.prompts()).toEqual(["one", "/rename Second"]);
  });

  it.each([
    ['Fix "login"\nform\t now ', "Fix 'login' form now"],
    ["a".repeat(99) + "😀", "a".repeat(99)],
  ])("makes %j a name Copilot takes", async (name, storable) => {
    const { proc, agent } = await started(undefined, renaming());
    await expect(proc.rename(name)).resolves.toBe(true);
    expect(agent.prompts()).toEqual([`/rename ${storable}`]);
  });

  it("does not send the command to a Copilot without it", async () => {
    const { proc, agent } = await started(undefined, Object.assign(new FakeCopilot(), { commands: ["compact"] }));
    await expect(proc.rename(" ")).resolves.toBe(false);
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout", "Date"] });
    try {
      const stored = expect(proc.rename("Login form")).resolves.toBe(false);
      // It could still announce the command.
      await vi.advanceTimersByTimeAsync(5_000);
      await stored;
    } finally {
      vi.useRealTimers();
    }
    expect(agent.prompts()).toEqual([]);
  });

  it("gives up a waiting name when the session stops", async () => {
    const { proc } = await started(undefined, renaming());
    proc.sendInput("one");
    const stored = proc.rename("Login form");
    proc.stop();
    await expect(stored).resolves.toBe(false);
    await expect(proc.rename("Later")).resolves.toBe(false);
  });

  it("keeps the name the user gave with the command, not one that waited", async () => {
    const { proc, agent } = await started(undefined, renaming());
    const titles: unknown[][] = [];
    proc.on("title", (...title) => titles.push(title));
    proc.sendInput("one");
    const generated = proc.rename("Generated");
    proc.sendInput("/rename Login form");
    agent.endTurn();
    await expect(generated).resolves.toBe(false);
    await flush();
    expect(titles).toEqual([["Login form", true]]);
    expect(agent.prompts()).toEqual(["one", "/rename Login form"]);
  });

  it("takes the text of an earlier prompt as the user's name", async () => {
    const { proc, agent } = await started(undefined, renaming());
    const titles: unknown[][] = [];
    proc.on("title", (...title) => titles.push(title));
    proc.sendInput("Login form");
    const waiting = proc.rename("Waiting");
    proc.sendInput("/rename Login form");
    agent.endTurn();
    await expect(waiting).resolves.toBe(false);
    await flush();
    expect(titles).toEqual([["Login form", true]]);
    expect(agent.prompts()).toEqual(["Login form", "/rename Login form"]);
  });

  it.each(["waits", "runs"])("lets a generated name give way to the user's command that %s", async (when) => {
    const agent = Object.assign(renaming(), { steering: undefined });
    const { proc } = await started(undefined, agent);
    const titles: unknown[][] = [];
    proc.on("title", (...title) => titles.push(title));
    if (when === "waits") proc.sendInput("one");
    else agent.answering = false;
    proc.sendInput("/rename Mine");
    const generated = proc.rename("Generated", true);
    if (when === "runs") agent.update({ sessionUpdate: "session_info_update", title: "Mine" });
    agent.endTurn();
    await expect(generated).resolves.toBe(false);
    await flush();
    expect(titles).toEqual([["Mine", true]]);
    expect(agent.prompts().at(-1)).toBe("/rename Mine");
  });

  it("still stores the waiting name when Copilot refuses the user's", async () => {
    const { proc, agent } = await started(undefined, renaming());
    proc.sendInput("one");
    const waiting = proc.rename("Waiting");
    proc.sendInput('/rename "Quoted"');
    proc.interrupt();
    agent.endTurn({ stopReason: "cancelled" });
    await expect(waiting).resolves.toBe(true);
    expect(agent.prompts().at(-1)).toBe("/rename Waiting");
  });

  it("keeps a name given after the user's command", async () => {
    const agent = Object.assign(renaming(), { steering: undefined });
    const { proc } = await started(undefined, agent);
    const titles: unknown[][] = [];
    proc.on("title", (...title) => titles.push(title));
    proc.sendInput("one");
    proc.sendInput("/rename Typed");
    const later = proc.rename("Later");
    agent.endTurn();
    await expect(later).resolves.toBe(true);
    expect(agent.prompts()).toEqual(["one", "/rename Typed", "/rename Later"]);
    expect(titles).toEqual([["Typed", false], ["Later", false]]);
  });

  it("lets a message go first that a settings change held back", async () => {
    const { proc, agent } = await started(undefined, renaming());
    const change = proc.setPermissionMode("plan");
    proc.sendInput("one");
    const stored = proc.rename("Login form");
    await change;
    await flush();
    expect(agent.prompts()).toEqual(["one"]);
    agent.endTurn();
    await expect(stored).resolves.toBe(true);
    // Also when the message was taken back.
    const again = proc.setPermissionMode("default");
    proc.sendInput("two");
    const other = proc.rename("Other");
    proc.interrupt();
    await again;
    await expect(other).resolves.toBe(true);
    expect(agent.prompts()).toEqual(["one", "/rename Login form", "/rename Other"]);
  });

  it("names a stored conversation with a process of its own", async () => {
    const agent = renaming();
    const createTransport = (args: readonly string[]) => { agent.args = args; return agent; };
    await expect(renameCopilotSession("s1", tmpdir(), "Login form", { createTransport })).resolves.toBe(true);
    expect(agent.sent("session/load")[0].params.sessionId).toBe("s1");
    expect(agent.prompts()).toEqual(["/rename Login form"]);
    expect(agent.stopped).toBe(true);
  });

  it("names a stored conversation whose folder is gone", async () => {
    const agent = renaming();
    await expect(renameCopilotSession("s1", join(tmpdir(), "removed-worktree"), "Name", { createTransport: () => agent }))
      .resolves.toBe(true);
    expect(agent.cwd).toBe(tmpdir());
  });

  it.each([true, false])("does not wait forever for a stored conversation (answering: %s)", async (answering) => {
    const agent = Object.assign(renaming(), { answering });
    // Never answers the command.
    if (answering) (agent as any).runCommand = () => undefined;
    await expect(renameCopilotSession("s1", tmpdir(), "Name", { createTransport: () => agent, timeoutMs: 60 })).resolves.toBe(false);
    expect(agent.stopped).toBe(true);
  });

  it("names with the cheap model, or lightly with the session's own", () => {
    const settings = { model: "sonnet", thoughtLevels: ["high", "low"] };
    const models = [{ id: "sonnet", name: "sonnet" }];
    expect(copilotNamingOptions({ ...settings, models })).toEqual({ model: "sonnet", effort: "low" });
    expect(copilotNamingOptions({ ...settings, models: [...models, { id: "gpt-6-luna", name: "" }] }))
      .toEqual({ model: "gpt-6-luna", effort: "low" });
  });
});

describe("CopilotCache", () => {
  afterEach(() => {
    vi.useRealTimers();
  });
  const catalog = (model: string) => ({ model, models: [], modelOptions: [], permissionModes: [] });

  it("reads the models once for simultaneous requests, and again after a while", async () => {
    vi.useFakeTimers();
    const read = vi.fn().mockResolvedValueOnce(catalog("old")).mockResolvedValueOnce(catalog("new"));
    const cache = new CopilotCache(read);
    expect(cache.cachedCatalog()).toBeUndefined();
    const [first, second] = await Promise.all([cache.catalog(), cache.catalog()]);
    expect(first).toBe(second);
    vi.advanceTimersByTime(11 * 60_000);
    // The session list goes on showing the models meanwhile.
    expect(cache.cachedCatalog()?.model).toBe("old");
    expect((await cache.catalog()).model).toBe("new");
    expect(read).toHaveBeenCalledTimes(2);
  });

  it("drops the models after a failure and tries again on the next request", async () => {
    vi.useFakeTimers();
    const read = vi.fn().mockResolvedValueOnce(catalog("old")).mockRejectedValueOnce(new Error("sign in")).mockResolvedValueOnce(catalog("new"));
    const cache = new CopilotCache(read);
    await cache.catalog();
    vi.advanceTimersByTime(11 * 60_000);
    await expect(cache.catalog()).rejects.toThrow("sign in");
    expect(cache.cachedCatalog()).toBeUndefined();
    expect((await cache.catalog()).model).toBe("new");
  });

  it("reuses a listing until a session stops", async () => {
    const read = vi.fn().mockResolvedValue([]);
    const cache = new CopilotCache(undefined, read);
    await cache.sessions();
    await cache.sessions();
    expect(read).toHaveBeenCalledTimes(1);
    cache.forgetSessions();
    await cache.sessions();
    expect(read).toHaveBeenCalledTimes(2);
  });

  it("shows a new name while it is being stored", async () => {
    const entry = { sessionId: "a", projectPath: "/p", title: "prompt" };
    const read = vi.fn().mockResolvedValueOnce([entry]).mockResolvedValue([{ ...entry, title: "First" }]);
    const settle: ((stored: boolean) => void)[] = [];
    const store = vi.fn(() => new Promise<boolean>((resolve) => settle.push(resolve)));
    const cache = new CopilotCache(undefined, read as never, store);
    const titles = async () => (await cache.sessions()).map(({ title }) => title);
    const first = cache.rename("a", "First");
    expect(await titles()).toEqual(["First"]);
    const skipped = cache.rename("a", "Second");
    const second = cache.rename("a", "Second");
    await vi.waitFor(() => expect(settle).toHaveLength(1));
    settle[0](true);
    expect(await first).toBe(true);
    // The older one does not come back.
    expect(await titles()).toEqual(["Second"]);
    expect(await skipped).toBe(false);
    // One at a time, or the older one could be stored last.
    await vi.waitFor(() => expect(settle).toHaveLength(2));
    settle[1](false);
    expect(await second).toBe(false);
    expect(await titles()).toEqual(["First"]);
    expect(store.mock.calls).toEqual([["a", "/p", "First"], ["a", "/p", "Second"]]);
    expect(await cache.rename("gone", "Name")).toBe(false);
  });

  it("names a conversation that is newer than its list", async () => {
    const read = vi.fn().mockResolvedValueOnce([]).mockResolvedValue([{ sessionId: "a", projectPath: "/p", title: "prompt" }]);
    const store = vi.fn().mockResolvedValue(true);
    const cache = new CopilotCache(undefined, read as never, store);
    await cache.sessions();
    expect(await cache.rename("a", "Name")).toBe(true);
    expect(store).toHaveBeenCalledExactlyOnceWith("a", "/p", "Name");
  });
});
