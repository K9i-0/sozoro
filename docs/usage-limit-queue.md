# Usage Limit 中の入力キュー

Claude / Codex / Antigravity が利用制限を通知したセッションでは、以降の `input` を
既存の1件キューに保持する。`delivery: steer` や delivery 未指定でもキューが優先される。
既に次ターン待ちの入力がある場合も、その入力を制限解除まで保持する。
制限に到達した元の作業自体は自動再実行しない。Codex の自動復帰設定とは別の機能であり、
ユーザーのキュー入力がある場合は自動復帰を取り消して二重送信を防ぐ。

## 検出と解除

- Claude: SDK の `rate_limit_event.status = rejected` と assistant の `error = rate_limit`。
  構造化通知の解除時刻を優先し、時刻がない場合は既存 Query の usage API で補完する。
  補完対象は共通5h/7d枠と現在のモデルに対応する枠（`model_scoped` の行を含む）。warning / allowed からは制限を推測しない。
  - `rejected` でも `isUsingOverage` / `overageInUse` が true なら追加利用枠が送信を賄っているので待たない（Claude Code 自身の判定と同じ）。usage API で `extra_usage.is_enabled` が true のときも枠切れを理由に保持しない。
  - API キー・Bedrock・Vertex にはプラン枠がない（usage API の `rate_limits_available = false`）。その 429 は一時的な拒否なので待機に入れず、入力は通常どおり送る。
- Codex: `turn/start` の拒否と実行中ターンの終端失敗。上流が再試行中の通知は対象外。
  エラーの解除時刻を読み、`account/rateLimits/read` の使い切った枠で補完する。
- Antigravity: ACP に構造化された通知がないため、`agy` が最後に送る1チャンクの通知文
  （`⚠ Individual quota reached. … Resets in 1h23m48s.`）を読む。詳細は
  [antigravity-acp-integration.md](antigravity-acp-integration.md) の「利用枠切れ」。
  - 解除予定は通知文の残り時間に5秒足した時刻。`agy usage` はタイマーで呼ばない方針なので、
    解除時刻になったら再確認せずに送る。残り時間のない通知では待機に入れない。
  - 枠は Gemini 系と Claude / GPT 系で別。モデルを別の枠へ切り替えると、その枠の状態に合わせて
    すぐ送信するか、保持し直す。
  - キュー入力がなくても解除時刻に制限を外す（他セッションからのメッセージ配送も制限中は止まるため）。
- Claude / Codex は、解除時刻になったら利用状況を再確認する。まだ制限中なら新しい時刻まで保持する。
  時刻不明・利用状況取得失敗では入力を送らず、60秒後に再確認する。
  取得は10秒で打ち切り、古い確認結果が新しい拒否通知を上書きしないよう管理する。
- 解除確認後も別ターンや承認処理の最中なら次の `input_ready` まで待つ。
  タイマーは Node の上限を超えない長さに分割する。

## プロトコルとUI

既存の `conversation_queue.items[]` とセッションの `queuedInput` に任意フィールドを追加する。

- `waitingForUsageLimit`: 利用制限待ち
- `retryAt`: 解除予定のISO日時（不明の場合は省略）
- `clientMessageId`: 対応するローカル送信を識別するID

アプリは解除予定時刻、または時刻確認中を表示し、差し込み操作を隠す。
編集・取消は既存の操作を使う。待機中の入力はキューパネルに置き、
Bridge管理キューのIDに一致する楽観表示だけを取り除く。
Claude SDK内部の `queued: true` ACKだけではバブルを削除しない。

新しいクライアントメッセージは追加しない。古いアプリは追加フィールドを無視し、
従来のキュー表示のまま待機できる。新アプリ＋古いBridgeは従来の次ターンキューとして動作する。

## ライフサイクル

タイマーはBridgeが管理するため、アプリの切断・バックグラウンド移行には依存しない。
再接続では既存のセッションスナップショットから待機情報を復元する。
キュー取消・セッション停止／終了・破棄ではタイマーも破棄する。
既存キューと同様、Bridge再起動をまたぐ永続化と、別セッションへの制限状態の伝播は行わない。
