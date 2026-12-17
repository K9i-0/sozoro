import { execFile } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import {
  chmod,
  mkdir,
  readdir,
  realpath,
  rename,
  rm,
  stat,
  unlink,
  utimes,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";
import type { MediaStore } from "../media-store.js";
import { BotError, type BotRecord, type BotTtsConfig } from "./protocol.js";

const execFileAsync = promisify(execFile);

const MAX_SPEECH_CHARS = 240;
const MAX_EXCERPT_CHARS = 120;
const MAX_EXCERPT_SENTENCES = 2;
const MAX_PREVIEW_CHARS = 300;
const MAX_RESPONSE_BYTES = 20 * 1024 * 1024;
const REQUEST_TIMEOUT_MS = 60_000;
const DISCOVERY_TIMEOUT_MS = 5_000;
const MAX_CACHE_FILES = 32;
const MAX_CACHE_BYTES = 32 * 1024 * 1024;
const PREVIEW_TTL_MS = 10 * 60 * 1000;

/**
 * Appended to Bot prompts only when TTS is enabled for that bot so the chat
 * bubble stays rich Markdown while audio reads a short, natural spoken line.
 */
export const BOT_SPEECH_PROMPT_INSTRUCTION =
  "Voice playback is enabled for this bot. Write your main reply as normal Markdown for reading, then append one short spoken line wrapped in <speech>...</speech> at the very end of your final reply (1-2 natural spoken sentences in your persona's voice, ~30-90 Japanese characters or ~15-30 English words; plain conversational text only—no Markdown, no lists, no URLs, no code, no emoji). Only the <speech> line is read aloud and it is hidden from the chat text. Omit <speech> only when your entire reply is NO_REPLY.";

export interface TtsRuntimeConfig {
  baseUrl?: string;
  apiKey?: string;
  defaultModel?: string;
  defaultVoice?: string;
  defaultExtraParams?: string;
}

export interface TtsVoicesResult {
  models: string[];
  voices: string[];
  defaultModel: string;
  defaultVoice: string;
  reachable: boolean;
}

export interface TtsSpeakResult {
  url: string;
  mimeType: string;
  sizeBytes: number;
  cached: boolean;
  truncated: boolean;
}

export interface SpeechTextResult {
  text: string;
  truncated: boolean;
}

export interface BotTtsDependencies {
  fetchImpl?: typeof fetch;
  compressWav?: (wavPath: string, outM4aPath: string) => Promise<boolean>;
  now?: () => number;
  previewDir?: string;
  getConfig?: () => TtsRuntimeConfig;
}

let capturedApiKey: string | undefined;
let apiKeyCaptured = false;

/** Validate an http:// or https:// base URL (single line, host required). */
export function validateTtsBaseUrl(raw: string): string | null {
  const trimmed = raw.trim();
  if (!trimmed || /[\r\n]/.test(trimmed)) return null;
  let parsed: URL;
  try {
    parsed = new URL(trimmed);
  } catch {
    return null;
  }
  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") return null;
  if (!parsed.hostname) return null;
  return trimmed.replace(/\/+$/, "");
}

/** Parse a JSON object string used for model-specific TTS parameters. */
export function parseTtsExtraParams(
  raw: string | undefined,
): Record<string, unknown> | null {
  if (!raw || !raw.trim()) return {};
  try {
    const parsed: unknown = JSON.parse(raw);
    if (
      parsed === null ||
      typeof parsed !== "object" ||
      Array.isArray(parsed)
    ) {
      return null;
    }
    return parsed as Record<string, unknown>;
  } catch {
    return null;
  }
}

/**
 * Capture BRIDGE_TTS_API_KEY once into process memory and delete it from
 * process.env so child agent processes cannot inherit the TTS secret.
 */
export function captureBotTtsConfigFromEnv(
  env: NodeJS.ProcessEnv = process.env,
): void {
  const raw = env.BRIDGE_TTS_API_KEY?.trim();
  capturedApiKey = raw || undefined;
  apiKeyCaptured = true;
  if (env.BRIDGE_TTS_API_KEY !== undefined) {
    delete env.BRIDGE_TTS_API_KEY;
  }
}

export function setBotTtsApiKey(value: string | undefined): void {
  const trimmed = value?.trim();
  capturedApiKey = trimmed || undefined;
  apiKeyCaptured = true;
}

export function resetBotTtsRuntimeForTests(): void {
  capturedApiKey = undefined;
  apiKeyCaptured = false;
}

export function readBotTtsRuntimeConfig(
  env: NodeJS.ProcessEnv = process.env,
): TtsRuntimeConfig {
  const rawUrl = env.BRIDGE_TTS_BASE_URL;
  const baseUrl = rawUrl ? validateTtsBaseUrl(rawUrl) ?? undefined : undefined;
  const apiKey = apiKeyCaptured
    ? capturedApiKey
    : env.BRIDGE_TTS_API_KEY?.trim() || undefined;
  const defaultModel = env.BRIDGE_TTS_DEFAULT_MODEL?.trim() || undefined;
  const defaultVoice = env.BRIDGE_TTS_DEFAULT_VOICE?.trim() || undefined;
  const rawExtra = env.BRIDGE_TTS_DEFAULT_EXTRA_PARAMS?.trim();
  const defaultExtraParams =
    rawExtra && parseTtsExtraParams(rawExtra) !== null ? rawExtra : undefined;
  return {
    ...(baseUrl ? { baseUrl } : {}),
    ...(apiKey ? { apiKey } : {}),
    ...(defaultModel ? { defaultModel } : {}),
    ...(defaultVoice ? { defaultVoice } : {}),
    ...(defaultExtraParams ? { defaultExtraParams } : {}),
  };
}

/**
 * Strip Markdown syntax, fenced code blocks, and bare URLs so spoken output
 * stays natural and bounded in length.
 */
export function prepareSpeechText(
  raw: string,
  maxChars = MAX_SPEECH_CHARS,
): SpeechTextResult {
  let text = raw.replace(/\r\n?/g, "\n");
  // Drop fenced code blocks (```...``` or ~~~...~~~).
  text = text.replace(/```[\s\S]*?```/g, "\n");
  text = text.replace(/~~~[\s\S]*?~~~/g, "\n");
  // Unclosed trailing fence.
  text = text.replace(/```[\s\S]*$/g, "\n");
  // Markdown images: ![alt](url) -> alt (or empty)
  text = text.replace(/!\[([^\]]*)\]\([^)]*\)/g, "$1");
  // Markdown links: [label](url) -> label
  text = text.replace(/\[([^\]]+)\]\([^)]*\)/g, "$1");
  // Bare URLs
  text = text.replace(/https?:\/\/\S+/g, "");
  // Markdown table separator lines
  text = text.replace(/^\s*\|?[\s:-]+\|[\s|:-]*$/gm, "");
  // Table pipes to pauses
  text = text.replace(/\|/g, " ");
  // Headings, blockquotes, list markers
  text = text.replace(/^\s{0,3}#{1,6}\s+/gm, "");
  text = text.replace(/^\s*>\s?/gm, "");
  text = text.replace(/^\s*[-*+]\s+/gm, "");
  text = text.replace(/^\s*\d+[.)]\s+/gm, "");
  // Horizontal rules
  text = text.replace(/^\s*([-*_])\1{2,}\s*$/gm, "");
  // Inline code, emphasis, strikethrough markers
  text = text.replace(/`([^`]+)`/g, "$1");
  text = text.replace(/(\*\*|__|~~)(.*?)\1/g, "$2");
  text = text.replace(/(\*|_)(.*?)\1/g, "$2");
  // Drop emojis and variation selectors that TTS models read awkwardly or skip.
  text = text.replace(/[\p{Extended_Pictographic}\uFE0F\u200D]/gu, "");
  // Collapse whitespace while keeping sentence breaks
  text = text
    .split("\n")
    .map((line) => line.replace(/[ \t]+/g, " ").trim())
    .filter(Boolean)
    .join("\n")
    .trim();

  if (text.length <= maxChars) {
    return { text, truncated: false };
  }

  const slice = text.slice(0, maxChars);
  // Prefer trimming at a natural sentence boundary within the latter half.
  const minCut = Math.floor(maxChars * 0.5);
  let cut = -1;
  for (let i = slice.length - 1; i >= minCut; i--) {
    const ch = slice[i];
    if (ch === "。" || ch === "！" || ch === "？" || ch === "!" || ch === "?" || ch === "\n") {
      cut = i + 1;
      break;
    }
    if (ch === "." && (i === slice.length - 1 || /\s/.test(slice[i + 1]))) {
      cut = i + 1;
      break;
    }
  }
  const trimmed = (cut > 0 ? slice.slice(0, cut) : slice).trim();
  return { text: trimmed, truncated: true };
}

/**
 * Extract `<speech>...</speech>` from a bot reply, removing the tag block from
 * the visible Markdown text while keeping the cleaned spoken line separately.
 */
export function extractSpeechTag(raw: string): {
  text: string;
  speech?: string;
} {
  const tagPattern = /<speech>([\s\S]*?)<\/speech>/gi;
  let lastSpeech: string | undefined;
  let found = false;
  const stripped = raw.replace(tagPattern, (_match, inner: string) => {
    found = true;
    const cleaned = prepareSpeechText(inner, MAX_SPEECH_CHARS).text;
    if (cleaned) lastSpeech = cleaned;
    return "";
  });
  if (!found) return { text: raw };
  const visible = stripped.replace(/\n{3,}/g, "\n\n").trim();
  if (!visible && lastSpeech) {
    return { text: lastSpeech, speech: lastSpeech };
  }
  return {
    text: visible,
    ...(lastSpeech ? { speech: lastSpeech } : {}),
  };
}

/**
 * Fallback for legacy posts or replies without `<speech>`: take a concise
 * 1-2 sentence excerpt so playback stays fast and conversational.
 */
export function prepareExcerptSpeechText(
  raw: string,
  maxChars = MAX_EXCERPT_CHARS,
  maxSentences = MAX_EXCERPT_SENTENCES,
): SpeechTextResult {
  const cleaned = prepareSpeechText(raw, Math.max(maxChars * 4, 600));
  if (!cleaned.text) return { text: "", truncated: false };

  const text = cleaned.text;
  let sentences = 0;
  let end = -1;
  for (let i = 0; i < text.length && i < maxChars; i++) {
    const ch = text[i];
    const isSentenceEnd =
      ch === "。" ||
      ch === "！" ||
      ch === "？" ||
      ch === "!" ||
      ch === "?" ||
      ch === "\n" ||
      (ch === "." && (i === text.length - 1 || /\s/.test(text[i + 1])));
    if (isSentenceEnd) {
      sentences++;
      end = i + 1;
      if (sentences >= maxSentences) break;
    }
  }

  if (end > 0 && sentences >= maxSentences && end < text.length) {
    return { text: text.slice(0, end).trim(), truncated: true };
  }
  if (text.length <= maxChars) {
    return { text, truncated: cleaned.truncated };
  }
  if (end > 0) {
    return { text: text.slice(0, end).trim(), truncated: true };
  }
  return { text: text.slice(0, maxChars).trim(), truncated: true };
}

function isWavBytes(buf: Buffer): boolean {
  return (
    buf.length >= 12 &&
    buf.subarray(0, 4).toString("ascii") === "RIFF" &&
    buf.subarray(8, 12).toString("ascii") === "WAVE"
  );
}

function detectAudioFormat(
  contentType: string | null,
  buf: Buffer,
): { ext: string; mimeType: string; isWav: boolean } {
  const ct = (contentType ?? "").split(";")[0].trim().toLowerCase();
  if (isWavBytes(buf) || ct === "audio/wav" || ct === "audio/x-wav" || ct === "audio/wave") {
    return { ext: "wav", mimeType: "audio/wav", isWav: true };
  }
  if (ct === "audio/mpeg" || ct === "audio/mp3") {
    return { ext: "mp3", mimeType: "audio/mpeg", isWav: false };
  }
  if (ct === "audio/mp4" || ct === "audio/aac" || ct === "audio/x-m4a") {
    return { ext: "m4a", mimeType: "audio/mp4", isWav: false };
  }
  if (ct === "audio/ogg" || ct === "audio/opus") {
    return { ext: "ogg", mimeType: "audio/ogg", isWav: false };
  }
  if (ct === "audio/flac") {
    return { ext: "flac", mimeType: "audio/flac", isWav: false };
  }
  // OpenAI defaults to mp3 when Content-Type is generic/missing.
  if (
    buf.length >= 3 &&
    (buf.subarray(0, 3).toString("ascii") === "ID3" ||
      (buf[0] === 0xff && (buf[1] & 0xe0) === 0xe0))
  ) {
    return { ext: "mp3", mimeType: "audio/mpeg", isWav: false };
  }
  return { ext: "mp3", mimeType: ct.startsWith("audio/") ? ct : "audio/mpeg", isWav: false };
}

async function defaultCompressWavToM4a(
  wavPath: string,
  outM4aPath: string,
): Promise<boolean> {
  try {
    await execFileAsync(
      "ffmpeg",
      [
        "-y",
        "-v",
        "error",
        "-i",
        wavPath,
        "-c:a",
        "aac",
        "-b:a",
        "48k",
        "-movflags",
        "+faststart",
        outM4aPath,
      ],
      { timeout: 30_000 },
    );
    const info = await stat(outM4aPath);
    return info.isFile() && info.size > 0;
  } catch {
    await unlink(outM4aPath).catch(() => {});
    return false;
  }
}

async function readResponseWithLimit(
  response: Response,
  maxBytes: number,
): Promise<Buffer> {
  const lengthHeader = response.headers.get("content-length");
  if (lengthHeader) {
    const declared = Number(lengthHeader);
    if (Number.isFinite(declared) && declared > maxBytes) {
      throw new BotError("tts_failed");
    }
  }
  if (!response.body) {
    const ab = await response.arrayBuffer();
    if (ab.byteLength > maxBytes) throw new BotError("tts_failed");
    return Buffer.from(ab);
  }
  const reader = response.body.getReader();
  const chunks: Buffer[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.byteLength;
      if (total > maxBytes) {
        await reader.cancel().catch(() => {});
        throw new BotError("tts_failed");
      }
      chunks.push(Buffer.from(value));
    }
  } finally {
    reader.releaseLock();
  }
  return Buffer.concat(chunks, total);
}

function uniqueStrings(values: Iterable<string>): string[] {
  const seen = new Set<string>();
  const out: string[] = [];
  for (const raw of values) {
    const trimmed = raw.trim();
    if (trimmed && !seen.has(trimmed)) {
      seen.add(trimmed);
      out.push(trimmed);
    }
  }
  return out;
}

function extractVoicesFromModelEntry(entry: Record<string, unknown>): string[] {
  const names: string[] = [];
  const speech = entry.speech;
  if (speech && typeof speech === "object" && !Array.isArray(speech)) {
    const voices = (speech as Record<string, unknown>).voices;
    if (Array.isArray(voices)) {
      for (const item of voices) {
        if (typeof item === "string") {
          names.push(item);
        } else if (item && typeof item === "object") {
          const id = (item as Record<string, unknown>).name ?? (item as Record<string, unknown>).id;
          if (typeof id === "string" && id !== "none") names.push(id);
        }
      }
    }
  }
  const directVoices = entry.voices;
  if (Array.isArray(directVoices)) {
    for (const item of directVoices) {
      if (typeof item === "string" && item !== "none") names.push(item);
    }
  }
  return names;
}

export class BotTtsService {
  private readonly fetchImpl: typeof fetch;
  private readonly compressWav: (
    wavPath: string,
    outM4aPath: string,
  ) => Promise<boolean>;
  private readonly now: () => number;
  private readonly previewDir: string;
  private readonly getConfig: () => TtsRuntimeConfig;
  private readonly inFlight = new Map<
    string,
    Promise<{ filePath: string; mimeType: string; sizeBytes: number }>
  >();

  constructor(deps: BotTtsDependencies = {}) {
    this.fetchImpl = deps.fetchImpl ?? fetch;
    this.compressWav = deps.compressWav ?? defaultCompressWavToM4a;
    this.now = deps.now ?? Date.now;
    this.previewDir = deps.previewDir ?? join(tmpdir(), "sozoro-bot-tts-preview");
    this.getConfig = deps.getConfig ?? readBotTtsRuntimeConfig;
  }

  isEnabled(): boolean {
    return Boolean(this.getConfig().baseUrl);
  }

  isBotSpeechEnabled(bot: BotRecord): boolean {
    const config = this.getConfig();
    if (!config.baseUrl) return false;
    if (bot.tts?.enabled === false) return false;
    return Boolean(bot.tts?.voice?.trim() || config.defaultVoice?.trim());
  }

  async listVoices(): Promise<TtsVoicesResult> {
    const config = this.getConfig();
    if (!config.baseUrl) {
      throw new BotError("tts_not_configured");
    }
    const baseResult: TtsVoicesResult = {
      models: [],
      voices: [],
      defaultModel: config.defaultModel ?? "",
      defaultVoice: config.defaultVoice ?? "",
      reachable: false,
    };

    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), DISCOVERY_TIMEOUT_MS);
    try {
      const headers: Record<string, string> = { Accept: "application/json" };
      if (config.apiKey) headers.Authorization = `Bearer ${config.apiKey}`;
      const resp = await this.fetchImpl(`${config.baseUrl}/models`, {
        method: "GET",
        headers,
        signal: controller.signal,
      });
      if (!resp.ok) return baseResult;
      const body = (await resp.json()) as unknown;
      if (!body || typeof body !== "object") {
        return { ...baseResult, reachable: true };
      }
      const data = (body as Record<string, unknown>).data;
      const models: string[] = [];
      const voices: string[] = [];
      if (Array.isArray(data)) {
        for (const item of data) {
          if (!item || typeof item !== "object") continue;
          const record = item as Record<string, unknown>;
          // speech.cpp tags each loaded model with speech.task; keep synthesis or untagged models.
          const speech = record.speech;
          if (
            speech &&
            typeof speech === "object" &&
            typeof (speech as Record<string, unknown>).task === "string" &&
            (speech as Record<string, unknown>).task !== "synthesis"
          ) {
            continue;
          }
          if (typeof record.id === "string") models.push(record.id);
          voices.push(...extractVoicesFromModelEntry(record));
        }
      }
      if (config.defaultVoice) voices.push(config.defaultVoice);
      return {
        models: uniqueStrings(models),
        voices: uniqueStrings(voices),
        defaultModel: config.defaultModel ?? "",
        defaultVoice: config.defaultVoice ?? "",
        reachable: true,
      };
    } catch {
      return baseResult;
    } finally {
      clearTimeout(timer);
    }
  }

  private resolveRequest(
    config: TtsRuntimeConfig,
    tts: BotTtsConfig | undefined,
    text: string,
  ): {
    body: Record<string, unknown>;
    cacheKey: string;
  } {
    if (!config.baseUrl) throw new BotError("tts_not_configured");
    if (tts?.enabled === false) throw new BotError("tts_disabled");

    const voice = tts?.voice?.trim() || config.defaultVoice?.trim() || "";
    if (!voice) throw new BotError("tts_voice_required");

    const model = tts?.model?.trim() || config.defaultModel?.trim() || "";
    const instructions = tts?.instructions?.trim() || "";
    const speed =
      typeof tts?.speed === "number" && Number.isFinite(tts.speed)
        ? tts.speed
        : undefined;

    const defaultExtra = parseTtsExtraParams(config.defaultExtraParams);
    const botExtra = parseTtsExtraParams(tts?.extraParams);
    if (defaultExtra === null || botExtra === null) {
      throw new BotError("invalid_arguments");
    }

    const body: Record<string, unknown> = {
      ...defaultExtra,
      ...botExtra,
    };
    if (model) body.model = model;
    body.voice = voice;
    if (instructions) body.instructions = instructions;
    if (speed !== undefined && speed !== 1) body.speed = speed;
    // Always enforce input last so extraParams cannot inject or override spoken text.
    body.input = text;

    const keyPayload = JSON.stringify({
      baseUrl: config.baseUrl,
      body,
    });
    const cacheKey = createHash("sha256").update(keyPayload).digest("hex");
    return { body, cacheKey };
  }

  private async requestUpstream(
    config: TtsRuntimeConfig,
    body: Record<string, unknown>,
  ): Promise<{ bytes: Buffer; ext: string; mimeType: string; isWav: boolean }> {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);
    try {
      const headers: Record<string, string> = {
        "Content-Type": "application/json",
      };
      if (config.apiKey) headers.Authorization = `Bearer ${config.apiKey}`;
      const resp = await this.fetchImpl(`${config.baseUrl}/audio/speech`, {
        method: "POST",
        headers,
        body: JSON.stringify(body),
        signal: controller.signal,
      });
      if (!resp.ok) {
        throw new BotError("tts_failed");
      }
      const bytes = await readResponseWithLimit(resp, MAX_RESPONSE_BYTES);
      if (bytes.length === 0) throw new BotError("tts_failed");
      const format = detectAudioFormat(resp.headers.get("content-type"), bytes);
      return { bytes, ...format };
    } catch (error) {
      if (error instanceof BotError) throw error;
      if (error instanceof Error && error.name === "AbortError") {
        throw new BotError("tts_timeout");
      }
      throw new BotError("tts_unreachable");
    } finally {
      clearTimeout(timer);
    }
  }

  private async writeAudioFile(
    targetDir: string,
    baseName: string,
    audio: { bytes: Buffer; ext: string; mimeType: string; isWav: boolean },
  ): Promise<{ filePath: string; mimeType: string; sizeBytes: number }> {
    await mkdir(targetDir, { recursive: true, mode: 0o700 });
    const nonce = randomUUID().slice(0, 8);
    if (audio.isWav) {
      const tmpWav = join(targetDir, `.${baseName}.${nonce}.tmp.wav`);
      const tmpM4a = join(targetDir, `.${baseName}.${nonce}.tmp.m4a`);
      await writeFile(tmpWav, audio.bytes, { mode: 0o600 });
      try {
        const compressed = await this.compressWav(tmpWav, tmpM4a);
        if (compressed) {
          const finalPath = join(targetDir, `${baseName}.m4a`);
          await chmod(tmpM4a, 0o600);
          await rename(tmpM4a, finalPath);
          const info = await stat(finalPath);
          return {
            filePath: finalPath,
            mimeType: "audio/mp4",
            sizeBytes: info.size,
          };
        }
        const finalWav = join(targetDir, `${baseName}.wav`);
        await chmod(tmpWav, 0o600);
        await rename(tmpWav, finalWav);
        return {
          filePath: finalWav,
          mimeType: "audio/wav",
          sizeBytes: audio.bytes.length,
        };
      } finally {
        await unlink(tmpWav).catch(() => {});
        await unlink(tmpM4a).catch(() => {});
      }
    }

    const tmpFile = join(targetDir, `.${baseName}.${nonce}.tmp.${audio.ext}`);
    const finalPath = join(targetDir, `${baseName}.${audio.ext}`);
    await writeFile(tmpFile, audio.bytes, { mode: 0o600 });
    await chmod(tmpFile, 0o600);
    await rename(tmpFile, finalPath);
    return {
      filePath: finalPath,
      mimeType: audio.mimeType,
      sizeBytes: audio.bytes.length,
    };
  }

  private async findCached(
    cacheDir: string,
    cacheKey: string,
  ): Promise<{ filePath: string; mimeType: string; sizeBytes: number } | null> {
    const candidates: Array<{ ext: string; mimeType: string }> = [
      { ext: "m4a", mimeType: "audio/mp4" },
      { ext: "mp3", mimeType: "audio/mpeg" },
      { ext: "ogg", mimeType: "audio/ogg" },
      { ext: "wav", mimeType: "audio/wav" },
      { ext: "flac", mimeType: "audio/flac" },
    ];
    for (const c of candidates) {
      const candidatePath = join(cacheDir, `${cacheKey}.${c.ext}`);
      try {
        const info = await stat(candidatePath);
        if (info.isFile() && info.size > 0) {
          const nowDate = new Date(this.now());
          await utimes(candidatePath, nowDate, nowDate).catch(() => {});
          return {
            filePath: candidatePath,
            mimeType: c.mimeType,
            sizeBytes: info.size,
          };
        }
      } catch {
        // Not cached with this extension.
      }
    }
    return null;
  }

  private async pruneCache(cacheDir: string): Promise<void> {
    let entries: string[];
    try {
      entries = await readdir(cacheDir);
    } catch {
      return;
    }
    const files: Array<{ path: string; size: number; mtimeMs: number }> = [];
    for (const name of entries) {
      if (name.startsWith(".")) continue;
      const fullPath = join(cacheDir, name);
      try {
        const info = await stat(fullPath);
        if (info.isFile()) {
          files.push({ path: fullPath, size: info.size, mtimeMs: info.mtimeMs });
        }
      } catch {
        // Ignore vanished files.
      }
    }
    files.sort((a, b) => b.mtimeMs - a.mtimeMs);
    let totalBytes = files.reduce((sum, f) => sum + f.size, 0);
    while (
      files.length > MAX_CACHE_FILES ||
      totalBytes > MAX_CACHE_BYTES
    ) {
      const victim = files.pop();
      if (!victim) break;
      totalBytes -= victim.size;
      await unlink(victim.path).catch(() => {});
    }
  }

  private async prunePreviews(): Promise<void> {
    let entries: string[];
    try {
      entries = await readdir(this.previewDir);
    } catch {
      return;
    }
    const cutoff = this.now() - PREVIEW_TTL_MS;
    for (const name of entries) {
      const fullPath = join(this.previewDir, name);
      try {
        const info = await stat(fullPath);
        if (info.isFile() && info.mtimeMs < cutoff) {
          await unlink(fullPath).catch(() => {});
        }
      } catch {
        // Ignore vanished files.
      }
    }
  }

  async synthesizePost(
    botDir: string,
    bot: BotRecord,
    rawText: string,
    mediaStore: MediaStore,
    precomputedSpeech?: string,
  ): Promise<TtsSpeakResult> {
    const prepared = precomputedSpeech?.trim()
      ? prepareSpeechText(precomputedSpeech, MAX_SPEECH_CHARS)
      : prepareExcerptSpeechText(rawText, MAX_EXCERPT_CHARS);
    if (!prepared.text) throw new BotError("tts_empty_text");

    const config = this.getConfig();
    const { body, cacheKey } = this.resolveRequest(config, bot.tts, prepared.text);
    const cacheDir = join(botDir, "tts-cache");

    const existing = await this.findCached(cacheDir, cacheKey);
    if (existing) {
      const ref = await mediaStore.register(
        await realpath(existing.filePath),
        existing.mimeType,
        existing.sizeBytes,
      );
      return {
        url: ref.url,
        mimeType: ref.mimeType,
        sizeBytes: ref.sizeBytes,
        cached: true,
        truncated: prepared.truncated,
      };
    }

    const dedupeKey = `${cacheDir}:${cacheKey}`;
    let pending = this.inFlight.get(dedupeKey);
    if (!pending) {
      pending = (async () => {
        const audio = await this.requestUpstream(config, body);
        const written = await this.writeAudioFile(cacheDir, cacheKey, audio);
        await this.pruneCache(cacheDir);
        return written;
      })();
      this.inFlight.set(dedupeKey, pending);
      void pending.finally(() => {
        if (this.inFlight.get(dedupeKey) === pending) {
          this.inFlight.delete(dedupeKey);
        }
      });
    }

    const result = await pending;
    const ref = await mediaStore.register(
      await realpath(result.filePath),
      result.mimeType,
      result.sizeBytes,
    );
    return {
      url: ref.url,
      mimeType: ref.mimeType,
      sizeBytes: ref.sizeBytes,
      cached: false,
      truncated: prepared.truncated,
    };
  }

  async synthesizePreview(
    rawText: string,
    tts: BotTtsConfig | undefined,
    mediaStore: MediaStore,
  ): Promise<TtsSpeakResult> {
    const prepared = prepareSpeechText(rawText, MAX_PREVIEW_CHARS);
    if (!prepared.text) throw new BotError("tts_empty_text");

    const config = this.getConfig();
    const { body } = this.resolveRequest(config, tts, prepared.text);
    const audio = await this.requestUpstream(config, body);
    const baseName = `preview-${randomUUID()}`;
    const written = await this.writeAudioFile(this.previewDir, baseName, audio);
    void this.prunePreviews().catch(() => {});

    const ref = await mediaStore.register(
      await realpath(written.filePath),
      written.mimeType,
      written.sizeBytes,
    );
    return {
      url: ref.url,
      mimeType: ref.mimeType,
      sizeBytes: ref.sizeBytes,
      cached: false,
      truncated: prepared.truncated,
    };
  }

  async clearBotCache(botDir: string): Promise<void> {
    await rm(join(botDir, "tts-cache"), { recursive: true, force: true }).catch(
      () => {},
    );
  }
}
