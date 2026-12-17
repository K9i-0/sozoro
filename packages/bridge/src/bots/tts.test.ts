import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import { MediaStore } from "../media-store.js";
import type { BotRecord } from "./protocol.js";
import {
  BotTtsService,
  captureBotTtsConfigFromEnv,
  extractSpeechTag,
  parseTtsExtraParams,
  prepareExcerptSpeechText,
  prepareSpeechText,
  readBotTtsRuntimeConfig,
  resetBotTtsRuntimeForTests,
  setBotTtsApiKey,
  validateTtsBaseUrl,
} from "./tts.js";

function makeBot(overrides: Partial<BotRecord> = {}): BotRecord {
  return {
    id: "11111111-1111-4111-8111-111111111111",
    version: 1,
    name: "Sobaya",
    provider: "codex",
    model: "",
    projectIds: [],
    role: "",
    persona: "",
    memory: "",
    updatedAt: 1,
    messages: [],
    watches: [],
    schedules: [],
    ...overrides,
  };
}

function makeFakeWav(): Buffer {
  const buf = Buffer.alloc(64);
  buf.write("RIFF", 0, "ascii");
  buf.writeUInt32LE(56, 4);
  buf.write("WAVE", 8, "ascii");
  buf.write("fmt ", 12, "ascii");
  return buf;
}

describe("prepareSpeechText", () => {
  it("strips code blocks, URLs, and markdown syntax while keeping readable prose", () => {
    const raw = [
      "# 完了報告",
      "",
      "認証の修正が**完了**しました。詳しくは [変更一覧](https://example.com/pr/1) を確認してください。",
      "",
      "```ts",
      "const secret = 123;",
      "```",
      "",
      "- `login.ts` を更新",
      "- https://example.com/raw-link",
      "> そのままマージできます。",
    ].join("\n");

    const result = prepareSpeechText(raw);
    expect(result.truncated).toBe(false);
    expect(result.text).toBe(
      [
        "完了報告",
        "認証の修正が完了しました。詳しくは 変更一覧 を確認してください。",
        "login.ts を更新",
        "そのままマージできます。",
      ].join("\n"),
    );
  });

  it("returns empty text when only code blocks are present", () => {
    const result = prepareSpeechText("```bash\necho hi\n```");
    expect(result).toEqual({ text: "", truncated: false });
  });

  it("truncates long text at a sentence boundary", () => {
    const raw = "最初の文です。".repeat(25);
    const result = prepareSpeechText(raw, 40);
    expect(result.truncated).toBe(true);
    expect(result.text.length).toBeLessThanOrEqual(40);
    expect(result.text.endsWith("。")).toBe(true);
  });

  it("extracts <speech> tags without showing them in visible text and strips emojis", () => {
    const raw = [
      "## 修正完了",
      "- `login.ts` を更新しました",
      "",
      "<speech>認証の修正が終わりましたよ！これにて乾杯！🍺</speech>",
    ].join("\n");
    const extracted = extractSpeechTag(raw);
    expect(extracted.text).toBe("## 修正完了\n- `login.ts` を更新しました");
    expect(extracted.speech).toBe("認証の修正が終わりましたよ！これにて乾杯！");
  });

  it("falls back to a concise 1-2 sentence excerpt when no <speech> tag exists", () => {
    const raw =
      "承知しました！ノート4件を削除しておきました。頭の中もスッキリして快適です！さらに追加で細かい手順や補足事項がここから何行も続きます。確認事項もあります。";
    const excerpt = prepareExcerptSpeechText(raw, 120, 2);
    expect(excerpt.truncated).toBe(true);
    expect(excerpt.text).toBe("承知しました！ノート4件を削除しておきました。");
  });
});

describe("TTS config helpers", () => {
  afterEach(() => {
    resetBotTtsRuntimeForTests();
  });

  it("validates http and https base URLs and strips trailing slashes", () => {
    expect(validateTtsBaseUrl("http://127.0.0.1:8080/v1///")).toBe(
      "http://127.0.0.1:8080/v1",
    );
    expect(validateTtsBaseUrl("https://api.openai.com/v1")).toBe(
      "https://api.openai.com/v1",
    );
    expect(validateTtsBaseUrl("file:///etc/passwd")).toBeNull();
    expect(validateTtsBaseUrl("ftp://example.com")).toBeNull();
    expect(validateTtsBaseUrl("http://127.0.0.1:8080\nfoo")).toBeNull();
  });

  it("parses JSON objects and rejects arrays or primitives", () => {
    expect(parseTtsExtraParams('{"codec_decoder":"w384-48k","seed":42}')).toEqual({
      codec_decoder: "w384-48k",
      seed: 42,
    });
    expect(parseTtsExtraParams("")).toEqual({});
    expect(parseTtsExtraParams("[1,2]")).toBeNull();
    expect(parseTtsExtraParams('"str"')).toBeNull();
    expect(parseTtsExtraParams("{bad")).toBeNull();
  });

  it("captures and removes BRIDGE_TTS_API_KEY from env", () => {
    const env: NodeJS.ProcessEnv = {
      BRIDGE_TTS_BASE_URL: "http://127.0.0.1:8080/v1",
      BRIDGE_TTS_API_KEY: "sk-secret",
    };
    captureBotTtsConfigFromEnv(env);
    expect(env.BRIDGE_TTS_API_KEY).toBeUndefined();
    expect(readBotTtsRuntimeConfig(env).apiKey).toBe("sk-secret");

    setBotTtsApiKey("sk-updated");
    expect(readBotTtsRuntimeConfig(env).apiKey).toBe("sk-updated");

    setBotTtsApiKey(undefined);
    expect(readBotTtsRuntimeConfig(env).apiKey).toBeUndefined();
  });
});

describe("BotTtsService", () => {
  const dirs: string[] = [];

  async function tempDir(): Promise<string> {
    const dir = await mkdtemp(join(tmpdir(), "sozoro-tts-test-"));
    dirs.push(dir);
    return dir;
  }

  afterEach(async () => {
    resetBotTtsRuntimeForTests();
    for (const dir of dirs.splice(0)) {
      await rm(dir, { recursive: true, force: true });
    }
  });

  it("discovers synthesis models and voices from speech.cpp /v1/models", async () => {
    const fetchImpl = vi.fn(async () =>
      new Response(
        JSON.stringify({
          data: [
            {
              id: "Irodori-TTS-v5-Small-PDD-4step",
              speech: {
                task: "synthesis",
                voices: [{ name: "none" }, { name: "sobaya" }, "narrator"],
              },
            },
            {
              id: "qwen3-asr-0.6b",
              speech: { task: "recognition", voices: ["ignored"] },
            },
          ],
        }),
        { status: 200, headers: { "Content-Type": "application/json" } },
      ),
    ) as unknown as typeof fetch;

    const service = new BotTtsService({
      fetchImpl,
      getConfig: () => ({
        baseUrl: "http://127.0.0.1:8080/v1",
        defaultVoice: "sobaya",
      }),
    });

    const result = await service.listVoices();
    expect(result).toEqual({
      models: ["Irodori-TTS-v5-Small-PDD-4step"],
      voices: ["sobaya", "narrator"],
      defaultModel: "",
      defaultVoice: "sobaya",
      reachable: true,
    });
  });

  it("returns reachable=false when model discovery fails", async () => {
    const fetchImpl = vi.fn(async () => {
      throw new Error("ECONNREFUSED");
    }) as unknown as typeof fetch;

    const service = new BotTtsService({
      fetchImpl,
      getConfig: () => ({
        baseUrl: "http://127.0.0.1:8080/v1",
        defaultVoice: "alloy",
      }),
    });

    const result = await service.listVoices();
    expect(result).toEqual({
      models: [],
      voices: [],
      defaultModel: "",
      defaultVoice: "alloy",
      reachable: false,
    });
  });

  it("synthesizes WAV, compresses to m4a, caches, and dedupes concurrent requests", async () => {
    const root = await tempDir();
    const mediaStore = new MediaStore();
    const sentBodies: Array<Record<string, unknown>> = [];
    const sentAuth: Array<string | null> = [];

    const fetchImpl = vi.fn(async (_url: string | URL | Request, init?: RequestInit) => {
      sentBodies.push(JSON.parse(String(init?.body)));
      const headers = new Headers(init?.headers);
      sentAuth.push(headers.get("authorization"));
      await new Promise((r) => setTimeout(r, 20));
      return new Response(makeFakeWav(), {
        status: 200,
        headers: { "Content-Type": "audio/wav" },
      });
    }) as unknown as typeof fetch;

    const compressWav = vi.fn(async (_wav: string, outM4a: string) => {
      await writeFile(outM4a, Buffer.from("FAKE_M4A_DATA"));
      return true;
    });

    const service = new BotTtsService({
      fetchImpl,
      compressWav,
      previewDir: join(root, "previews"),
      getConfig: () => ({
        baseUrl: "http://127.0.0.1:8080/v1",
        apiKey: "secret-token",
        defaultVoice: "default-v",
        defaultExtraParams: '{"codec_decoder":"w384-48k","input":"injected"}',
      }),
    });

    const bot = makeBot({
      tts: {
        voice: "sobaya",
        instructions: "cheerful",
        speed: 1.1,
        extraParams: '{"seed":42,"input":"also-injected"}',
      },
    });
    const botDir = join(root, "bot");

    // Two concurrent calls share one upstream request.
    const [first, second] = await Promise.all([
      service.synthesizePost(botDir, bot, "テスト完了です！", mediaStore),
      service.synthesizePost(botDir, bot, "テスト完了です！", mediaStore),
    ]);

    expect(fetchImpl).toHaveBeenCalledTimes(1);
    expect(compressWav).toHaveBeenCalledTimes(1);
    expect(sentAuth).toEqual(["Bearer secret-token"]);
    expect(sentBodies[0]).toEqual({
      codec_decoder: "w384-48k",
      seed: 42,
      voice: "sobaya",
      instructions: "cheerful",
      speed: 1.1,
      input: "テスト完了です！",
    });
    expect(first.mimeType).toBe("audio/mp4");
    expect(first.cached).toBe(false);
    expect(first.url).toMatch(/^\/api\/media\/[a-f0-9]{48}$/);
    expect(second.mimeType).toBe("audio/mp4");

    // Subsequent call hits disk cache without calling upstream.
    const third = await service.synthesizePost(botDir, bot, "テスト完了です！", mediaStore);
    expect(fetchImpl).toHaveBeenCalledTimes(1);
    expect(third.cached).toBe(true);
    expect(third.sizeBytes).toBe("FAKE_M4A_DATA".length);
  });

  it("falls back to WAV when compression fails", async () => {
    const root = await tempDir();
    const mediaStore = new MediaStore();
    const wav = makeFakeWav();

    const service = new BotTtsService({
      fetchImpl: (async () =>
        new Response(wav, {
          status: 200,
          headers: { "Content-Type": "audio/wav" },
        })) as unknown as typeof fetch,
      compressWav: async () => false,
      getConfig: () => ({
        baseUrl: "http://127.0.0.1:8080/v1",
        defaultVoice: "sobaya",
      }),
    });

    const result = await service.synthesizePost(
      join(root, "bot"),
      makeBot(),
      "こんにちは",
      mediaStore,
    );
    expect(result.mimeType).toBe("audio/wav");
    expect(result.sizeBytes).toBe(wav.length);
  });

  it("passes through MP3 responses without invoking WAV compression", async () => {
    const root = await tempDir();
    const mediaStore = new MediaStore();
    const compressWav = vi.fn(async () => true);
    const mp3Bytes = Buffer.from([0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00]);

    const service = new BotTtsService({
      fetchImpl: (async () =>
        new Response(mp3Bytes, {
          status: 200,
          headers: { "Content-Type": "audio/mpeg" },
        })) as unknown as typeof fetch,
      compressWav,
      previewDir: join(root, "previews"),
      getConfig: () => ({
        baseUrl: "https://api.openai.com/v1",
        defaultModel: "gpt-4o-mini-tts",
        defaultVoice: "alloy",
      }),
    });

    const preview = await service.synthesizePreview("テスト再生", undefined, mediaStore);
    expect(compressWav).not.toHaveBeenCalled();
    expect(preview.mimeType).toBe("audio/mpeg");
    expect(preview.cached).toBe(false);
    expect(preview.sizeBytes).toBe(mp3Bytes.length);

    // Check file exists on disk in previewDir
    const files = await readFile(
      join(root, "previews", (await import("node:fs")).readdirSync(join(root, "previews"))[0]),
    );
    expect(files.equals(mp3Bytes)).toBe(true);
  });

  it("enforces voice requirement, disabled flag, and empty text errors", async () => {
    const root = await tempDir();
    const mediaStore = new MediaStore();
    const service = new BotTtsService({
      getConfig: () => ({ baseUrl: "http://127.0.0.1:8080/v1" }),
    });

    await expect(
      service.synthesizePost(join(root, "bot"), makeBot(), "hello", mediaStore),
    ).rejects.toThrow("tts_voice_required");

    await expect(
      service.synthesizePost(
        join(root, "bot"),
        makeBot({ tts: { enabled: false, voice: "sobaya" } }),
        "hello",
        mediaStore,
      ),
    ).rejects.toThrow("tts_disabled");

    await expect(
      service.synthesizePost(
        join(root, "bot"),
        makeBot({ tts: { voice: "sobaya" } }),
        "```js\n1+1\n```",
        mediaStore,
      ),
    ).rejects.toThrow("tts_empty_text");
  });
});
