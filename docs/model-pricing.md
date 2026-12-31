# API価格換算の単価表

サブスクリプションで使った会話を「APIの標準価格ならいくらか」に換算するための単価表。日別の集計は [token-usage.md](token-usage.md)。実装は [model-pricing.ts](../packages/bridge/src/model-pricing.ts)。**請求額ではない。** アプリでは `≈$1.23` と表示し、バーをタップした詳細に「推定コスト」と、請求額ではない旨を出す。

## 金額の出どころ

| ツール | 出どころ |
| --- | --- |
| Claude | SDK の `total_cost_usd`（累計の推定額）。単価表は使わない |
| Copilot | `/usage` の AI credits（1 credit = 0.01 USD）。単価表は使わない |
| Codex | 単価表。`account/usage/read` の `threadUsage` に公式の推定額の欄があるが、0.177.3 で1スレッドを試すと `null` だった |
| Antigravity | 単価表。`agy` は金額を返さない |

## アプリへの送り方

Bridge は会話全体のコンテキスト使用量とコストを `session_usage`（`contextUsage`、`cost: { usd, estimated, partial }`）で送る。毎回それまでの値を置き換える。履歴の同期では履歴より先に送る。アプリは最後の値を覚えておき、次の値が届くまで表示する。Bridge が `session_usage_v1` を通知する場合、読み込んだメッセージの合計は表示しない（会話の一部だけの金額になるため）。

- 履歴には残さず、最新の値をセッションが持ち、履歴の同期のたびに送り直す。
- 古いアプリは未知の種別をエラー表示するので、`client_capabilities.supportedServerMessages` で要求したアプリにだけ送る。古い Bridge では届かず、バーは以前の項目のまま。
- `estimated`: API価格への換算。Claude のサブスクリプション、Codex、Antigravity が該当する。Claude の API キー利用では SDK の計算額をそのまま出す（これも SDK の推定で、請求書の額ではない）。
- `partial`: 含まれないターンがある。Antigravity は再開前のトークンを報告しないので、再開した会話に付く。
- Claude の `result.cost` は、これまでどおりサブスクリプションでは送らない。古いアプリが推定額を `$` 表示して請求額に見えるため。
- Antigravity のコンテキスト使用量と、Copilot のコンテキスト使用量・credits は、従来どおり設定のスナップショットに入る。

精度の限界:

- 1回でも価格の分からないモデルを使った会話は、合計が過小になるのでコストを出さない。
- Codex のサブエージェントは別スレッドなので含まない。
- 再開した Codex の会話では、再開前の分を現在のモデルの標準単価でまとめて換算する。途中で変えたモデル、Fast、長文の割増は反映されない。

## 出典（2026-12-31 確認）

- OpenAI: <https://developers.openai.com/api/docs/pricing>（`.md` を付けると表をテキストで取れる）。キャッシュ書き込みは 30 分の単価
- Gemini: <https://ai.google.dev/gemini-api/docs/pricing>。有料枠の Standard
- Claude（Antigravity 内）: <https://platform.claude.com/docs/en/about-claude/pricing>。キャッシュ書き込みは 5 分の単価

`gemini-3.8-flash` は 2027-01-01 からの価格を入れている（2026-12-31 までは半額）。

## トークンの数え方

ツールで数え方が違うので、`PricedTokens` に渡す前に揃える。

| | Codex 0.177.3 | agy 1.6.4 |
| --- | --- | --- |
| `inputTokens` | キャッシュの読み書きを**含む**。引いて渡す | キャッシュの読み取りを**含まない** |
| 出力 | 推論を含む。`reasoningOutputTokens` を足さない | 思考を含む。`thoughtTokens` を足さない |
| 単位 | `tokenUsage.last` がモデル呼び出し1回分 | `session/prompt` の `usage` がターン内の全呼び出しの合計 |

- Codex は 1 回の入力が 272,000 トークンを超えると、その呼び出し全体の単価が上がる。ターンの合計ではなく、呼び出しごとに計算して足す。
- Codex のキャッシュ書き込みと、`agy` の `cachedWriteTokens` は、確認した範囲ではすべて 0 だった。`agy` の入力に書き込み分が含まれるかは未確認。

## 換算額を出さないもの

- 表にないモデル。名前が似たモデルの単価で代用しない。
- `gpt-reserve`、`codex-auto-review`: 公開価格がない。
- `gemini-pro-orchestrator`、`gemini-pro-orchestrator-neon`: 価格ページに載っていない。

含まれないもの: 検索などツールの従量料金、地域による割増、割引。

## 更新

新しいモデルが選べるようになったとき、または価格改定があったときに、公式ページの値で `PRICES` と確認日を更新する。選べるモデルは Codex の `model/list` と `agy models` で確認する。
