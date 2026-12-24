# ワーカーセッションの拡張・Claude ワーカー解禁・UX 改善

Bot 専属だったワーカーセッションを通常セッションからも起動できるように広げ、Claude をワーカーおよび Bot の連携対象として全面解禁する。あわせてセッション間メッセージの回数制限撤廃、ワーカー通知のオフ設定、セッション `@` メンションのプロバイダー色ハイライトを行う。

状態: 設計（2026-12-24、所有者合意済み）。7節の第1・第2段階は実装済み、第3段階以降は未実装。実装時に [bot.md](../bot.md) と [session-messaging.md](../session-messaging.md) の該当節を更新する。

## 決定事項（2026-12-24）

1. **通常セッションからもワーカーを起動できる。孫ワーカーは作れない。**
   - Bot だけでなく通常セッションのエージェントもツール（`start_worker` / `stop_worker`）でワーカーを起動・停止できる。
   - 深さは 1 階層まで。Bot またはセッションから起動されたワーカー自身は、さらにワーカーを作成できない（再開後も同じ）。
2. **対象プロジェクトは `BRIDGE_ALLOWED_DIRS` 内なら別プロジェクトも指定できる。**
   - 省略時は親セッションと同じプロジェクト（マルチプロジェクトなら全ルート）を引き継ぐ。
   - 登録済みプロジェクト・個別ルート・`allowedDirs` 内の別ディレクトリ、および新規 git worktree 作成（`use_worktree`）を指定できる。
3. **モデル・エフォートは起動時に指定でき、権限モードはワーカー共通設定に従う。**
   - ツール引数で `provider`（`claude` / `codex` / `antigravity`）と任意の `model`・`effort` を選べる。
   - 権限モードはツール引数に公開せず、常に Bridge の「ワーカーの共通設定（`workerDefaults`）」（Bot 起動時は Bot 個別設定 → 共通設定 → 既定の順）に従う。親セッションからの権限昇格はできない。
4. **Claude をワーカーとして解禁し、Bot の Claude 不可視制約をすべて撤廃する。**
   - **Bot 本体のプロバイダー（モデル）には引き続き Claude を使えない**（`BotConfig.provider` は `"codex" | "antigravity"` のまま）。
   - それ以外の制限（一時共有 `shareClaude` 必須、Antigravity Bot からの不可視、Bot からの送信不可、過去履歴検索・再開からの除外、Codex Bot 通話の初期対象からの除外）はすべて撤廃し、Codex / Antigravity セッションと同等に扱う。
   - ワーカー共通設定が未指定のとき、Claude ワーカーの既定権限モードは **`auto`** とし、Auto mode 非対応のアカウント・環境では **`acceptEdits`** に自動フォールバックする。
5. **セッション間メッセージの回数制限を撤廃し、ワーカーの回数制限も整理する。**
   - `SessionMessenger` の自動ターン・自動ステア上限（現行 24 回、`heldByLimit`）を撤廃する（受信箱の未配送バッファ上限 `maxInbox = 50` はメモリ保護のため維持）。
   - ワーカー起動の時間あたり上限（12 件/時）・ターンあたり上限（起動 3 件・送信 4 件）・Bot 別同時上限（3 件）も撤廃し、プロセス無限増殖を防ぐ Bridge 全体の同時稼働ワーカー上限（既定 **20 件**）と完了 1 分後の自動クローズ（`mark_worker_complete`）に統一する。
6. **UX 改善: ワーカー通知の抑制と、メンションのプロバイダー色ハイライト。**
   - ワーカーからの通知（リモート Push・フォアグラウンド FCM・ローカル通知）を端末の設定からオフ（`すべて` / `要対応のみ` / `オフ`）にできるようにする。
   - チャット入力欄および補完候補でセッションを `@名前` メンションした際のハイライト色を、固定の緑色から対象セッションのプロバイダー色（Claude = Ember、Codex = Emerald、Antigravity = Blue）に変更する。
7. **実行中一覧のワーカー表示: 統一コンテナ枠 ＋ ピルサマリーバー（要対応のみ自動露出）。**
   - 実行中（Running）一覧ではワーカーをフラットに並べず、起動元（親セッションカード、または Bot 簡易ヘッダー枠）のコンテナ枠内に束ねる。
   - デフォルトは 1 行のピルサマリーバーに折りたたみ、承認・質問待ちやエラーなどの要対応ワーカーだけ枠内に自動露出する。タップで全ワーカーをフルカード展開する。
   - 履歴（Recent）一覧は従来どおりフラット表示 ＋ 起動元バッジ ＋ 起動元フィルタを維持する。

---

## 1. ワーカー概念の一般化と「孫ワーカー不可」の保証

### 1.1 ワーカーの出自モデル（`WorkerOrigin`）

ワーカーの起動元を Bot と通常セッションの両方で扱えるよう一般化する。

```ts
export type WorkerOrigin =
  | {
      kind: "bot";
      botId: string;
      operationId: string;
      name?: string;
      deleted?: boolean;
      issue?: "failure" | "unknown";
    }
  | {
      kind: "session";
      /** 起動時点の親ランタイム sessionId（親が稼働中なら直接遷移に使う） */
      sessionId?: string;
      provider: Provider;
      /** 親セッションの永続会話 ID（再起動・停止後の所有権照合と履歴遷移に使う） */
      conversationId?: string;
      name?: string;
    };
```

- **永続記録（`WorkerStore`）**:
  - Bot 機能がオフの環境でもセッション起動ワーカーの出自と孫ワーカー禁止が再起動・履歴再開をまたいで維持されるよう、`~/.ccpocket/workers.json`（アトミック書き込み `0o600`）に `(provider, conversationId) -> WorkerRecord` を保存する。
  - Bot 起動ワーカーは既存の [BotStore](../../packages/bridge/src/bots/store.ts)（`state.json` の `operations`）を引き続き権威ソースとし、参照時に `BotStore` と `WorkerStore` の双方から `WorkerOrigin` を解決する。
  - ワーカーの共通設定（`workerDefaults`）も Bot の有効・無効にかかわらず読み書きできるよう共通化する（既存 `state.json` の `workerDefaults` は自動移行・同期する）。

### 1.2 深さ 1 階層（ワーカーからのワーカー作成不可）の強制

以下の二重ガードで孫ワーカーの作成を確実に防ぐ。

1. **判定の永続性**:
   - `createBotWorker` または `start_worker` で新規作成されたセッションは `SessionInfo.isWorker = true` となり、永続会話 ID 確定時点で台帳に記録される。
   - 停止後に履歴（Recent）から手動で再開した場合や、Bot の `resume_session` で再開した場合も、`(provider, conversationId)` がワーカー台帳に存在すれば `SessionInfo.isWorker = true` を復元する。これにより、再開経由での制限回避を防ぎ、Codex スレッド作成時に固定される `dynamicTools` とも矛盾しない。
2. **ツールの非公開と実行時拒否**:
   - `isWorker === true` のセッションには `start_worker` / `stop_worker` をツール定義に含めず、代わりに完了報告用の `mark_worker_complete` を含める。
   - `SessionMessenger` 側のハンドラでも呼び出し元の `isWorker` を検査し、万一呼ばれた場合は `isError: true`（`"Workers cannot start nested workers."`）で拒否する。

---

## 2. セッションからのワーカー起動・管理

### 2.1 公開条件と既存ツール定義の互換性

- セッション間メッセージ（`sessionMessaging`）が有効なとき、**非ワーカーの通常セッション**に `start_worker` と `stop_worker` を追加で提供する（`sessionMessagingExcludeAntigravity` が真なら Antigravity セッションには提供しない）。
- Codex はスレッド作成時点のツール定義を保持し続けるため、既存の 4 ツール（`list_sessions`、`send_message`、`read_session`、`reply_later`）の名前・引数・説明文は変更しない。

### 2.2 追加ツールの仕様

| ツール | 引数 | 内容 |
|---|---|---|
| `start_worker` | `provider`（必須: `"claude" \| "codex" \| "antigravity"`）<br>`prompt`（必須: 初回依頼文）<br>`project`（任意: `projectId`、登録プロジェクト名、または許可された絶対パス）<br>`use_worktree`（任意: boolean、既定 `false`）<br>`worktree_branch`（任意: string）<br>`model`（任意: string）<br>`effort`（任意: string）<br>`name`（任意: 表示名、1〜80 文字） | 新しいワーカーセッションを起動し、初回ターンとして `prompt` を送る。起動と初回プロンプトの投入が完了した時点で即座にワーカーの `sessionId`・名前・作業パスを返し、ターンの完了は待たない |
| `stop_worker` | `session`（必須: `sessionId` または名前） | 呼び出し元のセッション自身が `start_worker` で起動した実行中ワーカーを停止する。他セッションや手動セッション、Bot のワーカーは停止できない |

- **プロジェクトと作業場所の解決**:
  - `project` 省略時: 親セッションと同じ `projectPath` およびマルチプロジェクト割当（`additionalRoots`）を引き継ぐ（親が worktree 上で動いていて `use_worktree: true` が指定された場合は、元リポジトリのルートから新しい別 worktree を切る）。
  - `project` 指定時: `WorkspaceStore` の `projectId` / 名前、または `isPathAllowed`（`BRIDGE_ALLOWED_DIRS` 内かつ Bot 管理ディレクトリ外）を満たす実在ディレクトリの絶対パスを受け付ける。マルチプロジェクト内の 1 ルートだけのパスを渡した場合はそのルート単独で起動する。
  - `use_worktree: true` のとき worktree 作成に失敗した場合は、元のブランチを汚さないようフォールバックせずエラーを返す。
  - 親エージェントが指定可能な別プロジェクトを把握できるよう、`list_sessions` の返却テキスト末尾に登録済みプロジェクト一覧（名前・`projectId`・ルートパス）を添える。
- **ワーカー名の自動採番**:
  - `name` 省略時は `<親セッションの表示名> worker1`, `worker2`… のように未使用の番号を付け、同名があれば ` (2)` を補う。各プロバイダーのセッション名ストアにも永続化する。
- **モデル・エフォートと権限モードの解決**:
  - モデル・エフォートは `ツール引数` → `workerDefaults[provider]` → `プロバイダー既定` の順で解決し、対応しないモデル／エフォートの組み合わせは起動前にエラーで返す。
  - 権限モードは常に `workerDefaults[provider].permissionMode` → `プロバイダー別ワーカー既定値` で決める（親セッションが `fullAccess` / `bypassPermissions` でもワーカーには引き継がない）。

### 2.3 初回依頼の配送・別プロジェクト自動リンク・自動クローズ

1. **初回ターンの予約**:
   - Bot ワーカーと同様に `deferProcessMessages: true` でプロセスを起動し、準備完了（`waitUntilReady()`）と設定検証が済むまで一覧や他セッションに公開しない。
2. **別プロジェクト間の自動リンク**:
   - 親セッションとワーカーがワークスペースルートを共有しない場合、公開と同時に `SessionMessenger` の双方向リンク（`links`）を自動で登録する。ユーザーの `@` メンションなしで、親子の `send_message`・`read_session`・`reply_later` がそのまま通る。
3. **配送と返信**:
   - 準備完了直後に、親セッションを送り主とする `kind: "message"`（フッターに完了識別子 `worker-assignment=<id>` と `mark_worker_complete` の案内付き）で初回ターンを開始し、`SessionMessenger` の `active`（自動返信義務）に登録する。
   - ワーカーのターンが終わると最後の発言が親セッションへ `reply`（中断・エラー・空応答なら `failure`）として届く。以降のやり取りは通常のセッション間メッセージと同じく追加送信・ステア・`reply_later` を自由に使える。
4. **完了時の自動クローズ（`mark_worker_complete`）**:
   - ワーカー共通設定に `autoCloseWorkers: boolean`（既定 `true`）を持たせる（Bot は Bot 個別設定で上書き可、セッション起動ワーカーは共通設定に従う）。
   - ワーカーが依頼全体を終えたターンの最終応答直前に `mark_worker_complete` を呼び、ターンが正常完了（`reply`）すると、1 分後に追加ターン・承認待ち・保留返信・バックグラウンドタスク・通話がなく、かつプロバイダー履歴に当該ターンが保存済みであることを確認して自動停止する。

### 2.4 起動上限の整理

- 撤廃する制限:
  - Bot ごとの同時ワーカー上限（`WORKERS_PER_BOT = 3`）
  - 1 時間あたりの自律起動上限（`AUTO_STARTS_PER_HOUR = 12`）
  - 1 ターンあたりの自動起動・送信件数上限（`MAX_AUTO_STARTS_PER_TURN = 3`、`MAX_AUTO_SENDS_PER_TURN = 4`）
- 維持・調整する制限:
  - Bridge 全体の同時稼働ワーカー上限を **20 件**（環境変数 `BRIDGE_MAX_WORKERS` で変更可能）とし、Bot 起動ワーカーとセッション起動ワーカーの合計（起動中予約・実行中・承認待ち・バックグラウンドタスク稼働中・返信保留中。待機中で保留のないワーカーは数えない）に適用する。
  - Bot の同一プロンプト短時間重複抑止（二重発火防止）と同一プロジェクトの非 worktree 同時起動競合チェック（`workspace_busy`）は維持する。

---

## 3. Claude のワーカー対応と Bot における Claude 制限撤廃

### 3.1 Bot 側の制約撤廃（Bot 本体のプロバイダー制限は維持）

- **Bot 本体**: `BotConfig.provider` は引き続き `"antigravity" | "codex"` のみとし、Bot 作成・編集で Claude は選べない。
- **実行中セッションの一覧・読取・送信（[scope.ts](../../packages/bridge/src/bots/scope.ts)）**:
  - `targets()` から Claude 除外条件と `shareClaude` フィルタを撤廃する。Codex Bot・Antigravity Bot のどちらからも、担当プロジェクト内の Claude セッションが最初から `list_sessions`・`read_session` に表示され、`canSend` も他プロバイダーと同条件（`owned || !!manager.sessionMessenger`）になる。
  - [session.ts](../../packages/bridge/src/session.ts) で Claude セッション作成時にも `this.workers.tools(id, normal, creationOptions?.botWorker)` を通すようにし、Claude セッションから Bot への `reply_later` / `send_message` 返信を動作させる。
- **新規起動・過去履歴検索・読取・再開（[protocol.ts](../../packages/bridge/src/bots/protocol.ts), [tools.ts](../../packages/bridge/src/bots/tools.ts), [operations.ts](../../packages/bridge/src/bots/operations.ts), [past-sessions.ts](../../packages/bridge/src/bots/past-sessions.ts)）**:
  - `start_session`、`resume_session`、`list_past_sessions`、`read_past_session` の対象プロバイダーを `"claude" | "codex" | "antigravity"` に拡張する。
  - `fetchProviderHistory` とトランスクリプト取得に Claude の履歴インデックス（`getAllRecentSessions({ provider: "claude" })` / `getClaudeSessionHistory`）を追加する。
- **音声通話と一時共有 UI の廃止（[calls.ts](../../packages/bridge/src/bots/calls.ts), `bot_composer.dart`）**:
  - Codex Bot の通話開始時に担当内の Claude セッションも初期コンテキストへ含める。
  - アプリ側の「Claude セッションを Codex に共有」の確認操作・一時共有チップを廃止する。プロトコル上の `shareClaude` フィールドは旧アプリ互換のため optional として受理・無視する。

### 3.2 Claude ワーカーの起動・SDK 連携・権限モード

1. **事前 UUID 指定と `SdkProcess.waitUntilReady()`（[sdk-process.ts](../../packages/bridge/src/sdk-process.ts)）**:
   - Claude CLI（`-p --input-format stream-json`）は初回入力を送るまで `system/init` を出さないが、Claude Agent SDK（`@anthropic-ai/claude-agent-sdk`）の `query({ options: { sessionId } })` は新規会話の UUID 事前指定に対応している。
   - 新規 Claude ワーカー起動時は Bridge が事前に `randomUUID()` を発行して `options.sessionId` に渡し（再開時は `options.resume`）、起動時点から永続 `conversationId`（`session.claudeSessionId`）を確定させる。
   - `SdkProcess` に `waitUntilReady(): Promise<void>` を追加する。`canStartClaudeSdk()`（API キー / Bedrock / Vertex / `BRIDGE_ALLOW_CLAUDE_OAUTH=1`）を満たさない場合は即 reject（`claude_oauth_opt_in_required`）し、満たす場合は入力ストリームの初回待機（`userMessageResolve !== null`）と認証分類の完了で resolve する。
2. **既定権限モードと `auto` → `acceptEdits` フォールバック**:
   - Claude ワーカーで選択可能な権限モードは `""`（継承/既定）、`"default"`、`"acceptEdits"`、`"auto"`、`"bypassPermissions"`。
   - 未指定時のワーカー既定値は **`"auto"`** とする。
   - アカウントやモデル環境が Claude Auto mode に非対応（`isClaudeAutoModeUnavailableError`）だった場合、ワーカー起動では **`"acceptEdits"`** に自動フォールバックして起動を継続する（手動セッションの `default` フォールバックとは分ける）。
3. **共通設定・個別設定・画像転送・自動クローズ**:
   - `workerDefaults` および Bot の `workerSettings` に `claude: { model, effort, permissionMode }` を追加する。`claude.permissionMode` を新たに `"bypassPermissions"` に変更するときは `confirmFullAccess: true` を要求する。
   - モデルとエフォートの検証は `server.claudeModels`（未取得時は `refreshClaudeModels`）の `effortLevels` で照合する。
   - `SessionManager.acceptsWorkerImages` に `SdkProcess` を追加し、`dispatchInputWithImages` / `steerInput(text, images)` で画像付きワーカー依頼・補足にも対応する。
   - 自動クローズ前の履歴保存確認（`hasSavedWorkerTurn`）では `getClaudeSessionHistory` で該当プロンプトと応答の書き込みを確認する。

---

## 4. セッション間メッセージの回数制限撤廃と形式仕様の更新

### 4.1 `SessionMessenger` の変更（[session-messaging.ts](../../packages/bridge/src/session-messaging.ts)）

- `maxAgentTurns`（現行 `DEFAULT_MAX_AGENT_TURNS = 24`）による配送停止を撤廃する。
  - 相手がアイドルなら新規ターンとして即配送し、実行中なら即ステアする。受信箱にメッセージが留まるのは、承認待ち・起動中・圧縮中・利用上限中・引き継ぎ中・ユーザー入力処理中などの一時的に入力を受け取れない状態のときだけになる。
  - 受信箱の未配送キュー上限 `DEFAULT_MAX_INBOX = 50` は、承認待ち等で停止している相手への無限滞留を防ぐため維持する。
- `SessionInboxState.heldByLimit` は旧アプリ互換のため型を残し、常に `false` を返す。受信箱パネル（`session_inbox_panel.dart`）の「今すぐ送信（`steer_session_messages`）」と「破棄（`discard_session_messages`）」は引き続き利用できる。

### 4.2 Quint 形式仕様モデルの更新（[sessmsg.qnt](../../formal/session-messaging/quint/sessmsg.qnt)）

実装と同じコミットで Quint モデルと再生テストを更新し、`check.sh` および `full.sh`（TLC 全状態探索・活性検査）を通す。

- `Box.turns`、`MAX_TURNS`、`tryDeliver` / `steerRejectP` / `sendP` の上限分岐、および安全性 `S9_limit`・到達性 `W_held` を削除する。
- 活性検査の公平性仮定から `F_user`（`UserWritesWhenHeld`: 上限保留時にユーザーが入力する仮定）が不要となり、環境の公平性のみで `L1_fair = F_env implies L1`（「受信箱に入ったメッセージはいずれ相手に渡るか、破棄・停止で終わる」）が成立することを検証する。
- `repro/replay.test.ts`、`expected-violations.tsv`、`expected-liveness.tsv`、[formal/session-messaging/README.md](../../formal/session-messaging/README.md) を同期する。

---

## 5. UX 改善

### 5.1 ワーカー通知のオフ設定

ワーカーが並列でターンを繰り返すと完了 Push 通知が連続して届くため、端末ごとにワーカー通知の粒度を選べるようにする。

- **設定項目（「設定 → 通知 → ワーカーの通知」）**:
  - `すべて`（`all`）: 通常セッションと同じく完了・進捗・承認・エラーをすべて通知する（既定）。
  - `要対応のみ`（`attention`）: ユーザーの操作が必要な通知（承認要求 `approval_required`、質問 `ask_user_question`、失敗 `session_failed`、ゴール停止 `goal_blocked` / `goal_budget_limited` / `goal_usage_limited`）だけ通知し、完了・経過（`session_completed`、`goal_complete`、`goal_progress`）は通知しない。
  - `オフ`（`off`）: ワーカーセッションからの通知をすべて抑止する。
  - ※ Bot 自身のチャット報告 Push（スケジュール報告や Bot の要約通知）は既存の Bot 表示設定・購読に従い、ここではワーカーセッション個別の通知を制御する。
- **配信経路ごとの制御**:
  1. **リモート Push（Bridge 側: [push-notifications.ts](../../packages/bridge/src/websocket/push-notifications.ts), [push.ts](../../packages/bridge/src/websocket/handlers/push.ts)）**:
     - バックグラウンド時の FCM 通知は OS が直接表示するため、Bridge 側でのトークン除外が必須になる。
     - `push_register` メッセージに任意の `workerNotifications?: "all" | "attention" | "off"`（未指定は `"all"`）を追加し、`server.tokenWorkerNotifications` にトークン単位で保持する。設定変更時は `syncPushLocale` / `toggleFcmPrivacy` と同じく `push_register` を再送して即時反映する。
     - `maybeSendPushNotification` / `sendCompletionPush` で対象セッションがワーカー（Bot 起動またはセッション起動）である場合、イベント種別に応じて `"off"`（および完了・進捗時の `"attention"`）のトークンを `tokenHashes` から除外する。Push の `data` ペイロードにも `isWorker: "true"` を添える。
  2. **フォアグラウンド FCM・ローカル通知（アプリ側: `main.dart`, `session_screen_shared.dart`）**:
     - `_handleForegroundFcmMessage` および WebSocket 接続中のローカル通知フォールバックでも、対象セッションがワーカー（`data['isWorker'] == 'true'` または `session.isWorker`）であれば同じ端末設定に従って通知を抑止する（旧 Bridge 接続時でもフォアグラウンド通知とローカル通知は設定どおり抑止される）。

### 5.2 セッション `@` メンションのプロバイダー色ハイライト

現在、[composer_tokens.dart](../../apps/mobile/lib/utils/composer_tokens.dart) の `ComposerTokenPalette.fromTheme` がセッションメンション色を固定のティール緑（`0xFF2DD4BF`）にしているため、Claude や Antigravity のセッションをメンションしても Codex のように見える問題を解消する。

- **トークン解決へのプロバイダー情報の付与**:
  - `SlashCommand` に任意の `final Provider? sessionProvider;` を追加し、`sessionMentionCandidates`（通常チャット）と `botTargetMentionCandidates`（Bot チャット）で対象セッションの `Provider` を設定する。
  - `ComposerTokenConfig` に `final Map<String, Provider> sessionMentionProviders;`（小文字化した `@ラベル` → `Provider`）を持たせ、`parseComposerTokens` が生成する `ComposerToken` に `sessionProvider` を記録する。
- **プロバイダー色での描画（[provider_style.dart](../../apps/mobile/lib/theme/provider_style.dart) と統一）**:
  - `ComposerTokenPalette` が `Provider` ごとの文字色・背景色（`providerStyleFor(context, provider)` と同じライト／ダーク別のコントラスト調整済みトークン：Claude = Ember オレンジ、Codex = Emerald グリーン、Antigravity = Blue）を保持し、`ComposerTextEditingController.buildTextSpan` でメンション対象のプロバイダー色を適用する（プロバイダー不明時のフォールバックのみニュートラル／プライマリ色とする）。
  - `@` 入力中の補完ポップアップ（[file_mention_overlay.dart](../../apps/mobile/lib/widgets/file_mention_overlay.dart) および `bot_composer.dart` の候補リスト）でも、`sessionProvider != null` の候補は汎用アイコン＋固定色の代わりに `ProviderIcon(provider)` とそのプロバイダー色で表示し、選ぶ前から選んだ後まで色を一致させる。

---

## 6. アプリ UI とプロトコル互換性

### 6.1 実行中（Running）一覧の親子グループ折りたたみ UI

ワーカーが増えた際の一覧性と、セッション起動ワーカー・Bot 起動ワーカーの視覚的な統一感を両立するため、実行中一覧（[home_content.dart](../../apps/mobile/lib/features/session_list/widgets/home_content.dart)）では起動元単位のコンテナ枠で束ねる。

```text
┌─ 親セッションカード（または Bot 簡易ヘッダー枠） ──────────────┐
│ ● 認証リファクタリング統括                                 [■] │
│   3つのワーカーに並列で調査とテスト修正を依頼しました。        │
│   [sozoro (Claude)]  Opus 4.7 · High                           │
├────────────────────────────────────────────────────────────────┤
│ ⚭ 3 ワーカー  (● APIテスト) (● UI検証) (● 型調査)           ▸ │ ← 折りたたみ時（1行ピルバー）
├────────────────────────────────────────────────────────────────┤
│ │ ┌─ 要対応ワーカー（承認待ち等があるときのみ自動露出） ─────┐ │
│ │ │ ● マイグレーション検証  [Bash: npm run migrate] [拒否][承認] │
│ │ └──────────────────────────────────────────────────────────┘ │
└────────────────────────────────────────────────────────────────┘
```

- **起動元ごとのヘッダー表現（共通コンテナ枠）**:
  - **稼働中の親セッションがある場合**: 通常の [RunningSessionCard](../../apps/mobile/lib/widgets/session_card.dart) をコンテナ上部にそのまま配置する。
  - **Bot 起動ワーカーの場合**: コンテナ上部に **Bot 簡易ヘッダー**（Bot アバター、Bot 名、`Bot` バッジ、Bot 本人の状態、右端に「チャット ›」リンク）を配置し、同じ Bot が起動した実行中ワーカーを 1 つの枠に束ねる。端末で Bot を非表示にしている場合は「チャット ›」リンクのみ隠す。
  - **親セッションが先に終了した場合 / 削除済み Bot の場合**: Bot 簡易ヘッダーと同じレイアウトで「`<親セッション名>（終了）`」（タップで親セッションの履歴をプレビュー／再開）または「`<Bot名>（削除済み）`」の簡易ヘッダー枠として束ねる。
- **デフォルト（折りたたみ時）と展開時の操作**:
  - **折りたたみ時（既定）**: ヘッダー直下に 1 行の**ピルサマリーバー**（ワーカーアイコン、件数、各ワーカーの「状態ドット ＋ プロバイダー色アイコン ＋ 短縮名」のミニピル、右端シェブロン `▸`）を表示する。
    - ミニピルをタップすると、展開せずにそのワーカーのチャット画面を直接開く（ピルが多い場合は横スクロール）。
    - バーの余白またはシェブロン（`▸`）をタップすると展開状態に切り替わる。
  - **展開時**: シェブロンが `▾` になり、コンテナ下部に左ツリーガイド線付きで全ワーカーのフル `RunningSessionCard`（最新発言・モデル設定・worktree・停止ボタン付き）を縦に並べる。展開状態はグループキー（`bot:<botId>` または `session:<provider>:<conversationId ?? sessionId>`）ごとに保持する。
  - **要対応ワーカーの自動露出**: 折りたたみ状態でも、`pendingPermission != null`（承認・質問・プラン確認待ち）または `workerOrigin.issue != null`（未確認の失敗・中断）のワーカーがある場合は、該当ワーカーのフルカードだけを枠内に自動露出させ、一覧から 1 タップで承認・拒否・回答できるようにする。

### 6.2 フィルタ・履歴（Recent）・チャット内カード・共通設定導線

- **ワーカー判定の統一**:
  - `SessionInfo` / `RecentSession` に `workerOrigin` を追加し、`isWorker` ゲッター（`workerOrigin != null || botOrigin != null`）で統一判定する。
- **「実行中のワーカーを隠す」設定との連携**:
  - Running 一覧は上記の親子グループ折りたたみを標準とする。「設定 → エージェント → 実行中のワーカーを隠す」がオンのときは、ピルサマリーバーおよび Bot／終了済み親のグループ枠を隠し、要対応ワーカーを含むグループだけを露出させる。
- **履歴（Recent Sessions）一覧と起動元バッジ**:
  - 履歴一覧は時系列・プロジェクト別グルーピングが軸のため、親子ネストは行わず**従来どおりのフラット表示 ＋ 起動元バッジ ＋「起動元（すべて / 手動 / ワーカー）」フィルタ**を維持する。
  - 履歴カード（および単体表示時のカード）の起動元バッジは、`workerOrigin.kind == "bot"` なら従来の Bot アイコン（タップで元の依頼カードへ）、`workerOrigin.kind == "session"` なら親セッションのプロバイダーアイコン付きバッジ（タップで親セッションのライブ画面または履歴へ）を表示する。
- **チャット内のツールカード**:
  - [session_tool_card.dart](../../apps/mobile/lib/widgets/bubbles/session_tool_card.dart) と Lite モード分類（`performance-mode.ts` / `lite_mode_projection.dart`）に `mcp__sozoro__start_worker`、`mcp__sozoro__stop_worker`、`mcp__sozoro__mark_worker_complete` を追加する。`start_worker` カードからは起動したワーカーをタップで直接開けるようにする。
- **ワーカーの共通設定画面**:
  - 「ワーカーの共通設定」に **Claude**（モデル・エフォート・権限モード）と「完了したワーカーを自動で閉じる」を追加し、Bot を使っていないユーザーも辿れるよう「設定 → エージェント」からも同じ画面を開けるようにする（「設定 → Bot」側の導線も維持）。

### 6.3 後方互換性

- 新ケーパビリティ:
  - `worker_sessions_v2`: セッションからのワーカー起動、`workerOrigin`、`workerDefaults.claude` / `autoCloseWorkers`、`push_register.workerNotifications` に対応したことを示す。
  - `bot_claude_workers_v1`: Bot での Claude ワーカー起動・再開・制限撤廃に対応したことを示す（未広告の旧 Bridge に接続したアプリでは、Bot のワーカー設定や手動提案で Claude を出さない）。
- 旧アプリ + 新 Bridge:
  - Bot 起動ワーカーには `workerOrigin` と従来の `botOrigin` の両方を付与するため、旧アプリでも起動元表示とフィルタが壊れない。
  - 旧アプリが `setWorkerDefaults` で `claude` や `autoCloseWorkers` を省略して送った場合、Bridge は既存の `claude` 設定と `autoCloseWorkers` を保持したまま保存する。
  - `heldByLimit` は常に `false` として返し、`shareClaude` は optional として無視するため、型エラーや通信エラーは起きない。
- 新アプリ + 旧 Bridge:
  - `push_register` の追加フィールド（`workerNotifications`）は JSON の未知プロパティとして旧 Bridge でも無視され、フォアグラウンド・ローカル通知側のフィルタはアプリ単独で機能する。
  - `bot_claude_workers_v1` がない旧 Bridge では、従来どおり Claude 設定欄を隠す。

---

## 7. 実装順序と検証計画

実装は以下の段階に分けて進め、各段階で検証・コミットする。

1. **セッション間メッセージの回数制限撤廃 + Quint 更新**
   - 変更: `session-messaging.ts`、`formal/session-messaging/quint/*`、`session_inbox_panel.dart`
   - 検証: `bash formal/session-messaging/quint/check.sh`、`bash formal/session-messaging/quint/full.sh`、`session-messaging.test.ts`
2. **共通ワーカー基盤 + Claude SDK ワーカー対応 + セッションからのワーカー起動**
   - 変更: `sdk-process.ts`（事前 `sessionId`・`waitUntilReady`・画像対応）、`WorkerStore`、`session-messaging.ts` / `session.ts`（`start_worker`・`stop_worker`・`mark_worker_complete`・深さ 1 制限・自動リンク・上限 20 件）
   - 検証: Bridge 型チェック・単体テスト（孫ワーカー拒否、再開後のワーカー属性維持、別プロジェクト自動リンク、Claude `auto` → `acceptEdits` フォールバック、自動クローズ）
3. **Bot での Claude ワーカー解禁・不可視制約の撤廃**
   - 変更: `bots/protocol.ts`、`scope.ts`、`tools.ts`、`operations.ts`、`past-sessions.ts`、`calls.ts`、`worker-settings.ts`、`service.ts`、アプリ側 Bot 設定・`shareClaude` UI 整理
   - 検証: `packages/bridge/src/bots/*.test.ts`、Flutter テスト（`apps/mobile/test/bots/`）、プロトコル契約チェック（`dart run tool/protocol_surface.dart`）
4. **UX 改善（親子グループ折りたたみ UI・ワーカー通知設定・プロバイダー色メンション・UI カード）**
   - 変更: `home_content.dart` / ワーカーグループ枠ウィジェット、`session_card.dart`、`push-notifications.ts`、`handlers/push.ts`、`notification_settings_section.dart`、`main.dart`、`session_screen_shared.dart`、`composer_tokens.dart`、`session_mentions.dart`、`file_mention_overlay.dart`、`bot_composer.dart`、`session_tool_card.dart`
   - 検証: Bridge `push-notifications` テスト、`composer_tokens_test.dart` / 親子グループ折りたたみ・要対応自動露出の Widget テスト、`dart analyze apps/mobile`、`dart format --output=none --set-exit-if-changed apps/mobile`、実機またはシミュレーターでのグループ展開・メンション色・ワーカー起動 UI 確認
