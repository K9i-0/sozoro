# API価格換算の単価表

サブスクリプションで使った会話を「APIの標準価格ならいくらか」に換算するための単価表。実装は [model-pricing.ts](../packages/bridge/src/model-pricing.ts)。**請求額ではない。** 画面に出すときは `≈` を付け、目安であることを示す。

## 金額の出どころ

| ツール | 出どころ |
| --- | --- |
| Claude | SDK の `total_cost_usd`（累計の推定額）。単価表は使わない |
| Copilot | `/usage` の AI credits（1 credit = 0.01 USD）。単価表は使わない |
| Codex | 単価表。`account/usage/read` の `threadUsage` に公式の推定額の欄があるが、0.177.3 で1スレッドを試すと `null` だった |
| Antigravity | 単価表。`agy` は金額を返さない |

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
