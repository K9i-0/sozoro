---
title: Bot の音声読み上げ（TTS）
description: 任意の OpenAI 互換 TTS サーバー（speech.cpp + Irodori-TTS / Qwen3-TTS、OpenAI Audio API、独自プロキシ）を Bridge に繋いで Bot の返答を読み上げる手順。
---

Sozoro の Bot 音声読み上げは **オプショナル機能** です。Bridge に TTS サーバーを設定しない限り既定でオフのままとなり、追加のモデルや依存は一切インストールされません。

Bridge が **OpenAI 互換の `POST /v1/audio/speech`** を呼び出して音声を生成・圧縮・キャッシュし、iPhone・Android・Mac・Web のすべての端末で同じ声を再生します。特定のモデルに固定されていないため、日本語特化のローカルモデルから多言語モデル、クラウド API まで自由に選べます。

---

## 仕組み

1. ホストマシン（または任意のサーバー）で OpenAI 互換の TTS エンドポイントを用意する。
2. Bridge の設定に `ttsBaseUrl`（環境変数 `BRIDGE_TTS_BASE_URL`）を登録する。
3. Bridge が `bot_tts_v1` を有効化し、アプリの Bot 編集画面に「音声読み上げ（TTS）」欄、チャット画面に再生ボタンと自動読み上げトグルが現れる。

- **ひとことボイス分離**: TTS が有効な Bot には、通常の詳しい Markdown 返答に加えて末尾に短い口語セリフ（1〜2 文）を `<speech>` タグで添えるよう指示します。タグはチャット画面から自動で隠され、音声だけその一言をテンポよく読み上げます（過去発言やタグ無し返答も先頭 1〜2 文に自動抜粋）。
- **圧縮とキャッシュ**: 上流が WAV を返す場合、ホストに `ffmpeg` があれば自動で AAC（`.m4a`）へ圧縮し、Bot ごとにキャッシュします（外出先のモバイル回線でも 10 秒あたり約 50 KB 程度）。
- **セキュリティ**: TTS サーバーの URL と API キーはホスト側（ローカル管理画面または環境変数・設定ファイル）でのみ設定できます。ペアリング済み端末からは変更できません。

---

## レシピ 1: ローカル日本語・ボイスクローン（`speech.cpp` + Irodori-TTS PDD）

Apple Silicon Mac（または Vulkan GPU 搭載 PC）で、日本語に特化した高品質モデル **Irodori-TTS v5 Small（DeNA PDD 4-step 蒸留版・MIT ライセンス）** を無料・オフラインで動かす構成です。Apple M4 環境では 10 秒前後の報告を約 1 秒で生成できます。

### 1. `speech.cpp` をインストール

```bash
curl -fsSL https://raw.githubusercontent.com/nyosegawa/speech.cpp/main/install.sh | sh
```

### 2. （任意）参照音声からボイスクローン用の声を作る

5〜10 秒程度のクリーンな音声 WAV があれば、その声を Bot の声として登録できます。

```bash
speech voice irodori-tts-v5-pdd4 /path/to/reference.wav ~/.config/sozoro-tts/my_bot.voice.gguf
```

### 3. ローカル TTS サーバーを起動

```bash
speech serve irodori-tts-v5-pdd4 \
  --host 127.0.0.1 \
  --port 8080 \
  --add-voice my_bot=$HOME/.config/sozoro-tts/my_bot.voice.gguf
```

※ 初回起動時にモデル（Q8_0・約 1.76 GB）が自動ダウンロードされます。複数の Bot で声を使い分けたい場合は `--add-voice` を複数指定できます。

### 4. Sozoro Bridge に設定

「この Mac の Bridge」設定画面の **音声読み上げ（TTS）**（または環境変数）に以下を設定します。

| 設定項目 | 値の例 | 環境変数 |
|---|---|---|
| **TTS サーバー URL** | `http://127.0.0.1:8080/v1` | `BRIDGE_TTS_BASE_URL` |
| **既定の TTS ボイス** | `my_bot` | `BRIDGE_TTS_DEFAULT_VOICE` |
| **既定の TTS パラメータ（JSON）** | `{"codec_decoder":"w384-48k"}` | `BRIDGE_TTS_DEFAULT_EXTRA_PARAMS` |

`codec_decoder: "w384-48k"` を指定すると蒸留デコーダが使われ、音質をほぼ保ったまま生成速度が約 2 倍（M4 で実時間の約 10 倍速）になります。

---

## レシピ 2: ローカル多言語（`speech.cpp` + Qwen3-TTS）

日本語・英語・中国語・韓国語など 10 言語をローカルで扱いたい場合は `qwen3-tts-0.6b` を起動するだけです。

```bash
speech serve qwen3-tts-0.6b --host 127.0.0.1 --port 8080
```

| 設定項目 | 値の例 |
|---|---|
| **TTS サーバー URL** | `http://127.0.0.1:8080/v1` |
| **既定の TTS ボイス** | `ono_anna` や `ryan` など |

---

## レシピ 3: クラウド API（OpenAI Audio API）

ローカルにモデルを置かず、すぐに試したい場合は OpenAI の Audio API をそのまま接続できます。

| 設定項目 | 値の例 | 環境変数 |
|---|---|---|
| **TTS サーバー URL** | `https://api.openai.com/v1` | `BRIDGE_TTS_BASE_URL` |
| **TTS API キー** | `sk-...` | `BRIDGE_TTS_API_KEY` |
| **既定の TTS モデル** | `gpt-4o-mini-tts` | `BRIDGE_TTS_DEFAULT_MODEL` |
| **既定の TTS ボイス** | `alloy` / `coral` / `sage` など | `BRIDGE_TTS_DEFAULT_VOICE` |

---

## レシピ 4: カスタムサーバー / 音声エフェクト加工プロキシ

VOICEVOX 等の別エンジンを繋ぎたい場合や、生成音声にピッチ変換・エフェクト加工（`ffmpeg` フィルタ等）を掛けたい場合は、以下の最小インターフェースを満たすローカル HTTP プロキシを挟むだけで連携できます。

- `POST <baseUrl>/audio/speech`
  - リクエスト JSON: `{ "input": "...", "voice": "...", "model": "...", "instructions": "...", "speed": 1.0, ...extraParams }`
  - レスポンス: 音声バイナリ（`audio/mpeg`, `audio/mp4`, `audio/ogg`, `audio/wav` など）
- （任意）`GET <baseUrl>/models`
  - ボイス候補を返す場合、Bot 編集画面に選択チップとして表示されます。未実装でも手入力で利用できます。

---

## アプリでの使い方

1. **Bridge 設定を保存**: Mac の「この Mac の Bridge → 音声読み上げ（TTS）」で保存すると、Bridge の再起動なしで全端末に反映されます。CLI 運用の場合は環境変数を設定して Bridge を起動します。
2. **Bot ごとに声を設定**: Bot 編集画面の **音声読み上げ（TTS）** でボイス名・話し方（`instructions`）・速度・必要なら拡張 JSON（`seed` 等）を設定し、**テスト再生** で確認します。
3. **チャットで聴く**:
   - 各 Bot 発言の右上にあるスピーカーアイコンで単発再生・停止できます。
   - チャット右上のスピーカーアイコンで **自動読み上げ** をオンにすると、その端末で画面を開いている間の新着返答を順番に自動再生します（端末ごとに独立した設定です）。
   - 通話開始や音声入力開始時は自動で読み上げが停止します。
