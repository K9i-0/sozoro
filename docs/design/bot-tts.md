# Bot 音声読み上げ（オプショナル TTS 連携）設計

作成日: 2026-12-17 / ステータス: 実装済み（v1）

Sozoro の Bot 発言（通常チャット返答・worker 完了報告・スケジュール報告）を、Bridge 経由で外部の OpenAI 互換 TTS サーバー（`speech.cpp` + Irodori-TTS / Qwen3-TTS、OpenAI Audio API、カスタムプロキシ等）により音声生成し、アプリで読み上げる仕組み。

## 設計方針

- **オプショナル・ゼロ依存**: TTS は既定オフ。Bridge に TTS エンドポイントを設定していない環境ではケーパビリティ `bot_tts_v1` を広告せず、アプリの Bot 画面・編集画面に音声 UI を一切出さない。Bridge 本体に ML ランタイムやモデルを同梱しない。
- **汎用プロトコル優先**: OpenAI 互換の `POST /v1/audio/speech` を標準インターフェースとする。標準項目に加え、`extraParams`（JSON オブジェクト）でモデル固有オプション（例: `speech.cpp` の `codec_decoder: "w384-48k"` や `seed`）を透過的に渡せるようにし、日本語特化の Irodori-TTS だけでなく多言語モデルやクラウド API も同じ経路で使えるようにする。
- **疎結合（外部サーバー接続のみ）**: Bridge は外部 TTS サーバーの起動・停止・モデル管理を行わない。参照音声の登録や音声エフェクト（ピッチ変換・モンスター加工等）の後処理は、ユーザー側の TTS サーバーまたは薄いローカルプロキシの責務とする。
- **Bridge 生成・端末再生**: Sozoro は常時 Bridge 接続前提のため、音声生成は Bridge 側で完結させ、全プラットフォーム（iOS / Android / macOS / Windows / Linux / Web）で同じ声・同じ品質を再生する。
- **セキュリティ境界**: `ttsBaseUrl` と `ttsApiKey` はホスト側の環境変数、`~/.ccpocket/bridge-config.json`、またはローカル管理 API（`/admin/config`）からのみ設定可能とし、WebSocket 経由のクライアントからは設定・変更できない（SSRF 防止）。クライアントへも URL・API キーを返さない。

## アーキテクチャ概要

```
[Flutter App (iOS / Android / Desktop / Web)]
   │  1. bot_request: { op: "speak", botId, postId }
   │  2. bot_response: { url: "/api/media/<48hex>", mimeType, sizeBytes, cached, truncated }
   │  3. GET <bridgeHttpBase>/api/media/<48hex> (既存 MediaStore + media_kit)
   ▼
[Sozoro Bridge (Node.js)]
   │  - 履歴から対象発言を取得し、読み上げ用テキストへ整形 (prepareSpeechText)
   │  - キャッシュ照会 (~/.ccpocket/bots/<botId>/tts-cache/) + 同一キー並列結合
   │  - POST <ttsBaseUrl>/audio/speech (OpenAI 互換 JSON + extraParams)
   │  - 無圧縮 WAV 応答時は ffmpeg があれば配信用に圧縮 (AAC/MP3)、なければそのまま
   │  - 既存 MediaStore.register() で短期 capability URL を発行
   ▼
[外部 TTS サーバー（ユーザーが選択・運用）]
   ├─ speech.cpp (irodori-tts-v5-pdd4 / qwen3-tts-0.6b 等)
   ├─ OpenAI Audio API (gpt-4o-mini-tts / tts-1)
   └─ カスタムサーバー / ローカル加工プロキシ
```

## Bridge 設定（`bridge-config.ts` / `live-settings.ts`）

`BRIDGE_SETTINGS` に以下を追加する。すべて任意項目で、既定値は空（無効）。

| key | 環境変数 | 型 | 内容 |
|---|---|---|---|
| `ttsBaseUrl` | `BRIDGE_TTS_BASE_URL` | `httpUrl`（`http://` または `https://` のみ許可） | OpenAI 互換 API のベース URL（例: `http://127.0.0.1:8080/v1`, `https://api.openai.com/v1`） |
| `ttsApiKey` | `BRIDGE_TTS_API_KEY` | `secret` | 任意。設定時は `Authorization: Bearer <key>` を付与 |
| `ttsDefaultModel` | `BRIDGE_TTS_DEFAULT_MODEL` | `string` | 既定のモデル ID（省略可。`speech.cpp` はモデル単一ロード時は省略可能） |
| `ttsDefaultVoice` | `BRIDGE_TTS_DEFAULT_VOICE` | `string` | Bot 個別設定がないときの既定ボイス名（例: `sobaya`, `alloy`） |
| `ttsDefaultExtraParams` | `BRIDGE_TTS_DEFAULT_EXTRA_PARAMS` | `string`（JSON オブジェクト検証） | 全リクエストに既定マージする任意パラメータ（例: `{"codec_decoder":"w384-48k"}`） |

### Live 反映

- `/admin/config` で上記 5 項目のいずれかを保存したとき、Bridge 再起動なしで `BotService` の TTS 設定を更新する（`applyLiveSetting`）。
- `ttsBaseUrl` の有無が変わった場合は `broadcastSessionList()` を呼び、全接続端末へ `bot_tts_v1` の有効／無効を即座に同期する。
- Mac アプリの「この Mac の Bridge」設定画面に「音声読み上げ（TTS）」セクションを追加し、上記 5 項目と公式サイトのセットアップ手順リンクを表示する。

## プロトコルと互換性（`bot_tts_v1`）

### ケーパビリティ

- `bots` が有効かつ `ttsBaseUrl` が有効な URL として設定されているときのみ、`protocolCapabilities` に `"bot_tts_v1"` を含める。
- 旧 Bridge（`bot_tts_v1` 未広告）へ接続した新アプリは、音声関連の UI・コマンドをすべて隠す。

### Bot 設定の拡張（`BotConfig` / `BotRecord`）

`packages/bridge/src/bots/protocol.ts` の `config` に任意フィールド `tts` を追加する。

```ts
const botTtsConfig = z.strictObject({
  enabled: z.boolean().optional(),           // 既定 true（明示 false でこの Bot のみ読み上げ無効）
  voice: z.string().trim().max(120).optional(),
  model: z.string().trim().max(160).optional(),
  instructions: z.string().max(1_000).optional(),
  speed: z.number().min(0.25).max(4.0).optional(),
  extraParams: z.string().max(2_000).optional(), // JSON オブジェクト文字列（空文字でクリア）
});
```

- **後方互換**: 旧クライアントから `update` で `config.tts` が省略された場合は既存の `bot.tts` を保持する（`persona` と同じ規則）。
- `list` の各 Bot サマリには `ttsConfigured: boolean`（または `tts` の要約）を含め、詳細 `get` には `tts` 設定を含める。
- `extraParams` は保存時に JSON オブジェクトであることを検証する。配列・プリミティブ・不正 JSON は `invalid_arguments` で拒否する。

### 新規 `bot_request` コマンド

#### 1. `op: "ttsVoices"`（任意 `botId` なし）

接続先 TTS サーバーのモデル・ボイス候補を取得する（Bot 編集画面の入力補助用）。

- Bridge は `GET <ttsBaseUrl>/models` を短いタイムアウト（5 秒）で問い合わせる。
- 応答形式に応じて候補を抽出する：
  - `speech.cpp` 形式: `data[].id` と `data[].speech.voices`（組み込み＋`--add-voice` 登録ボイス）
  - 標準 OpenAI 形式: `data[].id`（ボイス一覧を返さないサーバーは `voices: []`）
- レスポンス:
  ```json
  {
    "models": ["Irodori-TTS-v5-Small-PDD-4step"],
    "voices": ["sobaya"],
    "defaultModel": "",
    "defaultVoice": "sobaya",
    "reachable": true
  }
  ```
- 到達不能でもエラーで編集画面をブロックせず、`reachable: false` と空配列を返して自由入力を許可する。

#### 2. `op: "speak"`

2 つの呼び出し形式をサポートする。

1. **チャット発言の読み上げ**:
   - Request: `{ op: "speak", botId, postId }`
   - Bridge が対象 Bot の保存済み履歴から `postId` を引く（`user` や存在しない ID は拒否）。
   - キャッシュがヒットすれば即座に `MediaStore.register()` して返す。
2. **編集画面のテスト再生**:
   - Request: `{ op: "speak", botId?, text, tts? }`（`text` はトリム後 1〜300 文字）
   - 保存前の編集内容 `tts`（省略時は `botId` の保存値または Bridge 既定）で生成し、キャッシュせず一時ファイルを `MediaStore.register()` して返す。

- Response:
  ```json
  {
    "url": "/api/media/0123456789abcdef...",
    "mimeType": "audio/mp4",
    "sizeBytes": 44120,
    "cached": false,
    "truncated": false
  }
  ```
- エラーコード（`BotError`）:
  - `tts_not_configured`: Bridge に TTS が未設定
  - `tts_voice_required`: Bot にも Bridge 既定にもボイス名がない
  - `tts_empty_text`: コードブロック除去などで読み上げ可能な本文が残らない
  - `tts_unreachable` / `tts_failed`: 上流 TTS サーバーの接続失敗・タイムアウト・非 2xx 応答

## Bridge 内部処理（`packages/bridge/src/bots/tts.ts`）

### 1. ひとことボイス抽出とテキスト整形（`extractSpeechTag` / `prepareExcerptSpeechText`）

画面で流し読みする前提の長い Markdown 返答を全文読み上げると生成待ちが長くなり聴取負荷も高いため、**表示用 Markdown と音声用の短い口語セリフを分離**する。

- **TTS 有効 Bot のプロンプト指示**: Bridge に TTS が設定されており、かつ対象 Bot の TTS が有効な場合のみ、返答末尾に `<speech>...</speech>` で 1〜2 文（30〜90 文字程度、Markdown・URL・コード・絵文字なし）の自然な口語セリフを添えるようプロンプトへ指示を追加する。
- **抽出と非表示化**: Bridge は返答保存時に `<speech>...</speech>` を抽出して `BotMessage.speech` に保存し、表示用 `BotMessage.text` からはタグごと除去する（本文が空になる場合のみ `speech` を本文にも残す）。
- **過去発言・タグ無し返答のフォールバック**: `message.speech` がない場合は `prepareExcerptSpeechText` で Markdown・コードブロック・URL・絵文字を除去した上で **最大 2 文・120 文字以内**に抜粋し、短時間でテンポよく再生する。

### 2. 上流 TTS 呼び出しとフォーマット自動調整

- URL 解決: `ttsBaseUrl` 末尾のスラッシュを除き、`/audio/speech` を付与（例: `http://127.0.0.1:8080/v1` → `http://127.0.0.1:8080/v1/audio/speech`）。
- ボディ組み立て順:
  1. `ttsDefaultExtraParams`（Bridge 既定の任意 JSON）
  2. `bot.tts.extraParams`（Bot 個別の任意 JSON、同キーは上書き）
  3. 標準項目（`model` / `voice` / `speed` / `instructions` — 値がある項目のみ付与）
  4. `input`（常に最後に Bridge が設定し、`extraParams` による上書きを防ぐ）
- **`response_format` の自動互換**:
  - `speech.cpp` は `mp3` / `opus` / `aac` を 400 拒否し既定 `wav` を返す。一方 OpenAI API は既定 `mp3` を返す。
  - したがって `extraParams` に `response_format` の明示指定がない限り送信を省略し、各サーバーの既定フォーマットを受け取る。
  - 応答の `Content-Type` または先頭バイト（`RIFF`）が WAV の場合、ホストに `ffmpeg` があれば **AAC (`audio/mp4`, `.m4a`, 48kbps)**（利用不可なら MP3）へ圧縮してから保存する（全プラットフォーム＋Safari/Web 再生互換が高く、11 秒で約 45〜65 KB）。`ffmpeg` がなければ WAV のまま返す。
- 保護制限:
  - タイムアウト: 60 秒
  - 最大応答サイズ: 20 MiB
  - 同一キャッシュキーの同時リクエストは 1 つの生成 Promise を共有（in-flight dedupe）。

### 3. キャッシュとライフサイクル

- 保存先: `~/.ccpocket/bots/<botId>/tts-cache/`（ディレクトリ `0o700`、ファイル `0o600`、アトミック書き込み）。
- キャッシュキー: SHA-256（`normalizedText`, `ttsBaseUrl`, `effectiveModel`, `effectiveVoice`, `instructions`, `speed`, `effectiveExtraParams`）。
- 容量上限: Bot ごとに最大 **32 ファイル / 32 MiB**（アクセス時刻ベースの LRU で古いファイルから削除）。
- テスト再生用の一時ファイルは `os.tmpdir()` 配下の専用ディレクトリ（またはメモリ制限付き一時領域）に置き、一定時間後に掃除する。
- Bot 削除時は `~/.ccpocket/bots/<botId>/` ごと削除されるためキャッシュも自動消去される。

## アプリ側設計（Flutter / `apps/mobile/`）

### 1. 状態・モデル

- `BotState`: `canSpeak`（`protocolCapabilities.contains('bot_tts_v1')`）を追加。
- `BotProfile` / `BotTtsConfig`: `enabled`, `voice`, `model`, `instructions`, `speed`, `extraParams` を保持。
- 端末ローカルの自動読み上げ設定（`SharedPreferences`）:
  - キー: `bot_auto_speak_<bridgeId>_<botId>`（既定 `false`）。
  - 複数端末を接続していても、自動読み上げを有効にした端末だけが再生する。

### 2. 再生エンジン（`apps/mobile/lib/features/bots/bot_tts_player.dart`）

- 既存の `media_kit` (`Player`) と `audio_session` を使用（追加のネイティブ依存パッケージは不要）。
- 機能:
  - 単発再生（手動タップ）: 別の再生が動いていれば中断して即切り替え。同じ発言の再タップで停止。
  - 自動読み上げキュー（FIFO）: 新着発言を順に `speak` → 再生。ユーザーが手動で別発言を再生・停止したらキューをクリア。
  - 状態公開（`ValueListenable<BotTtsPlaybackState>`）: `idle` / `loading(postId)` / `playing(postId)` / `error(message)`。
  - 排他制御:
    - 再生開始前に `audio_session` のフォーカスを取得し、割り込み（着信・イヤホン抜去等）で停止。
    - Codex WebRTC 通話開始（`activeCall != null`）および音声入力開始時は自動停止。
  - URL 解決: Bridge の HTTP ベース URL（`BridgeService` が File Peek メディア再生で使うものと同じ）＋ `speak` 応答の `/api/media/...` を結合して再生。

### 3. UI 変更点（すべて `canSpeak == true` のときのみ表示）

1. **Mac ローカル Bridge 管理画面（`local_bridge`）**:
   - 「音声読み上げ（TTS）」設定セクションを追加（URL・API キー・既定モデル・既定ボイス・既定拡張パラメータ・ガイドリンク）。
2. **Bot 編集画面（[bot_editor.dart](file:///Users/kotahayashi/Workspace/sozoro/apps/mobile/lib/features/bots/bot_editor.dart)）**:
   - 「音声（TTS）」セクションを追加：
     - この Bot で音声を使うスイッチ（既定 ON）
     - ボイス名入力＋`ttsVoices` で取得できた候補チップ
     - 話し方・スタイル指示（`instructions`）
     - 再生速度（0.5x〜2.0x）
     - 詳細折りたたみ（モデル上書き、拡張パラメータ JSON）
     - **「テスト再生」ボタン**（短いサンプル文をその場で生成・再生）
3. **Bot チャット画面（[bot_chat.dart](file:///Users/kotahayashi/Workspace/sozoro/apps/mobile/lib/features/bots/bot_chat.dart)）**:
   - 各 Bot 発言（`assistant`, `reply`, `watch`, `schedule` 等のテキストがある投稿、`user` / `voice` は除く）に小さな再生/停止ボタン（読込中はスピナー、再生中は停止アイコン）。
   - チャットヘッダー（またはメニュー）に「自動読み上げ」トグルボタン（ON のときはアクセント色で表示）。
   - チャット表示中かつフォアグラウンドで新着 Bot 発言が届いたとき、自動読み上げが ON かつ通話中でなければ自動で再生キューに追加。

## 公式サイト・ドキュメント

- `site/src/content/docs/ja/bot-voice.md`（日本語）および `site/src/content/docs/en/bot-voice.md`（英語）を新規作成し、`site/src/data/docs-nav.ts` の `guides` グループへ登録。
- 掲載レシピ:
  1. 仕組み（OpenAI 互換 `/v1/audio/speech` ならモデル自由、オプショナル）
  2. **ローカル日本語・ボイスクローン**: `speech.cpp` + `irodori-tts-v5-pdd4`（`w384-48k` 推奨設定、参照音声の登録、launchd 常駐例）
  3. **ローカル多言語**: `speech.cpp` + `qwen3-tts-0.6b`
  4. **クラウド**: OpenAI Audio API (`https://api.openai.com/v1`, `gpt-4o-mini-tts`)
  5. **カスタムプロキシ例**: 音声エフェクト（ffmpeg フィルタ等）や VOICEVOX 等を挟みたい場合の OpenAI 互換エンドポイント仕様
  6. Sozoro 側の設定手順（Mac 管理画面または環境変数 → Bot 編集で声設定 → テスト再生）
- [docs/bot.md](file:///Users/kotahayashi/Workspace/sozoro/docs/bot.md) と [packages/bridge/src/bots/help.ts](file:///Users/kotahayashi/Workspace/sozoro/packages/bridge/src/bots/help.ts) に概要と設定入口を追記。

## 実装・検証計画

### 実装ステップ
1. **Bridge 設定・TTS コア**: `bridge-config.ts`, `live-settings.ts`, `packages/bridge/src/bots/tts.ts`（整形・OpenAI 互換クライアント・WAV 圧縮・LRU キャッシュ・`ttsVoices`）
2. **Bridge プロトコル統合**: `packages/bridge/src/bots/protocol.ts`, `service.ts`, `store.ts`, `help.ts`（`bot_tts_v1`, `tts` 設定保存・後方互換, `speak` / `ttsVoices` ハンドラ、`MediaStore` 連携）
3. **Flutter 管理画面・モデル・再生基盤**: `local_bridge` 設定 UI、`bot_models.dart`, `bot_state.dart`, `bot_cubit.dart`, `bot_client.dart`, `bot_tts_player.dart`
4. **Flutter Bot UI**: `bot_editor.dart`（音声設定＋テスト再生）、`bot_chat.dart`（再生ボタン＋自動読み上げトグル）、l10n（ja / en / ko / zh）
5. **公式サイト・ドキュメント**: `site/src/content/docs/{ja,en}/bot-voice.md`, `site/src/data/docs-nav.ts`, `docs/bot.md`

### 検証方法
- **Bridge**:
  - `npm run typecheck --workspace=@ccpocket/bridge`
  - ユニットテスト（`packages/bridge/src/bots/tts.test.ts` ＋ `service.test.ts` / `bridge-config.test.ts` / `live-settings.test.ts` 拡張）: テキスト整形、OpenAI 互換リクエスト、WAV→圧縮フォールバック、キャッシュ LRU、並列結合、SSRF/URL バリデーション、`bot_tts_v1` 広告、旧クライアント互換
  - `npm test --workspace=@ccpocket/bridge` およびプロトコル契約チェック
- **Flutter**:
  - `dart analyze`、`dart format --output=none --set-exit-if-changed`
  - ユニット／ウィジェットテスト: `bot_tts_v1` 有無での UI 非表示確認、Bot 編集の保存・テスト再生、チャット再生状態遷移と自動読み上げキュー、通話時の停止
- **Site**:
  - `site/` でのビルド・テスト（`npm run build`, `npm test`）
- **E2E 実動検証**:
  - 手元の `speech.cpp`（`irodori-tts-v5-pdd4` + そば屋ボイス）＋ テスト用 Bridge（`bash scripts/e2e-env.sh bridge`）＋ アプリで、設定→ボイス取得→テスト再生→Bot チャット再生／自動読み上げを一通り確認
