# Antigravity（`agy acp`）連携の対応計画

> 調査日: 2026-11-18 / 対象: Antigravity CLI `agy` 1.5.10（ACP protocol version 1）→ 2026-12-08 時点で `agy` 1.5.26 を確認
> 状態: Bridge とアプリに実装済み（2026-11-19、agy 1.5.12 で確認）。同日、他プロバイダーとの機能差を埋める改修（`antigravity_v2`）を追加した。2026-11-24 に agy 1.5.16 で一巡し、挙動が変わった箇所を直した（「agy 1.5.15 / 1.5.16 での変化」）。2026-12-08 に agy 1.5.26 で再検証し、末尾フォーク・`autoReview` 表示・複数ハンク diff 統合・`agy usage --json` 移行を実装した（「agy 1.5.19〜1.5.26 での変化と対応」）。
> 公開上の位置づけ: 2026-11-19 からプレビュー機能として公開し、2026-11-20 にプレビュー表記を外して Codex / Claude と並ぶ正式なエージェントにした。`agy` があれば自動で表示する。アプリ内のバッジと注記、README・Bridge の README の preview 表記は削除済みで、ストアの説明文・スクリーンショット・LP にも Antigravity を載せている。

Google Antigravity を Sozoro の3つ目のプロバイダーとして扱うための、判断・検証ルール・実装の要点をまとめる。

## 最重要: 検証時の認証ルール

**Sozoro の開発・検証では、エージェントが Google ログイン（サブスク枠）の `agy` にプロンプトを送ってよい（2026-12-01、所有者の決定）。APIキー認証も引き続き使える。**

### 経緯

- 2026-11-18〜11-30: エージェントが送るときは APIキー認証を必須にしていた。当時の規約・FAQ・CLI Issue #1493 の回答が、個人向けログインで別のエージェントが `agy` を駆動することを認めていなかったため。UI 経由の検証だけを例外にしていた（2026-11-20）。
- 2026-12-01: [Antigravity の追加規約](https://antigravity.google/terms)の第6項が改まった。改変していないハーネスをサポートされたインターフェースで動かすことが許可され、例として「サードパーティ UI で包む（ACP）」「別のハーネスからツールやサブエージェントとして呼ぶ」「CLI のヘッドレスモード」が挙がっている。違反時の影響は Antigravity の利用停止に限られ、Google アカウント全体には及ばないと明記された。
- 同日、所有者の判断で APIキー必須を外した。開発での利用は所有者のアカウントに閉じ、ユーザーに影響しないため。
- [公式 FAQ](https://antigravity.google/docs/faq) も同日中に規約と同じ内容へ書き換わった（午前の確認時は旧い文言だった）。「改変していない Antigravity CLI のヘッドレスモード（`agy -p`）を、別のハーネスからツールやサブエージェントとして呼ぶことを含めて許可」「生のモデルプロキシへの転用と、利用枠の共有・プール・再販は不可」としている。

### いまのルール

| 誰がプロンプトを書くか | 使ってよい認証 |
|---|---|
| エージェント（サブエージェント、E2E、スクリプトを含む） | Google ログイン、APIキー（`gemini-api-key`）、Google Cloud（`agent-platform`）のどれでも |
| 人間が手入力する | どれでも |

- **目的は Sozoro の開発・検証に限る。**
- **`agy` を生のモデルプロキシにしない**（第6項 (b)）。禁止されているのは、別のエージェントループや推論バックエンドがモデル呼び出しの口として `agy` を使うこと。`agy` が自分のエージェントループで動き、別のハーネスから依頼を受ける形（ツール・サブエージェントとしての呼び出し）は、同項が許可の例に挙げている。「生のモデルプロキシ」の定義は規約にも FAQ にもない。
- **既定プロファイルには `authenticate` を送らない。** 普段の `agy` が APIキーモードに切り替わる恐れがあり、戻す経路を確認できていない。
- **本番 Bridge（8765）で動いているユーザーのセッションには入力を送らない。** 検証はテスト用 Bridge で行う。
- **Google ログインで動かす方法**: Bridge 経由は `bash scripts/e2e-env.sh bridge --antigravity-login`、`agy` を直接動かすときは `node scripts/antigravity-acp-probe.mjs --login`。
- **製品の挙動は別件。** ユーザーに影響する変更は、このルールの対象外で、所有者が別に判断する。`agy -p /usage` による利用枠表示は、所有者の決定で 2026-12-01 に復活させた（下記「利用量」、[ccpocket#370](https://github.com/K9i-0/sozoro/issues/370)）。
- 規約や FAQ が再び変わったら、このルールを見直す。

### APIキーで動かすとき

課金を分けたいときや、APIキー認証そのものを確かめるときは、次の手順を使う。

0. **Bridge 経由の検証は `bash scripts/e2e-env.sh bridge` のテスト用 Bridge で行う。** このスクリプトは `SOZORO_ANTIGRAVITY_REQUIRE_API_KEY=1` を立て、`.env.antigravity.local` のキーを `SOZORO_ANTIGRAVITY_API_KEY` として渡す。この状態の Bridge は、キーがなければ `agy` を起動せず、モデル一覧が Gemini のみでなければプロンプトを送らない。`agy` を直接動かす検証は `scripts/antigravity-acp-probe.mjs` を使う。以下の 1〜4 は、どちらの経路でもコードが強制している内容。
1. **APIキー用プロファイルで起動する。** `agy acp --app-data-dir <APIキー用の名前>` を使う。既定プロファイル（`~/.gemini/antigravity-cli`）は Google ログイン用で、APIキーには使わない。
2. **毎回、最初に `authenticate`（`methodId: "gemini-api-key"`）を送る。** まっさらなプロファイルは、何もしないと Google ログインで動く（ログイン情報はプロファイル間で共有される）。
3. **`session/new` の応答でモデル一覧を確認してから、プロンプトを送る。** APIキーモードでは Gemini のみが返る。`claude-*` や `gpt-oss-*` が含まれていたら Google ログイン側で動いているので、送らずに中止する。
4. **既定プロファイルには `authenticate` を送らない。** 普段の `agy` が APIキーモードに切り替わる恐れがあり、戻す経路を確認できていない。
5. **APIキーはリポジトリ直下の `.env.antigravity.local` に `GEMINI_API_KEY=...` として置く。** gitignore 済みで、worktree にも複製される。`node scripts/antigravity-check-key.mjs` で、プロンプトを送らずに有効性を確認できる（キーの値は表示しない）。`~/.zshrc` でのグローバル export とコミットは不可（グローバルに置くと普段の `agy` / `gemini` まで従量課金側に切り替わる恐れがある）。
6. **本物のキーでの最初の1ターンのあと、AI Studio の使用量に計上されたことを確認する。** 無効なキーのときにログイン側へ落ちないかは未検証のため。

プロンプトを送らない操作（`initialize`、`session/new`、`session/list`、`session/load`、モードや設定の切替）は、既定プロファイルでも行ってよい。


## 決定事項

- **連携経路は `agy acp` を使う。** stdio 上の JSON-RPC（Agent Client Protocol）で、Codex の app-server と同じ構図になる。
- **認証の切替はプロファイル分離で行う。** Bridge が `agy acp` を起動するときに `--app-data-dir` を選ぶ。
- **エージェントによる開発・検証は APIキーで行う。** APIキーでは見えない機能だけ、Sozoro の UI からの検証を認める（2026-11-20）。

採用しなかった経路:

| 経路 | 見送る理由 |
|---|---|
| Antigravity SDK（`google-antigravity`、Python） | Python 限定で、TypeScript 版は未提供。文書化された認証は APIキー / Vertex / ローカルモデルのみ |
| `agy -p` ヘッドレス（`stream-json`） | 承認の往復ができない（承認が必要な操作は soft-deny）。制御メッセージも不可 |
| `language_server agentapi` | 文書化されていない内部ツール |

## 認証方式（2026-11-19 決定）

- **既定は Google ログイン。** Bridge は既定プロファイルで `agy acp` を起動し、`authenticate` を送らない。ユーザーが `agy` でサインイン済みの状態をそのまま使う。人間が直接操作する対話クライアントとしての利用であり、下の Issue 回答で許容側とされた形にとどめる。
- **APIキーは任意。** Bridge の環境変数 `SOZORO_ANTIGRAVITY_API_KEY` を設定すると、専用プロファイル `antigravity-cli-ccpocket-apikey` で起動し、`authenticate`（`gemini-api-key`、キーは `_meta.apiKey`）を送る。キーは子プロセスの環境変数には入れない（エージェントが実行するコマンドへ渡さないため）。`GEMINI_API_KEY` は読まない（グローバルに export されたキーで黙って従量課金に切り替わらないようにするため）。
- **Bridge が自分でプロンプトを作る機能は、Antigravity に送らない。** ログイン認証で禁止されている「人間以外による駆動」にあたるため。
  - 例外は、ユーザーの1回の操作をそのまま1通の発言にするものだけ。plan の承認（固定文 `Approved. Proceed with the implementation plan.`）、plan への修正指示、拒否理由がこれにあたる。Bridge はその文をユーザー発言として会話に表示する。Codex の plan 承認と同じ扱い。
  - もう1つの例外が、セッション間メッセージ（[session-messaging.md](session-messaging.md)、既定オン）。他のセッションのエージェントが `send_message` で送った文と、その返事を、Bridge が書式を付けてプロンプトとして渡す。文面を作るのは Bridge ではなく送り手のエージェントで、会話には送り主つきで表示する。2026-12-01 改定の規約 §6 が許可の例に挙げる「別のハーネスからツールやサブエージェントとして呼ぶ」形にあたる。`BRIDGE_SESSION_MESSAGING_EXCLUDE_ANTIGRAVITY=1` で agy だけ外せる。
  - 自動リネームは Antigravity セッションでは無効。セッション名は `agy` が付けるタイトル（`session_info_update`）を使う。
  - コミットメッセージの自動生成は `agy` を使わない（既存どおり `claude` CLI を呼ぶ）。
  - `_meta.antigravity.systemPrompt.append` は使わない。
- セッション履歴はプロファイルごとに別なので、認証方式を切り替えると、もう一方で作った会話は一覧に出ない。

## 規約上の位置づけ

> 以下は 2026-11-18 時点の調査結果。規約 §6 と FAQ は 2026-12-01 に改まった（冒頭「最重要: 検証時の認証ルール」の経緯）。

- **規約 §6**: 「Using third party software, tools, or services to access the Service (e.g. using OpenClaw with Antigravity OAuth) is a breach of this Agreement.」（[Additional Terms](https://antigravity.google/terms/)）
- **FAQ**: サードパーティのコーディングエージェントには Gemini Enterprise か Google AI Studio の APIキーを使うよう案内している。`agy` をサードパーティのエージェントやアプリでラップすることは「not supported under consumer plans」。（[FAQ](https://antigravity.google/docs/faq/)）
- **CLI リポジトリ [Issue #1493](https://github.com/google-antigravity/antigravity-cli/issues/1493)**（コラボレーター manirajc の回答、2026-11-12）:
  - 「Any interactive ACP v1 client, including editors like Zed, JetBrains IDEs, and Xcode as well as custom or non-editor interactive ACP UIs, may launch the unmodified agy acp binary when a human user is directly driving the session.」
  - 「Having another agent, autonomous loop, or background task queue generate prompts and drive agy acp or agy -p programmatically is not permitted on consumer OAuth, nor is overriding Antigravity's system identity instructions or automating account rotation.」
  - 個人・単一アカウント・非商用でも例外はない（「there is no carve-out for single-account or personal use」）。
  - APIキーと Google Cloud 認証は、それぞれの API / Cloud の規約が適用される。

Issue の回答は規約本文ではない。フレームワークがシステムプロンプトや履歴を自動で付ける場合の追加質問には回答がない。**配布アプリとしての Sozoro がサブスク認証で許容されるとは確定していない。**


## 検証で分かった仕様

サニタイズ済みのトレースを [antigravity-acp/](antigravity-acp/) に置いた。パーサーやイベント変換のユニットテストのフィクスチャに使える。

- [trace-turns.ndjson](antigravity-acp/trace-turns.ndjson): 5ターン（応答、ファイル編集の承認と拒否、コマンド実行、長めの出力）
- [trace-load.ndjson](antigravity-acp/trace-load.ndjson): 上のセッションの `session/load`（履歴リプレイ）

### 接続とセッション

- `initialize` の応答: `agentInfo.name` は `Antigravity ACP Server`。`loadSession`、`sessionCapabilities`（`resume` / `close` / `load` / `list` / `additionalDirectories`）、`promptCapabilities`（`image: true`、`audio: false`、`embeddedContext: true`）。
- `authMethods`: `oauth-personal` / `oauth-business` / `gemini-api-key` / `agent-platform`。
- `session/new` の応答にモデル一覧、モード一覧、設定オプション（`model`、`thought_level`）が入る。
- モードは `default` / `accept-edits` / `auto` / `plan`。`session/set_mode` で切り替わり、`current_mode_update` が届く。
- `session/set_config_option` で設定を変えると `config_option_update` が届く。
- `session/list` は `cwd` を指定しても他プロジェクトのセッションを返した。Bridge 側で絞り込む必要がある。
- `session/load` はユーザー発言（`user_message_chunk`）、応答、思考、ツール呼び出しをリプレイする。
- 本文のない発言（画像やPDFだけ）は、`session/load` で何もリプレイされない（空のチャンクも来ない。agy 1.6.6、2027-01-01 に Google ログインで確認）。表示用ログには空の `USER_REQUEST` と `media` が残り、リプレイの `messageId`（`step-N`）はログの `step_index` と一致する。Bridge（`AntigravityReplayTurns`）はこれで元の位置に `[Image attached]` などを補う。`tool_call` には番号がないため、直前の応答からのツール数で位置を決め、合わなければ次の応答の前に出す。ログがない、または番号が欠けていれば補わない。
- スラッシュコマンドは `available_commands_update` で届く（`/goal`、`/compact`、`/schedule`、`/browser`、`/plan` など）。

### ターンの流れ

- 思考は `agent_thought_chunk`、本文は `agent_message_chunk` で届く。
- 最初のターンで `session_info_update` によりタイトルが自動で付く。
- `usage_update` でコンテキスト使用量（`used` / `size`）が随時届く。`session/prompt` の応答に `stopReason` とトークン内訳（`inputTokens`、`outputTokens`、`cachedReadTokens`、`thoughtTokens`）が入る。
- ツール呼び出しは `tool_call`（`in_progress`）→ `tool_call_update`（`pending`）→ `session/request_permission` → `tool_call_update`（`in_progress` → `completed` / `failed`）の順。
- ツール呼び出しには ACP 標準の `rawInput` に加えて、同じ内容の `name` / `args` が付く。標準側だけ読めば足りる。
- ファイル編集の承認リクエストには `content` に diff（`path`、`newText`）が付く。
- コマンド実行は `run_command`（`kind: execute`）。`rawOutput` に出力と `exit_code` が入る。出力には `Created At` などのヘッダーと `\r\n` が混ざる。
- 承認リクエストの JSON-RPC ID は文字列（`"1"`、`"2"`…）で、クライアント側のリクエスト ID とは別系列。

### default モードで数回だけ観測した挙動

回数が少ないので、実装前に再確認する。

- 承認の選択肢は `allow_once` と `reject_once` の2つだけだった。「常に許可」に相当する選択肢は出なかった。
- 拒否するとツールが `failed` になり、エージェントの追加発言なしでターンが `end_turn` で終わった。

### 認証とプロファイル

ダミーキーを使い、プロンプトを送らずに確認した。

| 条件 | 結果 |
|---|---|
| 既定プロファイル、キーなし | Google ログインで動作 |
| 新規の分離プロファイル（`--app-data-dir`）、キーなし | Google ログインで動作（ログイン情報は共有） |
| 分離プロファイルで `authenticate`（`gemini-api-key`）+ `GEMINI_API_KEY` | APIキーモードに切替。モデル一覧が Gemini のみになる |
| その後、同プロファイルでキーあり・`authenticate` なし | APIキーモードのまま（選択はプロファイルに保存される） |
| その後、同プロファイルでキーなし | `Authentication required`（code `-32000`）。Google ログインには戻らない |
| キーなしで `authenticate`（`gemini-api-key`） | エラー。`_meta.apiKey` でもキーを渡せるとメッセージに出る |
| 上記の間の既定プロファイル | 影響なし |

- セッション履歴はプロファイルごとに別になる。APIキー側で作ったセッションは Google ログイン側の一覧に出ない。
- APIキーモードでは Claude / GPT-OSS のモデルが出ず、Gemini 4 系などが出る。モデル一覧は認証方式ごとに取得する。
- ダミーキーでも `authenticate` と `session/new` は成功した。キーの妥当性はこの時点では検証されない。

### 本物の APIキーでの確認（2026-11-19、agy 1.5.12）

- `GEMINI_API_KEY` を子プロセスの環境変数で渡し、`authenticate`（`gemini-api-key`）→ `session/new` → `session/prompt` が通った。
- モデル一覧は 25 件で、すべて Gemini。既定モデルは `gemini-3.1-pro-low` だった（Google ログイン側の既定は `gemini-3.8-flash-high`）。3.1 Pro は 3.8 Flash より高いので、ランチャーは指定がなければ `gemini-3.8-flash-high` に切り替える。
- 1ターン（入力 10,958、出力 142 トークン）のあと、AI Studio の使用状況に、このキー名でリクエスト 1 件が計上された。Google ログイン側ではなく APIキーで課金されている。
- クレジット残高への反映は未確認。費用の表示には数時間から 24 時間以上かかると課金ページに書かれている。送信前の残高は、クレジット合計 ¥14,244（¥6,329 が 1 件、¥1,583 が 5 件）、前払い残高 ¥391。

## 追加検証の結果（2026-11-19、APIキー）

トレース: [trace-cancel.ndjson](antigravity-acp/trace-cancel.ndjson)、[trace-steer.ndjson](antigravity-acp/trace-steer.ndjson)、[trace-accept-edits.ndjson](antigravity-acp/trace-accept-edits.ndjson)、[trace-resume.ndjson](antigravity-acp/trace-resume.ndjson)

- **`_meta.apiKey`**: `authenticate` の `_meta.apiKey` でキーを渡せる。環境変数は不要。
- **キャンセル**: `session/cancel` を送ると、実行中の `session/prompt` が `stopReason: "cancelled"` で返る。
- **ステア**: ターン実行中に 2 本目の `session/prompt` を送ると、1 本目が `usage` なしの `{"stopReason":"end_turn"}` で即座に返り、2 本目がターンの残りを引き継ぐ。モデルは進行中の出力を終えてから追加の指示に応じた。ターンの終了は「未完了の `session/prompt` が 0 になったとき」で判定する。
- **`session/resume`**: 履歴をリプレイせずに会話を継続できる。Bridge は履歴を表示するため `session/load` を使う。
- **`accept-edits`**: ファイル編集は承認なしで実行され、コマンド実行は承認を求める。
- **`auto`**: APIキー認証ではモード一覧に出ず、`session/set_mode` は `-32602`（OS のターミナルサンドボックスが必要）で失敗した。モードはセッション応答の一覧から出す。
- **モデル**: `availableModels` の ID はモデルと思考レベルの組（`gemini-3.8-flash-high` など）。`session/set_model` で切り替わる。`session/load` で再開するとモデルは `agy` の既定に戻る（APIキー認証では `gemini-3.1-pro-low`）。
- **画像入力**: `{type:"image", data, mimeType}` のブロックを Bridge 経由で送り、内容を答えられた。
- **拒否後の挙動**: 拒否するとツールが `failed` になり、追加の発言なしで `end_turn` になる（再確認）。承認の選択肢は `allow_once` / `reject_once` の 2 つ（再確認）。

## 追加検証の結果（2026-11-19、`antigravity_v2` の実装時）

トレース: [trace-elicitation.ndjson](antigravity-acp/trace-elicitation.ndjson)（`elicitation` を宣言したクライアントに `ask_question` の `elicitation/create` が届くところまで。このプローブは応答せず `-32601` を返している）

- **ACP は公開仕様。** [agentclientprotocol.com](https://agentclientprotocol.com/) にある、エディタとエージェント間の共通プロトコル。Antigravity 独自の拡張は `_meta.antigravity` に入る。
- **質問（`ask_question`）**: クライアントが `clientCapabilities.elicitation.form` を宣言すると、`elicitation/create`（`mode: "form"`、`requestedSchema`）が届く。選択肢は `oneOf` の `const` / `title`、自由記述は `<id>_other`。応答は `{action: "accept", content}` / `decline` / `cancel`。宣言しないと、質問が本文に出てターンが終わるだけになる。
- **plan モード**: 承認リクエストは出ない。計画は `~/.gemini/<プロファイル>/brain/<セッションID>/` 配下の文書（`implementation_plan.md`、`plan_add_subtract.md` など。名前は一定しない）として `write_file` で書かれ、次の発言を待つ。計画の文書は `rawInput.ArtifactMetadata.RequestFeedback: true` で見分けられる。plan モード中もコマンド実行は承認を求める。
- **モデルと思考レベル**: `configOptions` の `model`（系統。`gemini-3.8-flash`）と `thought_level`（`low` / `medium` / `high` / `xhigh`）を `session/set_config_option` で切り替えられる。`availableModels` の ID は「系統-レベル」。選べるレベルは系統ごとに違う。`session/set_model` の `config_option_update` は応答のあとに届く。
- **カタログ**: `session/new` → `session/close` だけの空のセッションは `session/list` に残らない。プロンプトなしでモデル・モード・プラン名を取得できる。ただし `agy` のプロファイルに空の会話ファイル（`conversations/<id>.db` 約 400 KB と `brain/<id>/`）が残る。Bridge は読んだ結果を `~/.ccpocket/antigravity-sessions.json` に保存して 24 時間使い回し、セッションを開始するたびにその内容で更新する。`agy` のプロファイル内のファイルは消さない。
- **追加ディレクトリ**: `session/new` の `additionalDirectories`（絶対パスの配列）は受理された。
- **`auto`**: Google ログインの既定プロファイルでは一覧に出て、`session/set_mode` も成功した（プロンプトは送っていない）。APIキーでは `--sandbox` を付けても不可。
- **プラン名**: `session/new` 応答の `_meta.antigravity.tier.name`（例: `Google AI Ultra`）。APIキーでは付かない。
- **利用枠の残量は ACP では取れない**（`_antigravity/quota` などは `-32601`）。代わりに CLI の `agy -p /usage --output-format json` を使う（下記「利用量」）。ログや内部 API、Google の OAuth エンドポイントは読まない。
- **ツール種別**: `read_file`（`kind: read`、`rawInput.Path`）、`search_web`（`kind: search`、`rawInput.query`）、`run_command`（`execute`）、`write_file`（`edit`）。`session/set_title` と `session/delete` はない。
- **画像生成（Nano Banana / `image-generator`）**: 直接の画像生成ツールはなく、通常のプロンプトでもビルトインの `invoke_subagent`（`rawInput.TypeName: "image-generator"`、`Prompt`）が呼ばれる。`invoke_subagent` 自体はサブエージェント起動直後に `completed`（出力なし）で閉じ、生成完了後に自発ターンで `~/.gemini/<プロファイル>/brain/<セッションID>/` 配下の画像ファイルパス（Markdown 画像や `file://` リンク）が返る。APIキー認証でも動作を確認した。
- **複数選択の質問**: `is_multi_select: true` は `{type: "array", items: {anyOf: [{const, title}]}}` と `<id>_other` で届く（APIキーで確認）。
- **フォーク・巻き戻し**: `session/fork`、`session/rewind`、`session/truncate`、`session/delete` はどれも `-32601`。
- **スラッシュコマンド**: `available_commands_update` に説明文が付く。スキルも同じ一覧に入る。

### 自発的なターンと MCP ツール（2026-11-20、APIキー、agy 1.5.12）

> agy 1.5.15 から、タイマーとデーモンでないバックグラウンドのコマンドではターンが開いたままになり、ここに書いた「プロンプトなしのターン」にはならない（「agy 1.5.15 / 1.5.16 での変化」）。デーモンのコマンドと 1.5.14 以前では、以下のとおり。

本番のセッションで「完了扱いなのにツールが動く」「`auto` なのに承認を求められる」が起きたため調べた。

- **`agy` はプロンプトなしでターンを始める。** `schedule`（タイマー）やバックグラウンドタスクが終わると、`agy` が会話にシステムメッセージを足してモデルを起こす。`session/prompt` はすでに応答済みなので、このターンは `session/update` と `session/request_permission` だけで届く。サブエージェントではなく、同じ会話の続き。
  - `schedule` の `tool_call` は `in_progress` のままターンが終わり、タイマーが切れた時点で `tool_call_update`（`completed`）が届く。
  - このターンの終わりを示すメッセージはない。`usage_update` はモデル呼び出しのたびに届き、ターンが続くなら数ミリ秒以内に `tool_call` が続く。最後の `usage_update` のあとは何も届かない。記録済みの全トレースで、ターン途中の `usage_update` から次のメッセージまでは 13 ミリ秒以内だった。例外はターン冒頭の `used: 0` と、ステアで入力が合流した直後（2.7 秒後に本文）。
  - このターンの中で承認を拒否すると、`tool_call_update`（`in_progress` → `failed`）のあと何も届かない（`usage_update` もない）。
- **バックグラウンドのコマンド**（`run_command` が `WaitMsBeforeAsync` を過ぎて裏に回ったもの）も `schedule` と同じ形になる。`tool_call` は `in_progress` のままターンが終わり、コマンドが終わった時点で `tool_call_update`（`completed`、`rawOutput` つき）が届き、2〜8 秒後にモデルの出力が続く。終わらないコマンド（`sleep 300`）は `in_progress` のまま何も届かない。`manage_task` の `kill` で止めると `failed` が届き、それだけではモデルは起きない。
- **「まだ続きがあるか」の見分け方**（完了通知をまとめるための調査。実装は「Bridge」の節）: ターンの終わりに (1) 閉じていないツール呼び出しがある、または (2) バックグラウンドの呼び出しが直前に閉じた、のどちらかなら続きがある。本番の 1 セッション（ターンの終わり 10 回）では、9 回の途中の区切りと最後の 1 回をすべて言い当てた（監視ログからの集計で、呼び出しの対応はツール名で近似）。ただし途中 9 回のうち 5 回は、開いていたのが起動したままの検証アプリ（`flutter run`）と思われ、実際に続きを知らせていたのは直前に切れたタイマーだった。終わらないコマンドを残したまま作業を終えると (1) は「続きがある」と誤る。
- **MCP ツール**は `name: "call_mcp_tool"`、`kind: "execute"`、`title: "MCP Tool <ツール名>"`、`rawInput: {ServerName, ToolName, Arguments}` で届く（`Arguments` はオブジェクト。`agy` の記録では JSON 文字列のこともある）。
- **MCP ツールは `auto` でも承認を求める。** `auto` が自動で通すのはワークスペース内の編集とサンドボックス内のコマンドで、許可ルールのない MCP ツールは Ask になる（公式ドキュメントの記述。本番では 4 回とも別のツールで、同じツールの 2 回目は観測していない）。ACP の選択肢は `allow_once` / `reject_once` だけなので、承認しても `agy` 側には残らない。
- **許可ルールの保存先**はグローバル設定 `~/.gemini/config/config.json`（`userSettings.globalPermissionGrants.allow`）またはプロジェクト単位の `~/.gemini/config/projects/<UUID>.json`（`v2Migrated: true` と `permissionGrants.allow`）。Antigravity アプリと共有され、`--app-data-dir` のプロファイルを問わず効く。`mcp(<サーバー>/<ツール>)`、`mcp(<サーバー>/*)`、`command(<プレフィックス>)`、`unsandboxed(<プレフィックス>)`、`read_file(<ディレクトリ>)`、`read_url(<URL>)`、`search_web` が書ける。注意として、`$(...)`・バッククォート・`<(...)`・ブレース展開・変数のコマンド名（`$S/run.sh`）などを含むコマンドはプレフィックス一致が無効になり、文字列全体の完全一致（または `command(regex:...)`）でなければ Ask になる。パイプや `&&`・`||`・`;` の連結は各コマンドごとにプレフィックス一致する（2026-12-09、`agy` 1.5.27 で確認。`cd … && ls | head` は全行一致のルールなしで承認なしに通り、許可のない `whoami` をつないだ `cd /tmp && whoami` は Ask になった。公式 Permissions ドキュメントとも一致）。`command(regex:\S*\.venv/bin/python3?)` は `stickers/…/.venv/bin/python --version` に効かず、`command(regex:.*\.venv/bin/python3?)` は効いた。regex では `\S` を避けて `.*` / `.+` を使う。`unsandboxed(...)` は旧方式で、新しい権限設定では `command(...)` がサンドボックスの内外の両方に効く。プロファイルの `settings.json` に `permissions.allow` を書いても効かなかった。
- **ワークスペース外の読み取り**（`read_file`）も `auto` で承認を求める。`read_file(<ディレクトリの絶対パス>)` で、その配下の読み取りが承認なしになる。効くのはディレクトリの完全指定だけで、名前の前方一致（`.../work.madogiwa.madogiwaFrontier` で `...madogiwaFrontier.verify.credits` を許可する）、`*`、`regex:` は効かなかった（APIキーのプロファイルで各 1 回）。
- セッション開始直後は MCP サーバーの起動が間に合わず、モデルに `call_mcp_tool` が見えないことがある。

### Google ログインでの確認（2026-11-19、所有者の指示による例外）

所有者の明示の指示で、Sozoro のアプリ画面から 2 セッション（計 3 発言）だけ確認した（上の認証ルールは変えていない。以後もエージェントは APIキーを使う）。

- 新規セッション画面にプラン名（`Google AI Ultra`）と `auto` が出て、選べる。
- `auto` で始めたセッションで、コマンド（`ls -1`）が承認なしで実行された。
- 質問フォームが表示され、回答が `agy` に渡って応答が返った。使用量バー（時間・トークン・コンテキスト）も出た。
- plan モードで計画書（`math_subtract_plan.md`）が書かれたあとプラン承認が出て、承認すると承認文がユーザー発言として表示され、`default` に戻って実装（ファイル編集の承認つき）まで進んだ。

## Swarm（`/swarm`、2026-11-21、APIキー、agy 1.5.13）

`/swarm` は組み込みスキル `native_swarm`（`<プロファイル>/builtin/skills/native_swarm/SKILL.md`）を読み込み、会話を「coordinator」にする。coordinator は `swarm`（`add` / `status` / `kill` / `title` / `model`）、`post_message`、`read_board`、`swarm_wait` の4ツールで worker を増やし、共有ボードでやり取りする。worker は **それぞれ別の会話**として同じ `agy` プロセス内で動く。

トレース: [trace-swarm.ndjson](antigravity-acp/trace-swarm.ndjson)（worker 1人。coordinator のターン終了後に worker の会話を `session/resume` し、worker の承認要求と更新が届くところ）

### ACP で見えるもの・見えないもの

> agy 1.5.16 から、worker の承認は会話を開かなくても coordinator の接続に届き、coordinator のターンは swarm が終わるまで開いたままになる（「agy 1.5.15 / 1.5.16 での変化」）。以下は 1.5.13 での記録。

- coordinator のツール呼び出しは `kind: other`、`title: "Run swarm"` などで届き、`rawInput` に引数が入る。**結果（`rawOutput` / `content`）は付かない**ので、worker の一覧も会話IDもボードの中身も ACP からは分からない。
- `swarm add` のあと coordinator のターンは `end_turn` で終わる（`swarm_wait` も即 `completed` になり、ターンを保持しない）。worker がボードに投稿すると、`agy` が coordinator を起こして自発ターンが始まる（`schedule` と同じ形。上の「自発的なターン」）。
- **worker の `session/request_permission` と `session/update` は、coordinator の接続には届かない。** `agy` 側では承認待ちが 60 秒でタイムアウトし、worker は「承認プロンプトがタイムアウトした」とボードに書いて止まる。Sozoro で swarm が「止まって見える」原因はこれ。
- **worker は coordinator のモードを引き継がない。** coordinator を `accept-edits` にしても、worker は `default` のまま承認を求めて止まる。
- worker の会話は `session/list` に出ない。
- **同じ接続で worker の会話を `session/resume` すると、その worker の更新と承認要求が worker の `sessionId` 付きで届く。** 承認に応答すると worker は先へ進み、swarm が完走する。`session/set_mode` も worker の会話に効く（`accept-edits` にすると承認なしで書き込む）。
- **承認の期限は 60 秒で、クライアントが要求を受け取っていても変わらない。** 60 秒たつと worker のそのツール呼び出しに `tool_call_update`（`failed`）が届き、worker は「タイムアウトした」とボードに書く。そのあとで許可を返しても何も起きない。coordinator が促すと worker はやり直し、新しい承認要求が届く（応答を 90 秒遅らせたプローブ `--permission-delay 90000` で確認）。
- coordinator の返答の末尾に `Run /swarm board (default shortcut alt+s) to open the live board.` が付く。CLI の画面用の案内で、ACP クライアントには対応する操作がない。

### 判断: swarm の名簿とボードのファイルを読む（2026-11-21、所有者の決定）

worker の会話IDとボードの投稿は、swarm プラグインが自分の表示に使っているファイルにしかない（`builtin/plugins/swarm/sidecars/swarm_board/README.md` が読み取り元として明記している）。

```
~/.gemini/<プロファイル>/brain/<coordinator の会話ID>/.system_generated/swarm/
  members.json   名簿（name → conversation_id / role / wake_mode / killed）
  board.jsonl    ボード（1行1投稿: seq / agent / text / time / kind）
```

Bridge はこの **2ファイルだけ** を読み取り専用で読む。各メンバーの `logs/transcript.jsonl`、`view.json`、その他の内部ファイルは読まない（利用量でログや内部 API を読まないのと同じ線引き。ここで読むのは、プラグインの README がデータの契約として書いている2つに限る）。プロファイルは APIキー認証なら `antigravity-cli-ccpocket-apikey`、Google ログインなら `antigravity-cli`。

形式が変わって読めなくなった場合は、swarm なしのセッションと同じ動き（worker に接続しない＝ `agy` 素の挙動）に戻るだけで、通常のセッションには影響しない。

### Bridge の動き（[antigravity-swarm.ts](../packages/bridge/src/antigravity-swarm.ts)、`antigravity-process.ts` の swarm 節）

- **開始の検知**: swarm 系4ツールのどれかを見たら、そのセッションの swarm ディレクトリを 2 秒おきに見る（2ファイルの更新時刻とサイズが変わったときだけ読む）。再開したセッションは、名簿があれば起動直後から見る。
- **worker への接続**: 名簿にいて `killed` でないメンバーの会話を `session/resume` する（1人3回まで試す）。接続後、coordinator が `acceptEdits` / `auto` なら worker にも同じモードを `session/set_mode` する。モードを変えたときも揃え直す。`plan` と `bypassPermissions` のとき worker は `default`（`plan` は coordinator の計画用、bypass は Bridge が応答する）。
- **振り分け**: `params.sessionId` が自分の会話でない `session/update` は、coordinator の会話には流さない（worker の本文・思考・モード変更・コマンド一覧・タイトルで coordinator の状態が書き換わらないようにする）。worker の「いま使っているツール」だけを稼働状況として使う。
- **承認の中継**: worker の `session/request_permission` は coordinator のセッションの承認として出す。worker のツール呼び出しは表示していないので、承認の前に `tool_use` を1つ出し、`input.swarmWorker` に worker 名を入れる。セッション内の「常に許可」と bypass は worker の要求にも効く。worker の承認待ちは coordinator のターン終了や中断では消さない（worker のターンは別に続いている）。coordinator がアイドルのときに届くとセッションは `waiting_approval` になり、応答すると `idle` に戻る。
- **承認の後始末**: `agy` が 60 秒で打ち切ったとき（worker のその呼び出しに `failed` / `completed` が届く）と、worker が `killed` になったか名簿から消えたときは、承認待ちを取り下げて結果（`Timed out waiting for approval` / `Cancelled`）を出す。worker の承認待ちがある間は、coordinator がターンを始めても終えても、セッションの状態は `waiting_approval` のままにする（`idle` / `running` を受けたクライアントは承認を画面から消すため）。
- **理由つきの却下**: ACP の拒否には理由を載せられないので、理由は `I denied a request from swarm worker "<名前>": <理由>` として coordinator に送る（worker に伝えられるのは coordinator だけ）。
- **「常に許可」**は coordinator のセッションの許可として保存され、coordinator と全 worker に効く。
- **表示の順序**: coordinator が返答を書いている最中に届いた worker の承認とボード投稿は、その返答が終わるまで（最長 5 秒）出すのを待つ。すぐ出すと返答が途中で切れて複数の吹き出しになる。
- **worker からの質問**（`elicitation/create`）は `decline` を返す。ユーザーに聞くのは coordinator の役目。
- **稼働状況**: 名簿の `wake_mode` が `working` で直近 5 分以内に動きのあった worker、およびライブ更新（思考・本文・ツール呼び出し・承認要求）が届いた worker を稼働中として扱う。稼働中の worker がいる間は `expectsFollowUp` が真になり、完了通知を保留する。coordinator のターン中または稼働中 worker がいる間は、同じ swarm の待機中 worker（`!killed` かつ直近 5 分以内に動きあり）も含めて `background_tasks` に `taskType: "antigravity_agent"`、`subagentType: "swarm"`、`description: "Swarm: <名前>"`（稼働中は実行中のツール、待機中は `Waiting`）で出し、セッションカードのサブエージェント数バッジとチャット下部の Swarm バーへ反映する。coordinator・全 worker がアイドルになったら `[]` に戻す。再開直後の名簿は前回の `working` が残っていることがあるので、接続後に動きが届くまでは数えない。
- **参加順の番号**: worker に、参加した順で 0 からの番号を付ける。クライアントはこの番号で色を決める。名簿（`members.json`）は名前順に並ぶので順番の根拠にならない。`swarm add` のたびにボードへ追記される brief（`kind: "brief"`、本文が `@<worker名>` で始まる）の `seq` 順を使う。ボードは追記専用なので、再開や Bridge の再起動で先頭から読み直しても同じ番号になる。番号は kill されても詰めない（過去の投稿の色が変わらないように）。brief が見つからないまま名簿に2回続けて現れた worker には、その時点の末尾の番号を付ける。coordinator には番号がない。番号は `SwarmPost` の `input.agentIndex`（投稿者）と `input.targetIndex`（本文先頭の `@宛先`）、`background_tasks` の各 worker の `swarmIndex` に載せる。分からないときはキーごと省く。
- **ボード**（ボードから1件でも読めたあと）: 新しい投稿を `tool_use`（`name: "SwarmPost"`、`input: {seq, agent, text, time}`）と、本文を入れた `tool_result` の組で出す。`kind: "brief"`（`swarm add` の brief の写し）は `swarm add` のカードと重なるので出さない。coordinator 自身の `post_message` は、ボードを見ている間はカードを出さず、ボードの投稿として1回だけ出す。再開時は過去の投稿を出し直さない。
- **CLI 用の案内文**は確定した返答から取り除く（ストリーミング中の一時表示には残る）。

### アプリ

- `SwarmPost` はツールカードではなく、投稿者名・宛先メンション・`#seq`・時刻・2行プレビューをまとめたコンパクトカード（[swarm_post_card.dart](../apps/mobile/lib/widgets/bubbles/swarm_post_card.dart)）で出す。タップでインライン展開／折りたたみでき、展開ヘッダーから全文ボトムシート（テキスト選択・コピー・ファイルリンク対応）も開ける。対になる結果は表示しない。Lite モードでも残す。
- **メンバーの色**（[swarm_colors.dart](../apps/mobile/lib/theme/swarm_colors.dart)）: coordinator はテーマの primary、worker は参加順の番号で 8 色のパレット（ライト／ダーク各1組。青・エメラルド・ピンク・紫・シアン・ライム・フクシア・グレー）から順に取る。ランダムやハッシュにはしない。`agy` に worker 数の上限はない（手元の実例で最大 17 人）ので、9 人目からは色が一巡する。8 色にしたのは、次の条件を全部満たして見分けられる数がそこまでだから: 12px の文字として読める（WCAG AA 4.5:1）、どの2色も離れている（CIE Lab の距離 25 以上）、primary のオレンジ・tertiary のアンバー・エラーの赤から離れている（同 35 以上）。条件はテストで確かめている。少人数の swarm が大半なので、先頭の色ほど互いに離してある。投稿カードの左線・投稿者名・`→ @宛先`（宛先の色の文字と枠線）、詳細シート、Swarm バー先頭のドット、worker 一覧のアイコンに使う。承認バーの `Swarm worker: …` には付けていない。番号のない worker（古い Bridge）は従来どおり tertiary の1色。
- **パフォーマンスモード**: ボードの投稿と `swarm add`（worker への brief）は会話として残す。それ以外の swarm 系ツール呼び出しは他のツールと同じく省く。Bridge 側の配信フィルタは [performance-mode.md](performance-mode.md)。
- 承認バーとセッションカードの承認欄に `Swarm worker: <名前>` を出す。ツール行の要約は `[<名前>] …` で始める。
- セッションカードのステータスバーに既存のサブエージェントと同様に `backgroundAgentCount`（`hub_outlined` + 人数）を表示し、チャット下部のバックグラウンドバーでは Swarm のみ稼働中は `Swarm (N)` としてワーカー名と処理内容をコンパクトに表示する（タップで全ワーカー一覧シート）。
- `swarm` ツールの行は `add <名前>` / `status` のように要約する。

### 互換性

- プロトコルの追加はない。`SwarmPost` は通常の `tool_use` / `tool_result` なので、**古いアプリ**でも汎用のツールカード（名前と JSON、結果に本文）として読める。`swarmWorker` は知らないキーとして無視される。稼働状況は既存の `background_tasks` に載る。
- **新しいアプリ + 古い Bridge**: `SwarmPost` も `swarmWorker` も届かないので、これまでどおり（worker は承認待ちで止まる）。
- 参加順の番号（`agentIndex` / `targetIndex` / `swarmIndex`）は既存メッセージへの任意フィールドの追加で、新しいメッセージ型はない。**古いアプリ**は無視する。**番号を送らない Bridge**（1.118.0 以前）や番号のない保存済みの投稿では、worker は従来の1色で出る。


### 確認したこと

- 既定モードで worker 2人: 承認が worker 名つきで届き、許可すると完走（APIキー、テスト用 Bridge に WebSocket で接続）。ボードの投稿が順に届き、案内文が消えることも同時に確認。
- `accept-edits` を worker に揃えると承認なしで完走（プローブ `--attach-swarm --mode accept-edits`）。
- シミュレーターのアプリから同じ swarm を実行し、承認バーの `Swarm worker: …`、ボード投稿のカード、バックグラウンドタスクのバーの `Swarm: …`、開き直し後の `/swarm` 補完を確認。
- 既定モードで使うときの注意: 承認は 60 秒以内に返す必要がある。スマホで離席しがちなら `acceptEdits` / `auto` / `bypassPermissions` で始めるか、最初の承認で「常に許可」を選ぶ。
- 未確認: Google ログインの `auto` で worker がどう動くか（`auto` は APIキーで選べない）。narrator / monitor 付きの swarm、チャンネル分割、`workspace: "share"`（worker ごとの作業コピー）、worker が 10 人を超える規模。

### 他の組み込みスキル（`<プロファイル>/builtin/skills/`、agy 1.5.13）

スラッシュコマンドとして届くのは `swarm`、`run-workflow`、`agy-customizations`、`antigravity-guide` と、CLI 自身のコマンド（`goal` / `compact` / `schedule` / `browser` / `plan` / `grill-me` / `learn`）。それ以外は `disable-slash-command` か、モデルが必要時に読むだけ。

| スキル | 何をするか | Sozoro での状態 |
|---|---|---|
| `swarm`（`native_swarm`） | 複数の会話を並行で動かす | 上のとおり対応 |
| `swarm_narrator` / `swarm_monitor` / `swarm_pane` | swarm の特定の worker 用。Overview（`view.json` / `view.html`）を作る | 追加対応なし。worker として接続され、承認は届く。Overview の表示は CLI / IDE のペイン専用で、Sozoro には出ない |
| `run-workflow` | Python スクリプトで複数エージェントを起動する `run_workflow` ツール | agy 1.5.16 から動く。子エージェントの、承認が要るツール呼び出しと承認要求が親の会話に届く（下の「agy 1.5.15 / 1.5.16 での変化」）。既定モードで子エージェントのファイル書き込みを承認して完走した。子エージェントの名前は届かないので、承認に誰のものかは出ない。agy 1.5.15 以前では子エージェントが承認待ちで止まる |
| `generative_ui` / `ui-plugin-navigation` / `mcp-app-development` | IDE のチャット内ウィジェットやサイドペイン | クライアント側の画面が要る。Sozoro では文章としての説明だけが出る |
| `automation` | 定期実行の自動化を対話で作る | 通常の会話として動く（作った自動化の実行は `agy` 側） |
| `agy-customizations` / `antigravity-guide` / `plugin` / `migrate-agent-settings` / `migrate-workflows` / `permissioned-github` | 説明・設定ファイルの作成 | 通常のツール（読み書き・コマンド）だけで動くので、追加対応は不要 |

## Orchestrator とステップのチェックリスト（2026-11-24、agy 1.5.16）

`agy` 1.5.14 で Orchestrator の計画役（Planner）と実行役（Executor）を選べるようになり、1.5.16 でステップのチェックリスト（`update_steps`）が入った。Sozoro から使えるかを調べた。

トレース: [trace-update-steps.ndjson](antigravity-acp/trace-update-steps.ndjson)（APIキー。4 ステップの作業で `update_steps` が 4 回届く）

### Orchestrator

- **モデルとして届く。** Google ログインの `session/new` では、`availableModels` と `configOptions.model` に `gemini-pro-orchestrator-neon`（`Orchestrator (Neon)`）、`gemini-pro-orchestrator`（`Orchestrator (Carbon)`）、`gemini-pro-orchestrator-argon`（`Orchestrator (Argon)`）が入る。APIキーでは出ない（モデルは 25 件、すべて Gemini の単体モデル）。
- **ACP で選べるのは計画役だけ。** 上の 3 つは計画役の違い。実行役と、計画役・実行役それぞれの思考レベルを選ぶ項目は ACP にない。Orchestrator を選ぶと `configOptions` から `thought_level` が消え、`session/set_config_option` の `thought_level` は `-32602`（`Thinking level "high" is not offered for model "Orchestrator (Argon)"`）、`executor` / `planner` / `orchestrator` などの項目は `Unknown config option`。`agy acp` に `--settings` はない。
- **CLI の `/model` で選べる組み合わせ**（Google AI Ultra、画面で確認）: 計画役は Gemini 4 Neon / Carbon / Argon / Claude Opus 5.5 の 4 つ、実行役は Gemini 4 Hydrogen / Claude Sonnet 5.5 の 2 つ。思考レベルはそれぞれ選べる（Neon と Hydrogen は low〜xhigh、ほかは low〜high）。実行役に Neon は選べない。計画役が Claude Opus 5.5 の Orchestrator は ACP の一覧に出ない。
- **設定の保存先**: `/model` で確定すると、プロファイルの `settings.json` に `"model": "Orchestrator (Neon)"` と `"orchestrator": {"executor": "Claude Sonnet 5.5 (Low)"}` が書かれる（既定から変えた役だけが入る）。
- **`settings.json` の `"orchestrator"` は `agy acp` に効いていないと見られる（傍証 2 点。未確定）。** 実行役を `Claude Sonnet 5.5 (Low)` にしたあとで Sozoro から `Orchestrator (Neon)` のセッションを新しく始めても（`agy acp` はセッションごとに起動する）、会話の記録 `transcript.jsonl` の `model` は、実行役のステップが設定前と同じ `gemini-flash-worker-agy`、計画役が `gemini-pro-orchestrator-neon` だった。ただし `gemini-flash-worker-agy` がモデルを表す名前なのか、実行役という役割の名前なのかは分かっていない（手元の過去の記録に、実行役のほかの名前はない）。CLI で実行役を Sonnet にしたときの記録名も確かめていない（エージェントが CLI にプロンプトを送ることになるため）。もう 1 点の傍証として、この送信のあとも利用枠の `Claude and GPT models` は未使用のままだった（`agy -p /usage` で残り 1、リセット時刻なし）。Orchestrator の実行役としての Sonnet がこの枠に計上されるかは確かめていない。決着には、人間が CLI で実行役を Sonnet にして 1 通送り、その会話の `transcript.jsonl` の `model` を見る。
- **動き方**: 計画役が調査して `exit_plan_mode`（`rawInput.plan` に計画の本文）を呼び、そのあと実行役が同じ会話の中でツールを呼ぶ。サブエージェントや別の会話にはならないので、ツール呼び出し・承認・本文はこれまでどおり届く。plan モードではないので承認リクエストは出ず、計画はそのまま実行に進む。

Sozoro での状態:

- 新規セッション画面のモデル一覧に `Orchestrator (Neon / Carbon / Argon)` が出て、選んで動かせる（一覧は `agy` の値をそのまま出している。思考レベルのスライダーは出ない）。チャット画面のモデルのチップにも `Orchestrator (Neon)` と出る。既定の承認モードで、コマンドとファイル編集の承認を返しながら最後まで動いた。
- 実行役と思考レベルは Sozoro からは選べない。CLI の `/model` で選んだ値が Sozoro のセッションに効くかは未確定（上記）。ACP に項目が増えるまで対応しない（`settings.json` を Bridge が書き換えることはしない）。
- `exit_plan_mode` は、計画の本文を入れた `ExitPlanMode`（`tool_use` のみ。承認リクエストは出さない）に変換し、既存のプランカードで表示する。結果行は `Plan handed to the executor` で、アプリはこの行を隠す。plan モードの計画（文書を書いて承認を待つ流れ）は 1.5.16 でも変わっていない。

### ステップのチェックリスト（`update_steps`）

- ACP 標準の `plan` 更新（`sessionUpdate: "plan"`）ではなく、ツール呼び出しとして届く: `name: "update_steps"`、`kind: "other"`、`title: "Run update_steps"`、`rawInput.steps`（`{title, status}` の配列）。`tool_call`（`in_progress`）の直後に `tool_call_update`（`completed`）が届き、出力はない。承認は求めない。
- 毎回リスト全体が届く（差分ではない）。`status` は `pending` / `in_progress` / `done` / `skipped` / `failed` の 5 つ（ツールの定義。5 つとも実際に届くのを見た）。
- `session/load` のリプレイにも含まれる（APIキーで確認）。APIキーの単体モデル（Gemini 3.8 Flash）でも、Google ログインの Orchestrator でも届いた。
- Bridge は `update_steps` を Claude と同じ `TodoWrite`（`input.todos` の `content` / `status` / `activeForm`）に変換する（`describeAcpTool`）。未ロードの過去セッションを記録ファイルから読む経路（`readAntigravityTranscriptFile`）でも同じ変換をする（記録では `args.steps` が JSON 文字列）。`done` は `completed` にする。`skipped` と `failed` は、終わったステップとして `completed` にし、タイトルの末尾に `(skipped)` のように状態を付けたうえで、任意フィールド `outcome`（`skipped` / `failed`）を足す。アプリは既存のチェックリスト（`TodoWriteWidget`）で表示し、`outcome` があればアイコンを変えて（失敗は赤の ×、スキップは灰色の −）タイトルから接尾辞を外す。
- 出力のない結果行（`TodoWrite` / `Done`）はアプリで隠す。

互換性:

- プロトコルの追加はない。**古いアプリ + 新しい Bridge** でも `TodoWrite` はチェックリストで表示される（結果行の `Done` は残る。`outcome` は無視され、スキップ・失敗はタイトルの接尾辞で読める）。`ExitPlanMode` のプランカードも古いアプリでそのまま出る。**新しいアプリ + 古い Bridge** は、これまでどおり `update_steps` の汎用ツール行になる。

### 確認したこと

- APIキー: プローブで 4 ステップの作業を 1 通。`update_steps` の形とリプレイを確認。
- シミュレーターのアプリ（APIキーのテスト用 Bridge）: タイマーを待つ前後で返事が別の吹き出しになること、失敗（赤の ×）とスキップ（灰色の −）のステップの表示を確認。
- シミュレーターのアプリ（`--antigravity-login` のテスト用 Bridge、プロンプトは送らない）: 上の Orchestrator の会話を最近のセッションから開き直し、モデルが `Orchestrator (Neon)` に戻ること、計画がプランカードで出ること、チェックリストがリプレイされることを確認。
- Google ログイン（「例外」の手順。`--antigravity-login` のテスト用 Bridge に、シミュレーターのアプリ画面から 2 通）: 1 通目で `Orchestrator (Neon)` のセッション開始、承認、チェックリストの表示（0/4 → 4/4）、完了までを確認。2 通目は `settings.json` の実行役の指定が効くかの確認（効いた形跡はなく、未確定）。APIキーでは Orchestrator が出ないため。
- `settings.json` は確認のあいだだけ `/model` で変更し、終了後に元へ戻した。

## agy 1.5.15 / 1.5.16 での変化（2026-11-24、APIキー、agy 1.5.16）

1.5.12〜1.5.13 で記録した上の節のうち、次の点が変わっていた。プローブ（生の ACP）とテスト用 Bridge（WebSocket）の両方で確かめた。

トレース: [trace-open-turn-timer.ndjson](antigravity-acp/trace-open-turn-timer.ndjson)（タイマーが切れるまで開いたままのターン）、[trace-swarm-forwarded.ndjson](antigravity-acp/trace-swarm-forwarded.ndjson)（worker の会話を開かずに swarm が完走する）、[trace-workflow.ndjson](antigravity-acp/trace-workflow.ndjson)（`run_workflow` の子エージェントの承認）

### ターンが開いたままになる（1.5.15）

- タイマー（`schedule`）、裏に回ったコマンド、サブエージェント（`image-generator`、swarm、workflow）が残っている間、`session/prompt` は応答しない。作業が終わってモデルが続きを書いたあとで、合算したトークン数つきの `end_turn` が 1 回だけ返る。上の「自発的なターン」の形（プロンプトが先に返り、あとから `session/update` だけが届く）は、この種の作業では起きなくなった。
- 例外はデーモン扱いのコマンド（開発サーバーなど）。`run_command` の `rawInput.IsDaemon: true` で見分けられ、ターンはすぐ終わり、呼び出しは `in_progress` のまま残る（従来の形）。
- `usage_update` は、ツールを呼ぶ応答ではツール呼び出しの直前に、本文だけの応答では本文のあとに届く。つまり `usage_update` が届いた時点でまだ開いている呼び出しは、モデルが待たずに先へ進んだもの（裏で動いているもの）。
- 入力の `queue` はターンの終わりまで保留なので、タイマーや裏のコマンドが終わるまで送られない（`agy` の CLI も同じ扱い）。すぐ届けたいときは `steer`。

Bridge の対応:

- **待っているものを見せる**: プロンプトのターン中に `usage_update` が届いたら、その時点で開いている呼び出し（承認待ちを除く）をバックグラウンドの作業として `background_tasks` に載せる（`taskType` は従来どおり）。以前は「ターンが終わるまで載せない」だったので、開いたままのターンでは何を待っているのか分からなかった。
- **本文を分ける**: 裏の呼び出しが閉じたら、それまでの本文を先に確定する。待つ前の返事と、終わったあとの返事が 1 つの吹き出しにつながらない。
- **完了通知**: `IsDaemon` のコマンドは、完了通知を保留する理由にしない（5 分の待ちもしない）。バックグラウンドの一覧には残す。`IsDaemon` のないコマンドがターン終了後も開いている場合（1.5.14 以前）は、従来どおり 5 分まで保留する。
- **画像生成（不具合の修正）**: `image-generator` の結果は「起動したターンのあとの発言」からだけ拾っていたため、1.5.15 以降はカードが「生成中」のまま閉じなかった（画像は本文の添付としてだけ出ていた）。モデルが先へ進んだあとの発言なら同じターンの中でも拾う。入力の参照画像を取り違えないよう、ターン内で拾うのは起動より後に書かれたファイルだけにする。本体がパスを言わない場合の扱いは下の「サブエージェントの報告」。
- 自発的なターンの扱い（5 秒 / 30 秒の判定）は、デーモンのコマンドが終わったときと 1.5.14 以前のために残している。

### 子エージェントの承認が親に届く（1.5.16）

- swarm の worker と `run_workflow` の子エージェントの、承認が要るツール呼び出しは、**親の会話の `sessionId`** で届く。`toolCallId` は `<子の会話ID>:<呼び出しID>` になり、`tool_call` は `pending` から始まる。承認要求（`session/request_permission`）も同じ ID で親に届き、答えると子が先へ進む。承認が要らない呼び出しは届かない。
- クライアントが子の会話を `session/resume` で開いている場合、その子の承認は子の `sessionId` で届いた。同じ承認が親にも届くことはなかった（テスト用 Bridge で worker 1 人、承認 3 回）。
- これにより、worker の会話を開かなくても swarm は完走する。上の「Swarm」に書いた 60 秒の期限が今どうなっているかは確かめていない。
- `swarm` ツールの結果（worker の一覧、会話ID）は今も ACP に載らない。

Bridge の対応:

- worker の会話を開く動き（名簿を読んで `session/resume`、モードを揃える、ボードを出す）は変えていない。モードを揃えるのに会話を開く必要があるため。
- 会話を開く前（または開けなかったとき）に親へ届いた worker の呼び出しと承認には、`toolCallId` の会話ID を名簿と突き合わせて `swarmWorker` を付ける。名簿にない ID（workflow の子など）は名前なしで、通常の承認として出る。
- テスト用 Bridge で、worker 1 人の swarm（承認が worker 名つきで 1 回ずつ届く）と、`run_workflow`（子のファイル書き込みの承認）が完走することを確認した。

### そのほか

- `session/cancel` で、実行中のツール呼び出しが閉じられるようになった（changelog）。Bridge 経由では、実行中のコマンドの結果が `Failed` で 1 回だけ出て `interrupted` になった（生の ACP の順序は記録していない）。
- 開いたままのターンへの `steer`（タイマー待ちの間に 2 本目の `session/prompt`）は、これまでと同じ形だった。1 本目がすぐ `end_turn` で返り（今回は `usage` つき）、2 本目がタイマーが切れてモデルが書き終えるまで開いたままになる。
- 存在しない会話の `session/load` は `-32002`（`Session not found`）。Bridge はエラーコードに依存していない。
- `session/load` はリプレイが終わってから応答する（changelog）。Bridge は応答までをリプレイとして扱うので、変更は要らない。
- 「`agy` 側の対応待ち」の表を一巡した。`session/fork` / `rewind` / `truncate` / `delete` / `set_title`、`_antigravity/quota` は `-32601` のまま。承認の選択肢は `allow_once` / `reject_once` のまま。APIキーの `auto` は不可のまま。`sessionCapabilities` に追加はない。

### 過去の会話の記録ファイル（`transcript_full.jsonl`）

[agy ACP](https://antigravity.google/docs/cli/acp/) の `session/load` を再開時の情報源とし、不足分は同じプロファイル・会話の表示用ログで補う。Bridge は agy の内部 DB を開かず、元の会話やログを書き換えない。

- ツール呼び出しは `tool_calls[].name` と `tool_calls[].args`（`arguments` や `input` ではない）。値がそのまま入っている会話と、すべての値が JSON 文字列になっている会話（`"\"ls -la\""`、`"[{...}]"`）の両方がある。
- `USER_INPUT` の `content` は `<USER_REQUEST>…</USER_REQUEST>` に続けて `<ADDITIONAL_METADATA>` などが付く。
- 以前の読み取りは、ツールの入力が空になり、ユーザー発言がタグつきのまま出ていた。いまは `<USER_REQUEST>` の中身だけを出し、ツールはライブと同じ名前と入力（`Bash`、`Read`、`FileChange`、`TodoWrite`、`ExitPlanMode`、MCP の `mcp__…`）にする。ツールの結果は、すべての呼び出しの直後に同数の `GENERIC` が連続し、ステップ番号も連続する組だけを呼び出し順に対応づける。途中に別の行や欠番が入った場合は対応を推測しない。

#### 圧縮済みセッションの復元（agy 1.5.30）

- 会話の複製で [ACP の圧縮通知](https://agentclientprotocol.com/protocol/v1/prompt-turn)を有効にしても、再開時には `compaction_update` が届かなかった。圧縮前の発言と回答本文は届いたが、ツールとその結果、思考が省略されていた。ツールを挟まなくても `messageId` が変われば別の返答として確定する。ID のない旧バージョンでは従来のユーザー入力・ツール境界を使う。
- [antigravity-transcript.ts](../packages/bridge/src/antigravity-transcript.ts) は `brain/<会話ID>/.system_generated/logs/transcript_full.jsonl`（代替は `transcript.jsonl`）の先頭から最後の `CHECKPOINT` までを読む。0 からの `step_index` の連続、発言者・本文の順序、`step-N` 形式の ID があればその番号を照合する。同文の繰り返しは順番どおりに消費する。再生が途中で終わった場合、記録と合わない場合、ACP がツールも返す場合は保留した再生をそのまま流す。
- 一致したときはその範囲だけログから復元する。最後の境界より後の発言とツールの順序には ACP を使う。実際の境界はターンの途中にもあるため、ターン数だけで次の入力直前に置くと同じターン後半の回答まで隠れてしまう。Bridge 側で記録した ID・トークン数等は対応する境界に引き継ぎ、既存の `afterUserTurns` による境界は重ねて出さない。チェックポイントの `<summary>` がある場合、再開指示と直近の発言のコピーは表示しない。
- 画像生成の起動結果にある `conversationId` と `messages/*.json` の `sender` で報告を照合する。並列実行時の到着順に依存しない。ライブと同様に会話フォルダ直下の最初の画像をプレビューに使う。別の場所のファイル、リンク、ツール出力に偶然含まれるパスはログの添付に使わない。履歴の再生はギャラリーに再登録せず、画像解決を待つ間に再生が完了しても新着として配信しない。
- 圧縮後や未圧縮の会話でも、ACP が再生する `invoke_subagent` には生成担当の会話 ID がない。画像生成の起動と直後の受領記録だけを追加で調べ、空白を正規化した指示が会話内で一意で、`subagents/*.json` の ID・種別・担当（`Role`）が一致するときだけ、その報告からプレビューを補う。対応が曖昧な報告は使わない。チャットと履歴のどちらも、生成カードには完了結果の `savedPath` だけを登録する。`revisedPrompt` に含まれる参考画像や失敗時の診断文は出力として扱わない。
- アプリの履歴ウィンドウから消えた境界と、まだ見えている境界とで取得範囲を区別する。履歴のページ範囲とバージョン間の互換性は [context-compaction.md](context-compaction.md) を参照。

## サブエージェントの報告（2026-11-28、APIキー、agy 1.5.18）

`image-generator` のカードとバックグラウンドの件数が、生成が終わっても消えない不具合があった。実例では 18 体を並列に起動し、全員が 5 分以内に画像を返したのに、2 時間後も「実行中 18」のままだった。起動数の 18 は正しく、閉じ損ねていただけ。

### 原因

- 呼び出しを閉じる合図が「本体の発言に画像パスが出ること」だけだった。
- サブエージェントの報告（`send_message`）は本体のモデルにだけ届く。本体が報告を読んで黙って次へ進む（`read_file` で確かめる、コピーする）と、発言にパスが一度も出ない。
- 1.5.15 以降はターンが開いたままなので、ターン終了時の片付けも走らない。走っても、画像ができているのに「失敗」で閉じていた。

### ACP で見えるもの・見えないもの

- `invoke_subagent` の `tool_call` / `tool_call_update` には `rawInput`（`TypeName` / `Role` / `Prompt`）しかなく、起動直後に出力なしで `completed` になる。サブエージェントの会話IDは載らない。
- サブエージェントの報告が届いたことは ACP に流れない（`session/update` は本体の次の発言まで何も来ない）。
- `agy` 自身の記録は次のファイルにある。

```
~/.gemini/<プロファイル>/brain/<親の会話ID>/.system_generated/
  subagents/<サブエージェントの会話ID>.json   conversationId / subagentDescriptor { typeName, role } / state
  messages/<メッセージID>.json                 sender（会話ID） / recipient / timestamp / content
  messages/read.json                           既読の索引（読まない）
```

- `state` は報告を終えたあとも `SUBAGENT_STATE_ALIVE` のままで、完了の判定には使えない。
- 生成した画像は `brain/<親の会話ID>/` の直下に置かれ、報告の本文は先頭でそのパスを挙げる。本文には、保存を頼まれた先のパスや、やり直す前の画像のパスも出る。

### 判断: `subagents/*.json` と `messages/*.json` を読む（2026-11-28、所有者の決定）

Swarm と同じく、ACP に手段がない間だけ `agy` のファイルを読み取り専用で読む。読むのは上の 2 種類だけで、`image-generator` の呼び出しが開いている間に限る（[antigravity-subagents.ts](../packages/bridge/src/antigravity-subagents.ts)）。Swarm の 2 ファイルと違い、形式を約束する文書はない。読めなくなった場合は、従来どおり本体の発言だけで閉じる動きに戻る。

- **対応づけ**: 監視を始めた時点で既にあるファイルは過去のものとして無視する。新しく現れた `subagents/*.json`（`typeName` が `image-generator`）を、同じ `Role` で未対応の呼び出しに結びつける。同じ `Role` の呼び出しが複数あるときは、ファイルの更新時刻の順と呼び出しの順を合わせる。`Role` が合う呼び出しがないファイルと、書き込み途中で読めなかったファイルは、次の確認でもう一度見る。
- **閉じ方**: そのサブエージェントが `sender` のメッセージが現れたら、本文から `brain/<会話ID>/` 直下に実在する画像パスを拾い、先頭 1 件で `ImageGeneration` の `tool_result`（`completed`）を出す。1 件もなければ `failed` で閉じる。送り主のファイルがまだ対応づいていないメッセージは、対応づくまで取っておく。
- **本体の発言では閉じない**: 対応づいた呼び出しは、報告だけで閉じる。本体が先にできた画像に触れたとき、その画像でまだ生成中の別の呼び出しを閉じてしまうのを防ぐ。「パスのない返事で自発的なターンが終わったら、最も古い呼び出しを失敗にする」という推測も、対応づいた呼び出しには行わない。
- **従来の合図も残す**: 対応づいていない呼び出し（ファイルが読めない場合）は、これまでどおり本体の発言で閉じる。
- **残る制約**: ターンが終わってから 5 分たっても報告が来ない呼び出しは、従来どおり `failed` で閉じる。

### 確認したこと

- プローブで `invoke_subagent` を 1 回実行し、ACP の通知に会話IDも報告も載らないこと、上のファイルができることを確認した。
- 実例のセッション（18 体）のファイルを読み、18 体すべての報告と画像が対応づくことを確認した。
- テスト用 Bridge に WebSocket でつなぎ、2 体を並列に起動して「パスを言わずに done とだけ返す」よう指示した。2 件とも、本体の返事より前に、それぞれの画像で閉じた。
- 独立レビューで見つかった取り違え（本体の発言と報告が同じ画像で別々の呼び出しを閉じる、報告を対応づけの前に読み捨てる）を直し、テストを足した。

## agy 1.5.19〜1.5.26 での変化と対応（2026-12-08、agy 1.5.26）

2026-12-08 に `agy` 1.5.26 で ACP の機能宣言・挙動を一巡し、1.5.19〜1.5.26 の変更を Bridge とアプリに取り込んだ。

### `session/fork`（1.5.23）

- `initialize` の `agentCapabilities.sessionCapabilities.fork`（`{}` または `true`。`session_capabilities.fork` も許容）で宣言されるようになった。
- `session/fork { sessionId, cwd, mcpServers }` は**現在の会話末尾からのフォークのみ**に対応する。履歴リプレイなしで即座にアクティブなセッション（`{ sessionId, models, modes, configOptions, _meta }`）を返し、`currentModelId` を引き継ぐ。フォーク先を `session/load` すると親＋子の履歴がリプレイされる。
- 途中メッセージからのフォークや巻き戻し（`session/rewind`、`session/truncate`）は引き続き `-32601`。

Bridge の対応:

- `agy` が利用可能なとき、`session_list.protocolCapabilities` に `antigravity_fork_v1` を宣言する。あわせて、各セッションの `AntigravitySettings` に当該 `agy` の対応可否 `supportsFork?: boolean` を載せる（`sessionCapabilities.fork` ありで `true`、なしで `false`）。
- クライアントの `fork` メッセージで `targetUuid` を任意にした。Claude / Codex は従来どおり `targetUuid` 必須。Antigravity は省略または空文字のときだけ末尾フォークを実行し、非空の `targetUuid` が来た場合は `errorCode: "fork_failed"` を返す。
- `forkAntigravitySession`（[rewind-fork.ts](../packages/bridge/src/websocket/rewind-fork.ts)）は、対象セッションがアイドル・キュー空・`supportsFork: true` であることを検証したうえで、元セッションを稼働させたまま `AntigravityProcess.forkSession()` を呼ぶ。`AntigravityStore` のメタデータ（`model` / `permissionMode` / `modeBeforePlan` / `compactions` / `permissionGrants`）をフォーク先のプロバイダーセッション ID にコピーし、ワークスペース／ワークツリー／`additionalDirectories` を引き継いで新しい Bridge セッションを `session/load` で起動する（リプレイで会話メッセージが得られなかった場合のみ `SessionManager.seedForkedAntigravityHistory` で元セッションの履歴を補完する）。起動失敗時は新規セッションを破棄する。
- 成功時は `system`（`subtype: "session_created"`、`forked: true`、`sourceSessionId`、`antigravity` 設定つき）を返し、続けて `session_list` を送る。

アプリの対応:

- `ChatSessionCubit` に `supportsTailFork`（`isAntigravity && supportsAntigravityFork && antigravitySettings?.supportsFork != false`）と `canTailFork`（`supportsTailFork && status == ProcessStatus.idle && queuedInput == null`）を追加した。既存のメッセージ単位フォーク判定（`supportsFork`）は Claude 専用のままにし、Antigravity の過去メッセージに動かない途中フォークボタンが出ないようにした。
- `ClaudeSessionScreen` のオーバーフローメニューに、`canTailFork` のときだけ「セッションを分岐」（`ValueKey('menu_fork_session')`）を表示し、確認ダイアログ（`confirmForkSession`）から `targetUuid` なしの `fork` を送る。
- `session_created`（`forked: true`）のセッション切替時に `msg.antigravity` を確定設定として反映し、ファイル探索履歴も `copyExplorerHistory` で引き継ぐ。

### `autoReview` メタデータ（1.5.25）

- `initialize` の `agentCapabilities._meta.antigravity.autoReview: true` で宣言される。
- `auto` / `accept-edits` モードで自動承認されず確認へエスカレーションされたとき、`tool_call_update`（`pending`）の `update._meta` と `session/request_permission` の `params._meta`（および `toolCall._meta`）に `_meta.antigravity.autoReview` が付く。実測したペイロードは `{"decision":"escalated","mode":"accept-edits","trigger":{"type":"default_fallback"}}`（`reason` や `trigger.reason` / `trigger.rule` などの任意フィールドや未知の `trigger.type` もあり得る）。

Bridge の対応:

- `initialize` で `supportsAutoReview` を検知し、`session/request_permission` 受信時に `params._meta` → `toolCall._meta` → 先行した `tool_call_update` の `update._meta` の順で `_meta.antigravity.autoReview` を抽出する（swarm worker の承認要求を含む。未知のフィールドも保持）。
- `permission_request` のトップレベル任意フィールド `autoReview` と、`SessionSummary.pendingPermission.autoReview` に載せる（存在しないときはキーを省く）。

アプリの対応:

- `PermissionAutoReview` としてパースし、`autoReview.isEscalated`（`decision == "escalated"`）のときだけ、`ApprovalBar`・`SessionCardToolApprovalArea`・展開した `PermissionRequestBubble` にコンパクトなバッジ（`AutoReviewEscalationBadge`）でエスカレーション理由を表示する。
- `ja` / `en` / `ko` / `zh` の 4 言語に対応し、未知の `trigger.type` は読みやすい文言にフォールバックする。通常の `default` モードや plan 承認には表示しない。

### `agy usage --json`（1.5.22）

- print モード（`-p`）を使わずにプラン利用枠を取得する `agy usage --json`（`--output-format json` の短縮形）が追加された。JSON スキーマ（`command.data.groups[].buckets[]`）は `agy -p /usage --output-format json` と同一。
- Bridge（[usage.ts](../packages/bridge/src/usage.ts)）の `fetchAntigravityUsage` は `["usage", "--json"]` を先に実行し、古い `agy`（1.5.21 以前）でサブコマンド非対応エラー（`unexpected argument`、`unknown command`、未定義フラグ、`Usage of agy:` など）になった場合のみ `["-p", "/usage", "--output-format", "json"]` へフォールバックする。`ENOENT`、タイムアウト／シグナル終了、認証・ネットワーク等の実行時エラー、JSON パース失敗では二重実行せずそのままエラーを返す。タイムアウト（60 秒）と環境変数（`AGY_CLI_DISABLE_AUTO_UPDATE: "true"`、`BROWSER: "false"`）は両方とも従来どおり維持する。

### `edit_file` の複数ハンク編集（1.5.22）

- 組み込みの `edit_file` ツールが `Edits` 配列で 1 ファイルへの複数箇所の非重複編集をアトミックに適用できるようになり、`session/request_permission` の `toolCall.content` に同一ファイルに対する複数の `{ type: "diff", path, oldText, newText }` ブロックが届くようになった。
- Bridge（[antigravity-process.ts](../packages/bridge/src/antigravity-process.ts)）の `buildUnifiedDiff` / `fileChangesFromContent` で同一ファイルパスの複数 diff ブロックを 1 件の `FileChange`（単一の `---` / `+++` ヘッダー＋統合した複数ハンク）にまとめ、別ファイルは順序を保って分離する（`add` / `update` の判別、変更のないハンクの除外、`changesFromLocations` の重複排除も行う）。

### そのほかの確認事項（1.5.19〜1.5.26）

- **`read_file` と MCP ツールの出力復元（1.5.19）**: 成功した `read_file` と MCP ツール呼び出しの出力が、ライブと `session/load` リプレイの `tool_call_update` に再び含まれるようになった。
- **HTTP MCP サーバー対応**: `initialize` の `mcpCapabilities.http: true` を確認。
- **`session/load` のモデル復元**: `session/load` で以前のモデルが復元されるようになった。一方、承認モードは引き続き `default` に戻るため、Bridge の `AntigravityStore` による復元は維持している。
- **`session/list` から他アプリの会話を除外（1.5.20）**: デスクトップ版など他アプリの会話が `session/list` に混ざらなくなり、`session/load` / `session/resume` でも `-32002` で事前に拒否される。
- **未知の `sessionId` エラーを `-32002` に統一（1.5.23）**: `session/prompt`、`session/set_model`、`session/set_mode`、`session/set_config_option` に存在しない `sessionId` を渡したときのエラーコードが `-32602` から `-32002` に統一された。
- **スラッシュコマンド**: `available_commands_update` に `/teamwork` と `/boost` が追加されていることを確認。
- **対応待ち項目の再確認（1.5.26）**: `session/rewind`、`session/truncate`、`session/delete`、`session/set_title`、`_antigravity/quota` は `-32601` のまま。費用（USD）、承認選択肢の `allow_always`、APIキーでの `auto`、Orchestrator の実行役設定、swarm 結果・サブエージェント報告の ACP 通知も未対応のまま。
- **クライアント設定 MCP の遅延ロード化（1.5.26）**: `agy acp` へ `mcpServers` で渡すクライアント設定 MCP サーバーのツールは、1.5.26 からデフォルトで `call_mcp_tool` 経由の遅延ロードになった。Bridge は 4 ツールのみのセッション間メッセージングサーバー（`ccpocket`）を即座に見せるため、`session/new` / `session/load` / `session/fork` のパラメータに `_meta: { antigravity: { eagerMcpServers: ["ccpocket"] } }` を付与する（古い `agy` は未知の `_meta` を無視）。また 1.5.26 でクライアント MCP の env / ヘッダー / トークンの会話・フォークへの永続化防止と `mcp_config.json` との名前衝突防止も入った。

## agy 1.5.27 での変化と対応（2026-12-09、agy 1.5.27）

2026-12-09 に `agy` 1.5.27 で ACP を再検証し、マルチモーダル入力（音声・動画・PDF）対応を Bridge とアプリに取り込んだ。

### マルチモーダル入力（PDF・音声・動画、1.5.27）

- `initialize` の `agentCapabilities.promptCapabilities.audio` が `true` になった（`{"image":true,"audio":true,"embeddedContext":true}`）。
- `session/prompt` で以下が受理されることを実測確認した:
  - インライン音声ブロック: `{ type: "audio", data: "<base64>", mimeType: "audio/..." }`
  - 埋め込みメディアリソース: `{ type: "resource", resource: { uri, mimeType: "audio/*" | "video/*" | "application/pdf", blob: "<base64>" } }`
  - 不正・サイズ超過メディアは送信前に JSON-RPC `-32602` で即時拒否される。

Bridge の対応:

- `agy` 利用可能時に `session_list.protocolCapabilities` へ `antigravity_media_v1` を宣言し、各セッションの `AntigravitySettings` に `supportsMediaAttachments?: boolean`（`promptCapabilities.audio === true` のとき `true`）を載せる。
- `ClientMessage`（`type: "input"`）に任意フィールド `attachments?: Array<{ base64, mimeType, name? }>` を追加した（既存の `images` は変更しない）。`audio/*` は ACP の `audio` ブロック、`application/pdf` と `video/*` は埋め込み `resource` ブロックへ変換して `session/prompt` に送る。
- Bridge 側でも最大 5 件・1 ファイル 20 MB・合計 25 MB、および MIME 種別（`application/pdf` / `audio/*` / `video/*`）を検証し、非対応プロバイダー（Claude / Codex）や古い `agy`（1.5.26 以前）では履歴へ記録せず `input_rejected` + `error` を返す。履歴の `user_input` には base64 を含めないメタデータ（`attachments: [{ name, mimeType, size }]`）のみを保持する。

アプリの対応:

- `BridgeService.supportsAntigravityMedia` と `ChatSessionCubit.supportsMediaAttachments`（Antigravity セッション・`antigravity_media_v1`・`supportsMediaAttachments != false`）を追加した。
- 既存の `file_selector` を使い、添付シート（`ImageAttachmentSheet`）に対応セッション時のみ「PDF・音声・動画を添付」を追加。コンポーザー上部のプレビューチップ（削除可）と送信済み `UserBubble` の添付チップ（PDF / 音声 / 動画アイコン・ファイル名・サイズ）を表示する（`ja` / `en` / `ko` / `zh` 4 言語対応）。
- `file_attachments_v1` の Bridge では、入口が「ファイルを添付」になる。PDF・音声・動画は引き続き直接送り、それ以外は [Bridge に保存してパスで渡す](chat-file-attachments.md)。

### 共有許可ルール管理と承認履歴（2026-12-09、`agy` 1.5.27）

- `agy acp` 1.5.27 でも `session/request_permission` の選択肢は `allow_once` / `reject_once` のみ（`allow_always` 未対応）。
- 1.5.27 の `agy acp` で許可ルールの実適用先を実測確認した:
  - `~/.gemini/antigravity-cli/settings.json` の `permissions` は `agy acp` では効かない（CLI の対話 TUI / `-p` のみ）。
  - `~/.gemini/config/config.json` の `userSettings.globalPermissionGrants.{allow,ask,deny}` は `agy acp`（既定プロファイル・分離 `--gemini-dir` とも）で効き、**稼働中セッションのまま書き換えても即座にホットリロードされる**（再起動不要）。
  - `~/.gemini/config/projects/<UUID>.json` は ACP の `cwd` だけでは効かなかった。
- Bridge（[antigravity-permissions.ts](../packages/bridge/src/antigravity-permissions.ts)、[handlers/antigravity-permissions.ts](../packages/bridge/src/websocket/handlers/antigravity-permissions.ts)）:
  - ユーザー承認が必要になった `session/request_permission` を全アクション種別（`command` / `mcp` / `read_file` / `write_file` / `read_url` / `execute_url` / `download_url`）について `~/.ccpocket/antigravity-approval-history.json` に集約記録する（発生回数・セッション ID・モード・`autoReview`・直近判定・推奨ルール候補・`Ask`/`Deny` 衝突ヒント付き）。
  - `get_antigravity_permissions` / `update_antigravity_permission` / `dismiss_antigravity_approval_history` で `~/.gemini/config/config.json` の `userSettings.globalPermissionGrants` を未知フィールド保持＋アトミック書き込み（tmp → rename）で更新し、`antigravity_permissions` を返す。`agy` 利用可能時に capability `antigravity_permissions_v1` を宣言する。
- アプリ（[antigravity_permissions_screen.dart](../apps/mobile/lib/features/antigravity_permissions/antigravity_permissions_screen.dart)）:
  - 承認履歴（セッション別グループ・ワンタップ Allow 追加・候補切替／自由編集・非表示／クリア）と登録済みルール（`Allow` / `Ask` / `Deny` 切替・検索・手動追加・削除）を管理する画面を追加。
  - 設定 › エージェント › 「Antigravity の許可ルール」、Antigravity チャットの権限モード選択メニュー（モバイルボトムシート・デスクトップパレット）、Antigravity チャットの右上メニュー（`⋮`）の 3 箇所から開ける。古い Bridge では画面内で更新案内を表示する。

### そのほかの確認事項（1.5.27）

- 長時間会話（64 ステップ超）での `tool call id ... not found in map` / `/compact` 失敗修正、Swarm worker の `<subagents>` 誤継承・ボード未読 `@mention` 読み飛ばし修正、`agy usage` のクラッシュ修正、ディスク残量不足時の通知メモリバッファリングが CLI 側に入った。
- CLI `--effort` に `none` が追加された（ACP の現行モデル `thought_level` 選択肢には未出現）。
- 対応待ち項目（`session/rewind` / `truncate` / `delete` / `set_title` / `_antigravity/quota`、費用、`allow_always`、APIキーの `auto`、Orchestrator の実行役設定、サブエージェント報告の ACP 通知）は 1.5.27 でも変化なし。

## バックグラウンド待機の表示（2026-12-13、agy 1.5.30）

Google ログインのテストセッションで20秒の `schedule` を設定すると、設定完了の本文と `usage_update` の後、タイマーが発火するまで約16秒間更新が止まった。発火後に `tool_call_update`、続きの本文、最後に `end_turn` が届いた。ACP v1 の応答とこの版の拡張には、この間の待機だけを表す状態がない。

- Bridge はプロンプト中の `usage_update` でバックグラウンドに移ったタイマーまたはデーモン以外のコマンドがある場合、5秒間動きがなければ待機と推定する。ツール呼び出しの直前にも `usage_update` が届くため猶予を設ける。待機に入ると直前の返答を履歴に確定し、本文・思考・ツール更新・ステア・承認待ち・中断・ターン終了で待機を解除する。
- `session_list.sessions[]` の省略可能な `waitingForBackground: true` で表示だけを切り替える。カードは点滅を止め、ツールチップを `Waiting` にして件数を残す。ターンは `running` のままなので、入力キュー、ステア、割り込み、完了通知の条件は変わらない。旧アプリはこの値を無視し、旧Bridgeでは値がないため従来の表示になる。

## 未検証

- Orchestrator のセッションを plan モードにしたとき、計画の文書と `exit_plan_mode` の両方が出るか（Orchestrator は Google ログインが要る）
- worker の会話を開いているときの、承認の 60 秒の期限（1.5.16）
- 画像生成で、返事に画像のパスが出なかった場合（カードはターン終了後 5 分で失敗扱いになる。従来どおり）
- 保存ログから呼び出しと結果の対応が取れない場合は結果を省く。未回答で終わった質問は素の `ask_question` の行、画像生成は完了扱いのカードで出す。
- 無料枠の APIキーで `agy` が動くか
- 無効なキーでプロンプトを送ったときの挙動（Google ログイン側に落ちないか）。確かめるには禁止側の送信になりうるので、検証しない
- 既定プロファイルで `authenticate` を送ったときの影響と、`oauth-personal` へ戻す経路
- Google AI プラン付属の Cloud クレジットが、`agy` の APIキー経由の利用に適用されるか（AI Studio の課金ページでクレジット残高が減ったことを確認する。費用の反映に数時間以上かかる）

## 実装の要点

### Bridge

- [antigravity-process.ts](../packages/bridge/src/antigravity-process.ts): `agy acp` の起動、ACP の往復、Bridge メッセージへの変換。`CodexProcess` / `SdkProcess` と同じイベント（`message` / `status` / `exit` / `input_ready`）を出す。
  - ツール呼び出しは既存の表示に合わせる。コマンド実行は `Bash`、ファイル編集は `FileChange`（`oldText` / `newText` から共通 prefix/suffix を O(N) で分離した上で unified diff を作り、同一ファイルに対する複数 diff ブロックは 1 件の `FileChange` に統合する）。ツール完了時の `content` に画像ブロック（スクリーンショット等）が含まれる場合は `rawContentBlocks` として渡し、画像表示とギャラリー登録につなげる。
  - 承認リクエストは、コマンド・ファイル編集・MCP ツールに `availableDecisions: ["accept", "acceptForSession", "decline"]` を付ける（それ以外のツールと、セッション中許可の対象外のファイル編集は `accept` / `decline`。対象は「制約」の節）。`agy` 1.5.25 以降の `_meta.antigravity.autoReview` がある場合は、任意フィールド `autoReview` を `permission_request` と `SessionSummary.pendingPermission` に載せる。
  - 拒否・キャンセル時は `tool_result`（`permissionOutcome: "rejected"`）を出す。`agy` は拒否後に何も言わずターンを終えるため。
  - モードは Claude と同じ `PermissionMode`（`default` / `acceptEdits` / `auto` / `plan`）に対応づける。
  - 新規セッションでモードの指定がなければ、アカウントに `auto` があるとき `auto` で始める（`agy` CLI の既定に合わせる。ACP のセッション自体は `default` で始まる）。アプリの新規セッション画面も、保存済みの選択がなければ `auto` と、アカウントの既定モデルを初期値にする。
  - ターン実行中の入力は、クライアントが `delivery` を指定したときだけ Bridge が扱う。`queue` はターン終了まで保留し、`steer` はそのまま送る（`agy` が実行中のターンに合流させる）。指定がなければ従来どおりすぐ送る。
  - `bypassPermissions` は Bridge 側のモード。ACP のモードは `default` のまま、承認リクエストに Bridge が `allow_once` で答える。`auto` のないアカウントでも使える。
  - MCP ツール（`call_mcp_tool`）は Claude と同じ `mcp__<サーバー>__<ツール>` の名前で出し、入力は `Arguments` の中身にする。「常に許可」は Bridge がサーバーとツールの組で覚える（引数が違っても効く。セッションの間だけ）。
  - `agy` が自分で始めたターン（タイマーやバックグラウンドタスクでの再開）も実行中として扱う。プロンプトが出ていないときに発言・思考・新しいツール呼び出し・承認リクエストが届いたら `running` にし、`usage_update` のあと 5 秒何も届かなければ `result`（`success`、トークン数なし）と `idle` を出す。拒否したツール呼び出しが失敗で閉じたあとも同じ。承認待ちの間は終わらせない。早く終わらせてしまった場合は、次に届いたメッセージでまた `running` になる（`auto` モードの Google ログインでは未検証）。割り込みは `session/cancel` を送ってその場で `interrupted` にする。この間に送った入力はそのターンに合流し、その `session/prompt` の応答でターンが終わる（単体テストのみ。`agy` では未確認）。
  - 正常に終わったターンで開いたままのツール呼び出し（タイマー、バックグラウンドのコマンド）は覚えておき、あとから届く結果を元の呼び出しに付ける。キャンセルやエラーで終わったターンの呼び出しは捨て、遅れて届いた結果は無視する。
  - ターンが終わっても閉じていない呼び出しを、バックグラウンドの作業として `background_tasks` で送る（Claude / Codex と同じメッセージ。`taskType` は `antigravity_timer` / `antigravity_terminal`、`description` にタイマーの文かコマンド）。そのターンの中で始まった呼び出しは、モデルが待たずに先へ進んだと分かった時点（次の `usage_update`）で載せる（agy 1.5.15 以降はターンが開いたままになるため。「agy 1.5.15 / 1.5.16 での変化」）。
  - バックグラウンドの呼び出しが閉じたら、`agy` の出力を待たずに `running` にする（出力が届くまで 2〜8 秒あるため）。30 秒何も届かなければ、`result` を出さずに `idle` へ戻す。
  - 完了の push 通知は、`agy` が自分で続きを始める見込みがある間は保留する（`AntigravityProcess.expectsFollowUp`。保留と解放は Claude と同じ `BackgroundCompletionGate`）。見込みがあるのは、タイマーが残っている間と、バックグラウンドのコマンドが残っていてターンの終わりから 5 分以内の間。5 分を過ぎたコマンドは終わらないもの（開発サーバーなど）とみなし、保留していた最後の完了を通知する。`IsDaemon` の付いたコマンドは最初から保留の理由にしない（agy 1.5.15 以降、デーモンでないコマンドはターンを開いたままにするので、この 5 分の待ちが要るのは 1.5.14 以前だけ）。Claude はシェルでは保留しないが、`agy` はコマンドが終わると必ずモデルを起こすので扱いを変えている。画面の完了表示と状態はこれまでどおり出る。
  - 質問は `AskUserQuestion` の承認リクエストにして、回答を elicitation の `content` に変換する。
  - plan モードのターンが計画の文書を書いて終わったら、本文用の `ExitPlanMode`（`assistant` の `tool_use`）と `ExitPlanMode` の承認リクエストを出して `PlanCard` を表示する。承認で plan に入る前のモードへ戻し、上記の固定文を送る。拒否に文が付いていればそれを送り、plan モードのまま続ける。
  - 読み取り・検索・取得のツールは `Read`（`StartLine`/`EndLine` を `offset`/`limit` に変換） / `Grep` / `WebSearch` / `WebFetch` として出す。ワークスペース配下は相対パス、`brain/` 配下の文書はファイル名だけで表示する。
  - `invoke_subagent`（`TypeName: "image-generator"`）は Codex と同じ `ImageGeneration` として出し、起動直後の `completed` では閉じずにバックグラウンドタスク（`antigravity_agent` / `image-generator`）として完了通知を保留する。後続のアシスタント応答（agy 1.5.15 以降は同じターンの中の、モデルが先へ進んだあとの発言。起動より後に書かれたファイルに限る）で当該セッションの `brain/<セッションID>/` またはワークスペース配下に実在する画像ファイルパスが届いた時点で `tool_result`（`status` / `revisedPrompt` / `savedPath`）を出してカード表示・ギャラリー登録につなげる（`session/load` 再開時はギャラリーへの重複保存を行わず、同じ応答内の Markdown 埋め込み画像も重複添付しない）。本体がパスを言わなくても、サブエージェントの報告のファイルで閉じる（「サブエージェントの報告」）。
  - コンテキスト使用量（`usage_update`）は設定オブジェクトの `contextUsage` に入れる。実行中はターンの終わりにまとめて送り、アイドル中（`session/load` 完了直後など）は即時に送る。
  - コンテキスト圧縮は、`/compact` 送信時に `status: "compacting"` を出してターン完了時に `context_compaction`（`trigger: "manual"`）を生成するほか、通常ターン中の `usage_update` の大幅減少から自動圧縮（`trigger: "auto"`）も検知する。再開時は照合済みの `CHECKPOINT` を優先し、照合できないときは記録したターン位置で再送する。
  - 過去履歴閲覧（`get_session_transcript` / 「以前のやり取りを見る」）は直近の `SessionInfo.acpTranscript` を使う。5,000 件を超えた場合は、破棄した発言・回答本文の順序を含むハッシュと接続位置を確認して、古い部分だけを保存ログから補う。未ロード時は表示用ログを読む。
  - `result` に `thoughtTokens`、`duration`、`toolCalls`、`fileEdits` を付ける。
- [antigravity-store.ts](../packages/bridge/src/antigravity-store.ts): `agy` が `session/load` で戻さない情報（Sozoro で付けた名前、最後に使ったモデル、`permissionMode`、`modeBeforePlan`、コンテキスト圧縮境界 `compactions`）を `~/.ccpocket/antigravity-sessions.json` に保存し、再開時や最近のセッション一覧に反映する。
- [antigravity-sessions.ts](../packages/bridge/src/antigravity-sessions.ts): 短命の `agy acp` で `session/list` を呼び、最近のセッション一覧に載せる（15 秒キャッシュ）。Worktree 配下のセッションはメインリポジトリの `projectPath` に正規化し（`WorktreeStore` またはパス規約）、Worktree が削除済みでも `resume_session` 時にメインリポジトリのパスへ自動フォールバックして再開できるようにする。`resolve_session_link` にも対応する。
- 環境変数:

| 変数 | 意味 |
|------|------|
| `SOZORO_ANTIGRAVITY_API_KEY` | Gemini APIキー。設定すると APIキー用プロファイルで動く |
| `SOZORO_ANTIGRAVITY_REQUIRE_API_KEY` | `1` で、APIキー認証を確認できない限りプロンプトを送らない（エージェント検証用） |
| `SOZORO_ANTIGRAVITY_BIN` | `agy` の実行ファイル（既定 `agy`） |

- プロトコルの追加:
  - `provider: "antigravity"`（`start` / `resume_session` / `list_recent_sessions`）
  - クライアント → Bridge: `set_antigravity_model {sessionId, model}`、`list_recent_sessions.includeAntigravity`
  - Bridge → クライアント: `system` の `init` / `antigravity_settings` に `antigravity`（現在のモデル、選べるモデルとモード、認証方式）。セッション概要に `antigravitySettings`
  - 機能宣言 `antigravity_v1`（`agy acp` が使えるマシンでだけ出す）
  - `antigravity_v2` で追加したもの:
    - クライアント → Bridge: `set_antigravity_settings {sessionId, model?, thoughtLevel?}`（`model` は系統）、`get_antigravity_catalog {requestId?}`
    - Bridge → クライアント: `antigravity_catalog {requestId?, catalog?, error?}`
    - `start` の `model` に系統も指定できる。`effort` を思考レベルとして使う。`additionalWritableRoots` を `additionalDirectories` として渡す
    - 設定オブジェクトに `baseModel`、`modelOptions`（系統ごとの `thoughtLevels`）、`thoughtLevel`、`thoughtLevels`、`tier`、`contextUsage`、`agentVersion`
    - `system` の `init` / `supported_commands` に `slashCommandDescriptions`
    - `permissionModes` に `bypassPermissions` が入る
  - `antigravity_fork_v1`（agy 1.5.23+）で追加したもの:
    - 機能宣言 `antigravity_fork_v1`（`agy` 利用可能時）、`AntigravitySettings.supportsFork`（`sessionCapabilities.fork` の有無）
    - クライアント → Bridge: `fork {sessionId}`（`targetUuid` 省略で末尾フォーク。非空の `targetUuid` は `fork_failed`）
    - Bridge → クライアント: `system`（`subtype: "session_created"`, `forked: true`, `sourceSessionId`, `antigravity`）
  - `autoReview`（agy 1.5.25+）: `permission_request` と `SessionSummary.pendingPermission` に任意フィールド `autoReview`（`decision` / `mode` / `reason` / `trigger`）
  - `antigravity_permissions_v1`（2026-12-09 追加）:
    - 機能宣言 `antigravity_permissions_v1`（`agy` 利用可能時）
    - クライアント → Bridge: `get_antigravity_permissions` / `update_antigravity_permission` / `dismiss_antigravity_approval_history`
    - Bridge → クライアント: `antigravity_permissions { requestId?, configPath?, permissions?, history?, error? }`
- 明示エラーを返す操作: 途中メッセージからのフォーク（`targetUuid` 指定）、巻き戻し、メッセージ編集、サンドボックス切替、ゴール、Codex / Claude 用の設定変更。

### 利用枠切れ（2026-12-28 追加）

- `agy` 1.6.4 の `agy acp` は、枠を使い切ってもエラーを返さない。`"\n⚠ Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 1h23m48s.\n"` という独立した `agent_message_chunk` を1つ送り、`session/prompt` には通常の `end_turn` を返す（Google ログインで枠切れ中に採取）。Claude / GPT 系の枠は `5-hour third-party usage limit reached. … Resets in 4h27m6s.`（`agy` のログで確認。ACP 上の形は未採取）。
- Bridge はチャンク全体が通知文のときだけ枠切れと判定し（`parseAntigravityQuotaNotice`）、本文としては出さずにターンを `result` の `error` で終える。返答の中での引用や、続きのあるターンは対象外。`session/load` の再生では従来どおり本文として出す。
- サブエージェントの報告などで `agy` が自分で始めたターンは、枠切れのあとに `usage_update` が来ない。通知を受けた時点で終わらせる（それまでは「実行中」のまま残っていた）。
- 解除までの入力は [usage-limit-queue.md](usage-limit-queue.md) のキューで保持する。
- 枠切れ中に AI クレジットの有効化やプラン変更をしても、Bridge は解除時刻まで保持を続ける。すぐ使うにはセッションを停止して再開する。

### 利用量（2026-11-19 追加、11-27 削除、12-01 復活、12-08 `agy usage --json` 移行）

- `agy usage --json`（agy 1.5.22 以降。非対応の古い `agy` では `agy -p /usage --output-format json` にフォールバック）は CLI 自身が答えるコマンドで、モデルを呼ばず会話も作らない（`num_turns: 0`、トークン 0）。`command.data.groups[]` に枠のグループ（`Gemini Models`、`Claude and GPT models`）があり、各 `buckets[]` に `window`（`5h` / `weekly`）、`remaining_fraction`、`reset_time` が入る。
- Bridge は `get_usage` の結果に、グループごとの項目（`provider: "antigravity"`、`label` にグループ名）を足す。Claude / Codex の結果を先に返し、Antigravity の値が変わっていれば同じ `usage_result` をもう一度送る。
- 読むのは、クライアントが利用量を求めたときに前回から 15 分以上たっている場合と、利用者が更新を押したとき（`get_usage.refreshAntigravity`、1 分に 1 回まで）だけ。タイマーでは動かさない。APIキー認証と `SOZORO_ANTIGRAVITY_REQUIRE_API_KEY` の Bridge では実行しない。
- アプリは「使用量」画面に全グループを、セッション一覧ヘッダーには Gemini のグループだけを出す。ヘッダーは 3 つ並ぶと名前の代わりにアイコンを使う。
- 読める Bridge は capability `antigravity_usage_v1` を出す。ない Bridge（削除していた 1.122.1〜1.123.1 を含む）では、アプリは「更新で取得」の案内の代わりに「Antigravity 側で確認」の案内を出す。値が届けばバーはどの Bridge でも表示する。

経緯と根拠:

- 2026-11-19 に追加。2026-11-27 に削除（de8fd396）。Google AI Developers Forum #203283（[ToS clarification: read-only agy -p /usage & /credits from ACP clients](https://discuss.ai.google.dev/t/tos-clarification-read-only-agy-p-usage-credits-from-acp-clients-or-native-quota-surface/203283)）の 11-23 の回答で、読み取り専用でもサードパーティから `agy -p` を呼ぶのはコンシューマープランで非サポートとされたため。
- 2026-12-01 に復活（所有者の決定）。同日、[規約](https://antigravity.google/terms)第6項と [FAQ](https://antigravity.google/docs/faq) が、改変していない CLI のヘッドレスモード（`agy -p`）を別のハーネスから呼ぶことを許可する内容に改まった（上記「最重要: 検証時の認証ルール」の経緯）。
- 2026-12-08 に `agy usage --json`（agy 1.5.22 で追加された専用サブコマンド、`-p` を使わない）を優先実行し、古い `agy` のみ `-p /usage` にフォールバックする形へ移行した。
- 未解決の点: 規約と FAQ は `/usage` を名指ししていない。Forum #203283 の 11-23 の回答は訂正されていない（2026-12-01 時点。根拠にしていた FAQ の項目は消えている）。規約や FAQ が再び変わったら見直す。
- ACP に公式のクォータ取得手段（[antigravity-cli#1793](https://github.com/google-antigravity/antigravity-cli/issues/1793)、[antigravity-cli#1968](https://github.com/google-antigravity/antigravity-cli/issues/1968)）が追加されたら、取得元をそちらに置き換える。追跡は [ccpocket#370](https://github.com/K9i-0/sozoro/issues/370)。

### 制約

- 再開（`session/load`）すると承認モードが `agy` の既定（`default`）に戻る（モデルは `agy` 1.5.26 で復元されるようになったが、古い `agy` との互換のためモデルも含め）、Bridge が保存しておいたモデル・承認モード（`bypassPermissions` や plan 前のモードを含む）を設定し直す。Bridge を通さずに使った会話は既定のモデル・モードで再開する。
- 最近のセッション一覧で Antigravity の行が混ざるのは（プロバイダー未指定時は）先頭ページだけ。タイトル検索・プロジェクトパス・マルチフォルダプロジェクト（`projectId`）・ピン留めのみ・名前付きのみ・期間の絞り込み、および会話ごとのピン留めに対応する。プロバイダーを Antigravity に絞った一覧はページ送りできる。
- 送信済みプロンプトの取り消し（停止時の入力の巻き戻し）、巻き戻し、途中メッセージからのフォーク、メッセージ編集はできない（ACP に手段がない。会話末尾からのフォークは `agy` 1.5.23 以降で対応）。
- プランの利用枠（5 時間 / 週）は Google ログインのときだけ表示する（下記「利用量」）。APIキーではプランの枠がないので、認証方式・`agy` のバージョン・セッションごとのコンテキスト使用量だけを出す。
- 費用（USD）は出ない。`agy` が金額を返さない。
- ACP の再生だけでは元の発言時刻を復元できない。照合できたログのユーザー発言・圧縮境界では記録時刻を使う。拒否した編集は「File change failed」と表示される。
- `agy` の承認は「今回だけ許可」「拒否」の 2 択。「常に許可」は Bridge が受け持つ: 選ぶと、そのセッションの間（および同じセッションを再開したあとも `antigravity-sessions.json` から引き継いで）、安全な単一コマンドは CLI と同様にバイナリ＋サブコマンドのプレフィックス単位（複合コマンド・ラッパー・破壊的コマンドは完全一致）、ファイル編集はセッションの作業ディレクトリ（プロジェクトまたはワークツリーと、追加したディレクトリ）内の編集、MCP ツールはサーバー＋ツール単位で Bridge が `allow_once` で答える。別セッションには引き継がない。ファイル編集の許可は作業ディレクトリの外（リンクは解決して比べる）、`.git` 配下と `HEAD` という名前のファイル（git が設定やフックに書かれたプログラムを実行し、Bridge 自身も `git status` などを実行するため。`HEAD` は `objects/`・`refs/` と並ぶと、そのディレクトリが `.git` なしでもリポジトリとして扱われる）、`~/.ccpocket`、`~/.gemini` には効かない。これらへの編集は毎回確認し、その承認カードには「セッション中許可」を出さない（[antigravity-permissions.ts](../packages/bridge/src/antigravity-permissions.ts) の `isSessionEditGrantPath`）。

### アプリ

- 3 つ目のチャット画面は作らず、Claude 用の画面を使う（モードが Claude の権限モードにそのまま対応するため）。
- 新規セッションの Antigravity タブ、プロバイダーフィルター、モデル切替は、Bridge が `antigravity_v1` を宣言しているときだけ出す。
- `antigravity_v2` の Bridge では、新規セッション画面でモデルの系統・思考レベル・承認モード（アカウントで使えるもの）を選べる。一覧は画面を開くたびに `get_antigravity_catalog` で取る。古い Bridge では承認モード 3 種だけを出し、モデルは開始後に切り替える。
- チャット画面のモデルのチップは「系統 · 思考レベル」を表示し、シートで両方を切り替える（思考レベルを持たないモデルへ切り替えたときは `thoughtLevel` をクリアする）。
- チャット画面の実行中は、思考ストリーミング中に `ThinkingBubble` をライブ表示し、最下部に現在実行中のツールまたは思考状態のアクティビティバー（`Thinking...` / `Running: ...` / `Editing ...` 等）を出す。結果が `Done` のみの冗長な `Read` 結果行は非表示にする。
- 上部の使用量バーにトークン（`thought` トークンを含む）、所要時間、コンテキスト使用率を横スクロール可能な形で出す。セッション一覧のカードにもコンテキスト使用率を出す。
- 承認バーの「常に許可」ボタンは、Antigravity ではセッション内のみ有効であることを示すため「セッション中許可」（`approveSessionMain`）のラベルを使う。`auto` / `accept-edits` モードからエスカレーションされた承認要求（`autoReview.isEscalated`）では、承認バー・セッションカードの承認欄・展開した承認バブルに理由バッジ（`AutoReviewEscalationBadge`）を出す（通常の `default` モードや plan 承認には出さない）。
- チャット画面のオーバーフローメニューに、Bridge が `antigravity_fork_v1` を宣言し、当該セッションが `supportsFork != false`・アイドル・キュー空のときだけ「セッションを分岐」を出す（会話末尾からのフォークのみ。過去メッセージ単位のフォークボタンは出さない）。
- 設定の利用量の欄に、プラン名・認証方式・`agy` のバージョンを出す。
- 設定の「エージェント」に、新規セッション画面へ Antigravity のタブを出すかどうかの切替がある（既定はオン）。既存の会話の一覧表示には影響しない。タブの順序の設定で Antigravity の位置も並べ替えられる（保存済みのタブ一覧に `antigravity` が位置として入る。Codex / Claude と違い、有効・無効はこの一覧では決まらない）。

### 確認したこと（2026-11-19、APIキー認証、テスト用 Bridge）

- Bridge に WebSocket で直接つなぎ、開始、応答、タイトルの自動設定、ファイル編集とコマンドの承認・拒否、モード切替、モデル切替、`auto` 不可時のエラー、画像つき入力、割り込み、停止、再開と履歴の復元、最近のセッション一覧を確認した。
- iOS シミュレーターのアプリから、Antigravity タブでのセッション開始、モデル切替、承認バー（「拒否」「今回だけ許可」の 2 つ）での承認と拒否、最近のセッション一覧からの再開を確認した。
- Google ログイン認証での動作は、エージェントからは確認していない（規約上できない）。同じコード経路で `authenticate` を送らないだけの違いだが、人間の手で一度確認すること。

## `agy` 側の対応待ち（サポートされたら実装する）

`agy` に手段がなく、Claude / Codex との差として残っているもの。`agy` を更新したら下の「確認方法」で調べ、使えるようになっていたら実装して他のプロバイダーに揃える（2026-12-09、agy 1.5.27 時点で再確認）。

| 機能 | 足りないもの | 確認方法 | 実装するときの入口 |
|---|---|---|---|
| 巻き戻し（会話・コード） | 会話を途中まで戻す ACP メソッド。`session/rewind`、`session/truncate` は `-32601` | `initialize` 応答の `sessionCapabilities` に新しい項目が増えていないか。メソッドを直接呼んで `-32601` 以外が返るか | `session.ts` の `Rewind is not supported for Antigravity sessions`、アプリの `supportsRewind` |
| 途中メッセージからのフォーク | 会話末尾からのフォークは agy 1.5.23 の `session/fork` で対応済み。途中の発言を指定して分岐するパラメータが ACP にない | `session/fork` の仕様・パラメータに基準メッセージの指定が増えていないか | `websocket/rewind-fork.ts` の `targetUuid` 拒否分岐、アプリの `supportsFork` |
| メッセージ編集・再送 | 巻き戻しと同じ（編集は「その発言まで戻して送り直す」ため） | 同上 | アプリの `supportsMessageEdit`、Bridge の `edit_message` |
| 停止時の入力の取り消し | 送信済みプロンプトを会話から外す手段 | 同上 | `websocket.ts` の `retract` の分岐 |
| 費用（USD） | `session/prompt` 応答の `usage` に金額がない。`agy -p` の JSON にもない | `usage` に `cost` 相当の項目が増えていないか | `antigravity-process.ts` の `addCost` で、単価表による推定（[model-pricing.md](model-pricing.md)）の代わりに使う |
| `agy` 自身の「常に許可」 | 承認の選択肢に `allow_always` が出ない。いまは Bridge がセッション内で代行している | `session/request_permission` の `options` に `allow_always` が出るか | 出れば `approveAlways` がそのまま使う（実装済み） |
| セッションの改名・削除 | `session/set_title`、`session/delete` が `-32601`。名前はいま Bridge が `~/.ccpocket/antigravity-sessions.json` に持つ | メソッドを直接呼ぶ | `renameSession`、`antigravity-store.ts` |
| APIキーでの `auto` モード | APIキー認証では `auto` が一覧に出ない（OS のターミナルサンドボックスが必要） | APIキーのプロファイルで `session/new` の `modes` を見る | 対応不要（一覧に出れば自動で選べる） |
| swarm の worker 一覧とボード | `swarm` ツールの結果が ACP に載らず、worker の会話IDが取れない。いまは swarm のファイル2つを読んでいる（上の「Swarm」）。1.5.16 で承認は親に届くようになったが、一覧・ボード・モードの引き継ぎはまだない | `swarm add` の `tool_call_update` に `rawOutput` が付くか。worker の承認要求が coordinator の接続に届くか（`--attach-swarm` なしのプローブで） | `antigravity-swarm.ts` のファイル読みを ACP の値に置き換える |
| Orchestrator の実行役と思考レベル | ACP に選ぶ項目がない。`settings.json` の `"orchestrator"` が `agy acp` に効くかは未確定 | Google ログインの `session/new` の `configOptions` に、実行役や Orchestrator の思考レベルの項目が増えていないか | 設定オブジェクトと `set_antigravity_settings` に項目を足し、アプリのモデルのシートに出す |
| サブエージェントの完了と報告 | `invoke_subagent` は起動直後に出力なしで閉じ、会話IDも報告も ACP に載らない。いまは `subagents/*.json` と `messages/*.json` を読んでいる（上の「サブエージェントの報告」） | `invoke_subagent` の `tool_call_update` に会話IDや `rawOutput` が付くか。報告の到着が `session/update` で届くか | `antigravity-subagents.ts` のファイル読みを ACP の値に置き換える |
| `run_workflow` の子エージェントの名前 | 承認は 1.5.16 から親に届くが（上の「agy 1.5.15 / 1.5.16 での変化」）、誰の呼び出しかは会話ID しか分からない | 親に届く `tool_call` や承認要求に、子の役割名が付くか | `forwardedWorkerName` で名前を付ける |
| プラン利用枠（5 時間 / 週）の取得元 | ACP にクォータ取得メソッドがない（`_antigravity/quota` は `-32601`）。いまは `agy usage --json`（古い `agy` では `agy -p /usage` へフォールバック）を読んでいる（上の「利用量」。[antigravity-cli#1793](https://github.com/google-antigravity/antigravity-cli/issues/1793)、[antigravity-cli#1968](https://github.com/google-antigravity/antigravity-cli/issues/1968)。追跡は [ccpocket#370](https://github.com/K9i-0/sozoro/issues/370)） | ACP 拡張または `usage_update` にアカウント残量が増えているか | `websocket.ts` の `antigravityUsage` が呼ぶ `fetchAntigravityUsage` を ACP の値に置き換える |

確認には `scripts/antigravity-acp-probe.mjs`（APIキー）を使う。プロンプトを送らない確認（`initialize`、`session/new`、メソッドの有無）は既定プロファイルでもよい。

## 互換性方針

- Antigravity は新しい `provider` の値として追加した。既存の Claude / Codex セッションの挙動とメッセージは変えていない。
- **新しいアプリ + 古い Bridge**: 古い Bridge は `antigravity_v1` を宣言しないので、アプリは Antigravity の UI を出さない。`set_antigravity_model` は `_unsupportedActions` に登録してあり、届かない場合は Bridge の更新を案内する。
- **`antigravity_v2` のない Bridge**（1.109.0）: アプリはカタログを要求せず、新規セッション画面は承認モード 3 種だけ、チャット画面は従来のモデル一覧（`set_antigravity_model`）を出す。`set_antigravity_settings` は更新を案内し、`get_antigravity_catalog` は黙って無視する。
- **古いアプリ（1.167.0）+ `antigravity_v2` の Bridge**: 質問フォームと plan 承認は Claude 用の画面でそのまま動く（同じ `AskUserQuestion` / `ExitPlanMode`）。`bypassPermissions` は古いアプリが一覧から読み捨てるので出ない。追加した設定の項目は無視される。
- **古いアプリ + 新しい Bridge**: 古いアプリは Antigravity セッションを作れない。別の端末が作ったセッションは実行中の一覧に出て、古いアプリでは Claude 用の画面で開く。メッセージの形は Claude / Codex と同じなので会話と承認は動き、Claude 専用の操作（巻き戻し、途中メッセージからのフォーク、設定変更）は Bridge が明示エラーを返す。`antigravity_fork_v1`、`supportsFork`、`autoReview` は未知の capability／フィールドとして無視される。最近のセッション一覧には、`includeAntigravity` を送るアプリにだけ Antigravity の行を返す（古いアプリが Claude として再開しようとするのを防ぐ）。
- **`antigravity_fork_v1` / `autoReview` / `antigravity_media_v1` の互換性**: 新しいアプリ + 古い Bridge（capability 未宣言）では、アプリは末尾フォークメニュー・`autoReview` バッジ・PDF/音声/動画添付行を出さない。新しい Bridge + 古い `agy` では、1.5.26 以前だと `supportsMediaAttachments: false` となり添付行を隠し（直接送っても `input_rejected`）、1.5.22 以前だと `supportsFork: false` となりメニューを隠し（直接 `fork` を送っても `fork_failed`）、1.5.21 以前だとクォータ取得が `agy -p /usage --output-format json` へフォールバックする。古いアプリ + 新しい Bridge では `antigravity_media_v1`、`supportsMediaAttachments`、`user_input.attachments` は未知の項目として無視される。
- `agy` が未導入、または ACP 非対応のバージョンのときは、`antigravity_v1` を宣言しない（`agy acp --help` で判定）。`npx sozoro-bridge doctor` は、導入されている場合だけ Antigravity CLI を表示する。

## 検証費用の目安

Gemini 3.8 Flash（`agy` の既定モデル）の標準料金は、100万トークンあたり入力 $0.75、キャッシュ済み入力 $0.075、出力 $3.75（[料金ページ](https://aistudio.google.com/docs/pricing)、2026-11-18 時点。2027-01-01 から倍になる予定）。

- `agy` のシステムプロンプトが約1万トークンあり、短いターンで約1セント、ツールを多用するターンで 5〜15 セント程度（推定）。
- 開発と E2E を合わせて 5〜20 ドル程度の見込み。ターン数は仮定に基づく。
- Gemini 4 Carbon / Argon は入力 $2・出力 $10（2026-12-01 から倍）。モデル切替の確認は数ターンにとどめる。
- 3.8 Flash には無料枠がある。レート制限と、`agy` の APIキー認証で使えるかは未確認。
- Google AI Pro / Ultra には Gemini API に充てられる月ごとの Cloud クレジットが付く（Pro $10、Ultra 5x $40、Ultra 20x $100。Plus はなし。各月分の有効期限は 12 か月）。AI Studio の左メニューのカードから請求先アカウントを選んで受け取る。利用には $5 の前払いが必要。（[公式ページ](https://aistudio.google.com/learn/claim-google-ai-plan-credits-in-ai-studio)、2026-11-19 確認）
- 検証用の APIキーは AI Studio の `Default Gemini Project` に `ccpocket-antigravity-verify` という名前で発行した（2026-11-19）。請求先アカウントは `ccpocket`（前払い）で、プラン付属のクレジットをここに受け取り済み。今後の月次分も自動で適用される設定にしてある。

## 参考

- [Agent Client Protocol (ACP) - Antigravity CLI](https://antigravity.google/docs/cli/acp/)
- [Other editors (ACP) - IDE Extensions](https://antigravity.google/docs/ide/extensions/acp)
- [Headless mode - Antigravity CLI](https://antigravity.google/docs/cli/headless/)
- [Authenticate](https://antigravity.google/docs/install/)
- [Antigravity SDK overview](https://antigravity.google/docs/sdk/overview/)
- [Google Antigravity Additional Terms of Service](https://antigravity.google/terms/)
- [Antigravity FAQ](https://antigravity.google/docs/faq/)
- [Issue #1493: agy acp from a non-editor ACP client](https://github.com/google-antigravity/antigravity-cli/issues/1493)
