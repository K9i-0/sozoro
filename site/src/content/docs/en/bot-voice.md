---
title: Bot Voice Playback (TTS)
description: Connect any OpenAI-compatible TTS server (speech.cpp with Irodori-TTS or Qwen3-TTS, OpenAI Audio API, or a custom proxy) to read bot replies aloud.
---

Bot voice playback in Sozoro is **strictly optional**. Until you configure a TTS endpoint on your Bridge, voice controls stay hidden and no models or extra runtimes are installed.

Your Bridge calls any **OpenAI-compatible `POST /v1/audio/speech`** server, compresses and caches the generated audio, and streams it to iPhone, Android, macOS, Windows, Linux, and Web clients. Because the integration is provider-agnostic, you can freely switch between local models and cloud APIs.

---

## How it works

1. Run or point to any OpenAI-compatible TTS server.
2. Set `ttsBaseUrl` (`BRIDGE_TTS_BASE_URL`) in Bridge settings.
3. Bridge advertises `bot_tts_v1`, revealing the **Voice playback (TTS)** section in Edit bot and playback / auto-read controls in Bot chat.

- **Short spoken summary**: When TTS is enabled for a bot, it keeps the full Markdown reply for reading and appends a concise 1–2 sentence conversational `<speech>` line hidden from the chat bubble so playback stays fast and natural (legacy or untagged replies automatically fall back to a 1–2 sentence excerpt).
- **Automatic compression & cache**: When an upstream server returns uncompressed WAV (such as `speech.cpp`), Bridge compresses it to AAC (`.m4a`) via `ffmpeg` when available and caches per bot (~50 KB per 10 seconds of speech).
- **Security boundary**: `ttsBaseUrl` and `ttsApiKey` can only be set on the host machine (via **Bridge on this Mac**, `~/.ccpocket/bridge-config.json`, or environment variables) and are never editable over WebSocket.

---

## Recipe 1: Local Japanese + Voice Cloning (`speech.cpp` + Irodori-TTS PDD)

For expressive Japanese speech and zero-shot voice cloning on Apple Silicon Macs (or Vulkan GPUs), run **Irodori-TTS v5 Small (DeNA PDD 4-step distillation, MIT license)** via `speech.cpp`. On an Apple M4, a 10-second reply generates in under a second.

### 1. Install `speech.cpp`

```bash
curl -fsSL https://raw.githubusercontent.com/nyosegawa/speech.cpp/main/install.sh | sh
```

### 2. (Optional) Register a reference voice

```bash
speech voice irodori-tts-v5-pdd4 /path/to/reference.wav ~/.config/sozoro-tts/my_bot.voice.gguf
```

### 3. Start the local server

```bash
speech serve irodori-tts-v5-pdd4 \
  --host 127.0.0.1 \
  --port 8080 \
  --add-voice my_bot=$HOME/.config/sozoro-tts/my_bot.voice.gguf
```

The first run downloads the Q8_0 model (~1.76 GB). Pass `--add-voice` multiple times to give each bot its own voice.

### 4. Configure Sozoro Bridge

Open **Bridge on this Mac → Voice playback (TTS)** (or export environment variables):

| Setting | Example | Env var |
|---|---|---|
| **TTS server URL** | `http://127.0.0.1:8080/v1` | `BRIDGE_TTS_BASE_URL` |
| **Default TTS voice** | `my_bot` | `BRIDGE_TTS_DEFAULT_VOICE` |
| **Default TTS parameters (JSON)** | `{"codec_decoder":"w384-48k"}` | `BRIDGE_TTS_DEFAULT_EXTRA_PARAMS` |

Setting `codec_decoder: "w384-48k"` enables the fast distilled decoder (~2x faster with virtually identical listening quality).

---

## Recipe 2: Local Multilingual (`speech.cpp` + Qwen3-TTS)

For 10 languages (English, Japanese, Chinese, Korean, European languages) locally:

```bash
speech serve qwen3-tts-0.6b --host 127.0.0.1 --port 8080
```

| Setting | Example |
|---|---|
| **TTS server URL** | `http://127.0.0.1:8080/v1` |
| **Default TTS voice** | `ryan`, `ono_anna`, etc. |

---

## Recipe 3: Cloud API (OpenAI Audio API)

To get started with zero local GPU usage:

| Setting | Example | Env var |
|---|---|---|
| **TTS server URL** | `https://api.openai.com/v1` | `BRIDGE_TTS_BASE_URL` |
| **TTS API key** | `sk-...` | `BRIDGE_TTS_API_KEY` |
| **Default TTS model** | `gpt-4o-mini-tts` | `BRIDGE_TTS_DEFAULT_MODEL` |
| **Default TTS voice** | `alloy`, `coral`, `sage`, etc. | `BRIDGE_TTS_DEFAULT_VOICE` |

---

## Recipe 4: Custom Servers & Audio Effect Proxies

To connect another TTS engine (such as VOICEVOX) or apply custom post-processing effects (such as `ffmpeg` pitch/filter chains), expose a thin HTTP proxy implementing:

- `POST <baseUrl>/audio/speech`
  - Request JSON: `{ "input": "...", "voice": "...", "model": "...", "instructions": "...", "speed": 1.0, ...extraParams }`
  - Response: audio bytes (`audio/mpeg`, `audio/mp4`, `audio/ogg`, or `audio/wav`)
- (Optional) `GET <baseUrl>/models`
  - Returning available voice names populates quick-pick chips in **Edit bot**. Manual entry always works even if omitted.

---

## Using voice playback in Sozoro

1. **Save Bridge settings**: Changes saved in **Bridge on this Mac** apply live without restarting the Bridge.
2. **Customize each bot**: Open **Edit bot → Voice playback (TTS)** to choose a voice, speaking style (`instructions`), playback speed, or model-specific JSON parameters, then tap **Test voice**.
3. **Listen in Bot chat**:
   - Tap the speaker icon on any bot message to play or stop.
   - Toggle **Auto-read replies** in the chat top bar to automatically queue new replies on that device only.
   - Playback automatically stops when a voice call or microphone dictation starts.
