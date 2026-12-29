# ワーカーポリシー（Worker Policy）

2026-12-29 策定。Bot と Sozoro から起動した通常セッションの両方で、ワーカー起動の好みと制約を一元管理する仕組み。

## 目的

- 「特定のプロバイダー（例: Antigravity / Gemini）はワーカーに使わない」
- 「Codex は普段は Light Effort、徹底的な作り込みでは Persistent」
- 「Usage に余裕のあるツールを使う」
- 「3D の仕上げは Claude」
- 「ユーザーの指示がなくても積極的にワーカーを起動する / 指示があるときだけ起動する」

といった好みと制約を、**Bot やセッションとの自然言語のやり取り**をメイン動線として作成・更新し、次のワーカー起動や判断から自動で効かせる。UI からの閲覧・編集はサブ動線として提供する。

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
- **`update_worker_policy`**（書き込み）
  - 会話でユーザーが伝えた好みを `global` / `project` / `bot` スコープへ保存・置換・削除する。
  - **安全ガード**: ユーザーの直接発言ターンでのみ許可する。他セッションからの配送メッセージ処理中、ワーカー返信の要約中、スケジュール実行中、およびワーカーセッションからは拒否する。シークレットや権限昇格・プロンプトインジェクションの典型表現を検査する。
- **Bot の `start_session` 拡張**
  - 任意引数 `model` と `effort` を追加し、通常セッションの `start_worker` と同じくタスク単位でモデル・推論強度を使い分けられるようにする。権限モードは従来どおり設定から解決し、ツール引数では変更できない。`TOOL_VERSION` を 16 へ更新する（Copilot 対応で 17）。

## Sozoro 起動セッションと Bot への注入

ポリシーが空（`disabledProviders` 空、`autonomy === "default"`、`rules` 空）のときは何も注入しない。設定があるときだけ、起動時にコンパクトなポリシーブロックを注入する。

- **Bot**: 既存の `ROLE.md` / `MEMORY.md` 注入と同じ経路（`bots/service.ts` の `prompt()`）で、Global + 担当プロジェクト + Bot 個別のマージ済みポリシーを注入する。
- **通常セッション（Claude）**: `SdkProcess` の `systemPrompt: { type: "preset", preset: "claude_code", append }` に追記する。
- **通常セッション（Codex）**: `CodexProcess` の `thread/start` パラメータ `developerInstructions` に注入する。
- **通常セッション（Antigravity）**: ACP に `developerInstructions` が無いため、初回ターンのプロンプト先頭にシステムコンテキストブロックとして前置する（履歴の `user_input` にはユーザー原文を保持する）。
- **通常セッション（Copilot）**: 最初のプロンプトの末尾にテキストブロックとして付ける（Copilot は先頭をタイトルに使うため）。Bridge は履歴とタイトルからこのブロックを取り除く。Copilot のターミナル画面には表示される。モデルに届かないスラッシュコマンドには付けない。

## WebSocket プロトコルと互換性

- Bridge は capability `worker_policy_v1` を広告する。
- クライアントメッセージ:
  - `get_worker_policy`: 現在の全スコープのポリシーと `version` を `worker_policy_result` で返す。
  - `set_worker_policy`: 楽観ロック（`version`）付きで指定スコープを更新し、`worker_policy_result` を返しつつ全クライアントへ `worker_policy_updated` をブロードキャストする。
- 古い Bridge（`worker_policy_v1` なし）ではアプリ側のポリシー編集セクションを非表示にする。古いアプリは `worker_policy_updated` を無視するため後方互換を保つ。
- Copilot を禁止できるのは `copilot_sozoro_tools_v1` を広告する Bridge のみ。それより古い Bridge は `copilot` を含むポリシーファイルを読み込めず、更新するまで全スコープのポリシーを適用しない（ファイルは残る）。古い Bridge に戻す前に Copilot の禁止を解除する。古いアプリで同じスコープを保存すると、Copilot の禁止は失われる。
