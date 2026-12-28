import { describe, expect, it } from "vitest";
import {
  acpModeFromPermissionMode,
  buildAcpMediaAttachmentBlock,
  buildModelOptions,
  buildUnifiedDiff,
  cleanCommandOutput,
  describeAcpTool,
  elicitationContentFromAnswer,
  elicitationFieldsFromSchema,
  fileChangesFromContent,
  imageBlocksFromToolContent,
  parseAcpConfigOptions,
  parseAcpSessionState,
  permissionModeFromAcpMode,
  sanitizeMediaAttachmentName,
  textFromToolContent,
} from "./acp-protocol.js";

describe("parseAcpSessionState", () => {
  it("reads model and mode ids without requiring metadata or config selectors", () => {
    expect(parseAcpSessionState({
      sessionId: "session-1",
      models: {
        currentModelId: "small",
        availableModels: [{ modelId: "small", name: "Small" }, { modelId: "large" }],
      },
      modes: {
        currentModeId: "accept-edits",
        availableModes: [{ id: "default" }, { id: "accept-edits" }, { id: "unmapped" }],
      },
    })).toEqual({
      model: "small",
      models: [{ id: "small", name: "Small" }, { id: "large", name: "large" }],
      permissionMode: "acceptEdits",
      permissionModes: ["default", "acceptEdits"],
    });
  });

  it("reads grouped model selectors and agent-defined modes from configOptions alone", () => {
    const state = parseAcpSessionState({
      configOptions: [
        {
          id: "engine", category: "model", type: "select", currentValue: "fast",
          options: [
            { group: "local", name: "Local", options: [{ value: "fast", name: "Fast" }] },
            { group: "remote", name: "Remote", options: [{ value: "balanced", name: "Balanced" }] },
          ],
        },
        {
          id: "effort", category: "thought_level", type: "select", currentValue: "medium",
          options: [{ value: "low" }, { value: "medium" }],
        },
        {
          id: "workflow", category: "mode", type: "select", currentValue: "ask",
          options: [{ value: "ask" }, { value: "design" }, { value: "unsupported" }],
        },
      ],
      _meta: { vendor: { tier: { name: "Unrelated" } } },
    }, { modeMap: { ask: "default", design: "plan" } });
    expect(state).toEqual({
      models: [],
      config: {
        baseModel: "fast",
        baseModels: [{ id: "fast", name: "Fast" }, { id: "balanced", name: "Balanced" }],
        thoughtLevel: "medium",
        thoughtLevels: ["low", "medium"],
      },
      permissionMode: "default",
      permissionModes: ["default", "plan"],
    });
  });

  it("keeps dedicated mode lists authoritative for session/set_mode clients", () => {
    const session = {
      modes: { currentModeId: "default", availableModes: [{ id: "default" }] },
      configOptions: [{ id: "mode", currentValue: "auto", options: [{ value: "auto" }] }],
    };
    expect(parseAcpSessionState(session)).toMatchObject({
      permissionMode: "auto", permissionModes: ["auto"],
    });
    expect(parseAcpSessionState(session, { useModeConfig: false })).toMatchObject({
      permissionMode: "default", permissionModes: ["default"],
    });
  });

  it("ignores malformed entries and unrelated settings", () => {
    expect(parseAcpSessionState({
      models: { availableModels: [null, [], {}, { modelId: 1 }] },
      modes: { currentModeId: "toString", availableModes: [null, { id: "constructor" }] },
      configOptions: [{ id: "theme", type: "select" }],
    })).toEqual({ models: [], permissionModes: [] });
    expect(parseAcpConfigOptions([{ id: "model", type: "boolean" }])).toBeUndefined();
    expect(parseAcpConfigOptions(null)).toBeUndefined();
  });
});

describe("buildModelOptions", () => {
  it("orders recognized levels within a family without guessing from unrelated model suffixes", () => {
    const baseModels = [{ id: "engine", name: "Engine" }, { id: "plain", name: "Plain" }];
    const variants = ["engine-high", "engine-v2", "engine-low", "plain"].map((id) => ({ id, name: id }));
    expect(buildModelOptions(baseModels, variants)).toEqual([
      { ...baseModels[0], thoughtLevels: ["low", "high"] },
      { ...baseModels[1], thoughtLevels: [] },
    ]);
  });
});

describe("permissionModeFromAcpMode", () => {
  it("maps only explicitly supported mode ids in both directions", () => {
    expect(permissionModeFromAcpMode("accept-edits")).toBe("acceptEdits");
    expect(acpModeFromPermissionMode("acceptEdits")).toBe("accept-edits");
    expect(permissionModeFromAcpMode("bypassPermissions")).toBeUndefined();
    expect(acpModeFromPermissionMode("bypassPermissions")).toBeUndefined();
    expect(acpModeFromPermissionMode("plan", { design: "plan" })).toBe("design");
    expect(permissionModeFromAcpMode("auto", { design: "plan" })).toBeUndefined();
  });
});

describe("describeAcpTool", () => {
  it("renders a read using standard locations without a raw input or tool name", () => {
    expect(describeAcpTool({
      kind: "read", title: "Reading config", locations: [{ path: "/project/src/config.ts" }],
    }, "/project")).toEqual({ toolName: "Read", input: { file_path: "src/config.ts" } });
  });

  it("renders shell commands, searches and URL fetches", () => {
    expect(describeAcpTool({ kind: "execute", rawInput: { command: "npm test" } }))
      .toEqual({ toolName: "Bash", input: { command: "npm test" } });
    expect(describeAcpTool({ kind: "search", rawInput: { pattern: "match", path: "src" } }))
      .toEqual({ toolName: "Grep", input: { pattern: "match", path: "src" } });
    const url = "https://example.org/docs";
    expect(describeAcpTool({ kind: "fetch", rawInput: { url } }))
      .toEqual({ toolName: "WebFetch", input: { url } });
  });

  it("uses only the configured command field or the title shown for approval", () => {
    const update = {
      kind: "execute", title: "Run tests", rawInput: { command: "other", cmd: "npm test" },
    };
    expect(describeAcpTool(update, "", { commandKey: "cmd" })?.input.command).toBe("npm test");
    expect(describeAcpTool(update, "", { commandKey: "missing" })?.input.command).toBe("Run tests");
  });

  it("uses distinct locations for pending edits and prefers actual diffs once available", () => {
    const edit = {
      kind: "edit",
      locations: [{ path: "/p/a" }, { path: "/p/a" }, { path: "/p/b" }],
    };
    expect(describeAcpTool(edit, "/p")).toEqual({
      toolName: "FileChange",
      input: { changes: [
        { path: "a", kind: "update", diff: "" },
        { path: "b", kind: "update", diff: "" },
      ] },
    });
    const content = [{ type: "diff", path: "/p/a", oldText: "x", newText: "y" }];
    expect(describeAcpTool({ ...edit, content }, "/p")?.input.changes).toEqual([
      { path: "/p/a", kind: "update", diff: "--- a/a\n+++ b/a\n@@ -1,1 +1,1 @@\n-x\n+y" },
    ]);
  });

  it("isolates provider overrides and keeps unrelated paths intact by default", () => {
    const command = { kind: "execute", name: "custom", title: "Render" };
    const custom = { toolName: "Render", input: { format: "png" } };
    expect(describeAcpTool(command, "", { describeTool: () => custom })).toEqual(custom);
    expect(describeAcpTool(command)).toEqual({ toolName: "Bash", input: { command: "Render" } });
    const path = "/external/brain/sample/report.md";
    const read = { kind: "read", locations: [{ path }] };
    expect(describeAcpTool(read, "/project")?.input.file_path).toBe(path);
    expect(describeAcpTool(read, "/project", { normalizePath: () => "report.md" })?.input.file_path)
      .toBe("report.md");
    expect(describeAcpTool({ kind: "other", name: "custom" })).toBeUndefined();
  });

  it("extracts text and image output from mixed content blocks", () => {
    const content = [
      { type: "content", content: { type: "text", text: "alpha" } },
      { type: "content", content: { type: "image", data: "YQ==", mimeType: "image/png" } },
      { type: "content", content: { type: "text", text: "beta" } },
      { type: "terminal", terminalId: "1" },
    ];
    expect(textFromToolContent(content)).toBe("alpha\nbeta");
    expect(imageBlocksFromToolContent(content)).toEqual([
      { type: "image", source: { type: "base64", media_type: "image/png", data: "YQ==" } },
    ]);
    expect(cleanCommandOutput("line 1\r\nline 2\r\n")).toBe("line 1\nline 2");
  });
});

describe("fileChangesFromContent", () => {
  it("keeps first-seen order and emits one project-relative header per file", () => {
    const changes = fileChangesFromContent([
      { type: "diff", path: "/p/src/a", oldText: "one", newText: "two" },
      { type: "diff", path: "/p/b", newText: "added" },
      { type: "diff", path: "/p/src/a", oldText: "three", newText: "four" },
      { type: "diff", path: "" }, null,
    ], "/p/");
    expect(changes).toEqual([
      {
        path: "/p/src/a",
        kind: "update",
        diff: "--- a/src/a\n+++ b/src/a\n@@ -1,1 +1,1 @@\n-one\n+two\n@@ -1,1 +1,1 @@\n-three\n+four",
      },
      { path: "/p/b", kind: "add", diff: "--- /dev/null\n+++ b/b\n@@ -0,0 +1,1 @@\n+added" },
    ]);
    expect(buildUnifiedDiff("b", null, "added")).toBe(changes[1].diff);
  });
});

describe("elicitationFieldsFromSchema", () => {
  it("turns labels into typed answers for standard form fields", () => {
    const fields = elicitationFieldsFromSchema({
      type: "object",
      properties: {
        target: { type: "string", title: "Target", oneOf: [{ const: "dev", title: "Development" }] },
        checks: { type: "array", items: { type: "string", enum: ["unit", "build"] } },
        retries: { type: "integer" },
        verbose: { type: "boolean" },
        note: { type: "string" },
      },
    });
    expect(fields.map((field) => field.type)).toEqual(["choice", "multi", "number", "boolean", "text"]);
    const answers = {
      Target: "Development", checks: ["unit", "build"], retries: "2", verbose: "No", note: "ok",
    };
    expect(elicitationContentFromAnswer(fields, JSON.stringify({ answers }))).toEqual({
      target: "dev", checks: ["unit", "build"], retries: 2, verbose: false, note: "ok",
    });
  });

  it("accepts plain text and recognizes a sibling free-text option", () => {
    const fields = elicitationFieldsFromSchema({
      properties: { color: { type: "string", enum: ["red"] }, color_other: { type: "string" } },
    });
    expect(fields).toHaveLength(1);
    expect(elicitationContentFromAnswer(fields, "blue")).toEqual({ color_other: "blue" });
    expect(elicitationFieldsFromSchema({ properties: [] })).toEqual([]);
  });
});

describe("buildAcpMediaAttachmentBlock", () => {
  it("emits inline audio and safely named binary resources", () => {
    expect(buildAcpMediaAttachmentBlock({ mimeType: "Audio/MPEG; rate=44100", base64: "YQ==" }, 0))
      .toEqual({ type: "audio", data: "YQ==", mimeType: "audio/mpeg" });
    expect(buildAcpMediaAttachmentBlock({
      name: "docs/a #1", mimeType: "application/pdf", base64: "Yg==",
    }, 1)).toEqual({
      type: "resource",
      resource: {
        uri: "file:///attachment/docs_a%20%231.pdf", mimeType: "application/pdf", blob: "Yg==",
      },
    });
    expect(sanitizeMediaAttachmentName("..", "video/quicktime", 2)).toBe("attachment-3.mov");
  });
});
