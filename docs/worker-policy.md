# ワーカーポリシー（Worker Policy）

2026-12-29 策定。Bot と Sozoro から起動した通常セッションの両方で、ワーカー起動の好みと制約を一元管理する仕組み。

## 目的

- 「特定のプロバイダー（例: Antigravity / Gemini）はワーカーに使わない」
- 「Codex は普段は Light Effort、徹底的な作り込みでは Persistent」
- 「Usage に余裕のあるツールを使う」
- 「3D の仕上げは Claude」
- 「ユーザーの指示がなくても積極的にワーカーを起動する / 指示があるときだけ起動する」

といった好みと制約を設定画面から編集する。保存した変更は次のワーカー起動や判断から適用する。

## スコープとデータモデル

保存先は `~/.ccpocket/worker-policies.json`（環境変数 `SOZORO_WORKER_POLICIES_FILE`、または `SOZORO_BOTS_DIR` 配下の `worker-policies.json`）。`0o600` のアトミック書き込みで永続化する。

### 3スコープ（下ほど優先）

1. **`global`**: Bridge 全体の個人デフォルト
2. **`project`**: プロジェクト単位（キーは登録済み `projectId`、または単体フォルダの正規化実パス `path:<realpath>`）。チーム共有の方針は引き続きリポジトリの `AGENTS.md` と共存する
3. **`bot`**: Bot 単位（キーは `botId`）

### 2層構造（ハード制約 + ソフト方針）

各スコープは以下を持つ。

- **構造化フィールド（ハード制約・Bridge 側で強制）**
  - `disabledProviders`: `("claude" | "codex" | "antigravity" | "copilot")[]` — `start_worker` / `start_session` 実行時に該当プロバイダーを拒否する。マージ時は上位スコープとの和集合をとる。
  - `autonomy`: `"default" | "proactive" | "on_request"` — 最も具体的なスコープの非 `"default"` 値を採用する。
- **自然言語ルール（ソフト方針）**
  - `rules`: `{ id: string, text: string, updatedAt: number }[]`（1件最大 500 文字、1スコープ最大 32 件）。マージ時は `global` → `project` → `bot` の順にスコープ付きで提示し、下位スコープ優先であることを明示する。

## エージェント用ツール（Bot・通常セッション共通）

既存の `sozoro` ツールセット（MCP / `dynamicTools`）に以下を追加する。ワーカー自身には渡さない（孫ワーカー不可・ポリシー改変不可）。

- **`get_worker_context`**（読み取り専用）
  - 適用されるマージ済みワーカーポリシー（構造化制約 + スコープ別ルール）
  - 利用可能なプロバイダー・モデル・Effort の一覧（`disabledProviders` を除外して明示）
  - 各プロバイダーの現在の Usage 残量（5時間枠・7日枠・リセット時刻、`usage.ts` を 60 秒キャッシュ付きで参照）
- **`update_worker_policy`** は通常セッションと Bot の直接入力から変更を提案する。Bot の自動実行設定は適用しない。音声、定期実行、他セッションからの依頼処理中、ワーカー自身には許可しない。別セッション由来の入力（返信・ステアを含む）を受けたターンは、`reply_later` や返信送信で返信義務が解消されてもターン終了まで提案できない。手動ステアの受理待ちや拒否時も安全側に倒し、そのターンでは提案を許可しない。保存処理を持たない `previewToolUpdate` が変更後のスコープを作り、アプリは変更した項目と追加・削除するルールを表示する。毎回の明示承認後、依頼元とバージョンを再検査して `replaceScope` で保存する。変更なしでは保存も承認要求もしない。
- 通常セッションの `start_worker` は既定で親の作業範囲を継承する。同一ディレクトリの別名指定でルートを増やさない。別の場所は許可ディレクトリと Bridge データ保護を検査し、依頼元、対象、実行モード、依頼全文を示して拒否・今回のみ・今後も許可を選べるようにする。永続化できるのは双方の登録 ID と正規化した全ルートが登録内容に一致する場合のみ。絶対パス指定は今回のみ。逆方向、別の登録、ルート変更には許可を引き継がない。
- 保存先は `SOZORO_BOTS_DIR`（既定 `~/.ccpocket`）配下の `worker-grants.json`。設定のワーカー既定値から取り消せる。起動済みワーカーを停止する操作ではない。許可は起動のみに使い、既存セッションへの閲覧・送信を開放しない。新規ワーカーと親の依頼・回答用リンクは従来どおり。
- **Bot の `start_session` 拡張**
  - 任意引数 `model` と `effort` を追加し、通常セッションの `start_worker` と同じくタスク単位でモデル・推論強度を使い分けられるようにする。権限モードは従来どおり設定から解決し、ツール引数では変更できない。`TOOL_VERSION` を 16 へ更新する（Copilot 対応で 17、承認付き更新で 18）。

## Sozoro 起動セッションと Bot への注入

ポリシーが空（`disabledProviders` 空、`autonomy === "default"`、`rules` 空）のときは何も注入しない。設定があるときだけ、起動時にコンパクトなポリシーブロックを注入する。

- **Bot**: 既存の `ROLE.md` / `MEMORY.md` 注入と同じ経路（`bots/service.ts` の `prompt()`）で、Global + 担当プロジェクト + Bot 個別のマージ済みポリシーを注入する。
- **通常セッション（Claude）**: `SdkProcess` の `systemPrompt: { type: "preset", preset: "claude_code", append }` に追記する。
- **通常セッション（Codex）**: `CodexProcess` の `thread/start` パラメータ `developerInstructions` に注入する。
- **通常セッション（Antigravity）**: ACP に `developerInstructions` が無いため、初回ターンのプロンプト先頭にシステムコンテキストブロックとして前置する（履歴の `user_input` にはユーザー原文を保持する）。
- **通常セッション（Copilot）**: 最初のプロンプトの末尾にテキストブロックとして付ける（Copilot は先頭をタイトルに使うため）。Bridge は履歴とタイトルからこのブロックを取り除く。Copilot のターミナル画面には表示される。モデルに届かないスラッシュコマンドには付けない。

## WebSocket プロトコルと互換性

- `worker_review_v1` 対応 Bridge は `worker_review` を受信対象に含めた接続だけにランダム ID と詳細を送る。アプリは表示時と同じ接続でのみ `worker_decision` を送信し、オフライン再送しない。最初の応答で ID を消費し、詳細が null の通知で全端末のカードを閉じる。2 分で失効し、対応端末なしなら即時拒否する。ポリシーに対する常時許可は拒否する。許可一覧は対応端末の `get_worker_policy` 結果の `grants` に含め、取消時は許可 ID と `revoke` を送る。旧 Bridge ではカード・取消 UI とも無効で新規メッセージは送らない。信頼境界は既存の設定編集と同じ Bridge 接続で、エージェントツールには応答手段を公開しない。
- Bridge は capability `worker_policy_v1` を広告する。
- クライアントメッセージ:
  - `get_worker_policy`: 現在の全スコープのポリシーと `version` を `worker_policy_result` で返す。
  - `set_worker_policy`: 楽観ロック（`version`）付きで指定スコープを更新し、`worker_policy_result` を返しつつ全クライアントへ `worker_policy_updated` をブロードキャストする。
- 古い Bridge（`worker_policy_v1` なし）ではアプリ側のポリシー編集セクションを非表示にする。古いアプリは `worker_policy_updated` を無視するため後方互換を保つ。
- Copilot を禁止できるのは `copilot_sozoro_tools_v1` を広告する Bridge のみ。それより古い Bridge は `copilot` を含むポリシーファイルを読み込めず、更新するまで全スコープのポリシーを適用しない（ファイルは残る）。古い Bridge に戻す前に Copilot の禁止を解除する。古いアプリで同じスコープを保存すると、Copilot の禁止は失われる。
