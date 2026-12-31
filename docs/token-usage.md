# 使用トークンの集計

Bridge 経由で使ったトークン数と、APIの標準価格に換算した推定コストを、日別・ツール別に記録する。アプリは「使用量」画面（ホームの「実行中」の横、または設定の「使用量」から開く）に、今日・今週・今月の合計と日別のグラフを出す。**請求額ではない。** 単価は [model-pricing.md](model-pricing.md)。

## 記録

各プロセスが、使った分だけを `token_usage` イベントで出し、`TokenUsageStore` が日別に足す。日付は Bridge のタイムゾーン。

| ツール | 出どころ | 含まれないもの |
| --- | --- | --- |
| Claude | 結果の `modelUsage` と `total_cost_usd`（会話の累計）の増分。サブエージェントを含む | 結果を返す前に停止したターン |
| Codex | `thread/tokenUsage/updated` の増分。サブエージェントのスレッドも同じ通知で数える | 他のクライアントのスレッド |
| Antigravity | `session/prompt` の `usage` | `usage` を返さないターン |
| Copilot | トークン数は `session/prompt` の `usage`（プロセス起動からの累計）の増分。金額は `/usage` の AI credits の増分 | Copilot 自身が累計に入れないトークン数（途中で止めたターンなど）。エラーで終わったターンの分は、直後の `/usage` か次のターンの結果から拾う |

- 再開した会話の、再開前の分は数えない。
- コミットメッセージの生成など、セッションの外の呼び出しは含まない。
- 価格の分からないモデルの分はトークン数だけを足し、その日に `unpriced` を付ける。
- 保存先は `~/.ccpocket/token-usage.json`（`SOZORO_TOKEN_USAGE_FILE` で変更可）。8765 以外のポートでは `token-usage-<port>.json`。400日分を残す。

### モデル別の内訳

日別・ツール別の合計に加えて、モデル別の合計を `models` に持つ。合計は従来どおりで、モデルの分からない分は合計にだけ入る。Claude の合計は従来どおり会話の累計の増分で、モデルごとの増分から足し上げない。そのため `models` の和は合計より小さいことがある。

| ツール | モデルの決め方 |
| --- | --- |
| Claude | `modelUsage` のモデルごとの増分。名前は `canonicalModel`、なければキー |
| Codex | 金額の換算に使うモデル。サブエージェントは自分のモデル |
| Antigravity | ターンの終わりに選ばれているモデル。思考レベルは除く |
| Copilot | ターンを送ったときに選ばれていたモデル。CLI はモデル別の量を返さないので、別のモデルを使うサブエージェントの分もここに入る。金額は `/usage` を読む前に次のターンが始まると、次のターンのモデルに入る |

この記録より前の日は合計だけで、あとから分けることはしない。

## 過去分の取り込み

最初の起動時に1回だけ、記録を始めた時刻より前の分をツールのログから足す。ログは既定で約1か月分しか残らず、形式も公開仕様ではないので、日々の記録には使わない。

- Claude: `~/.claude/projects` のうち `entrypoint` が `sdk-ts` のもの。Sozoro 以外で Agent SDK を使った分も混ざる。
- Codex: `~/.codex/sessions` と `archived_sessions` のうち `originator` が `ccpocket_bridge` のもの。Fast の割増は反映しない。
- Antigravity: 会話DBに非公開のバイナリ形式で入っており、読まない。Copilot も対象外。

途中で止まった場合は次の起動でやり直す。開始時刻を先に保存するので、二重には数えない。`SOZORO_TOKEN_USAGE_IMPORT=0` で無効にでき、`scripts/e2e-env.sh` のテスト用 Bridge は無効にしている。実測では約29GBのログで6秒だった（2026-12-31）。

## プロトコル

`get_token_usage` に `token_usage_result`（`today`、直近31日の `days`）を返す。Bridge は `token_usage_v1` を広告し、アプリはこれがある Bridge にだけ要求する。古い Bridge では画面に出ない。

`days[].providers` の各ツールは、任意の `models`（モデルIDごとの合計。形はツールの合計と同じ）を持つ。古いアプリは無視し、`models` のない Bridge ではアプリは内訳を出さない。
