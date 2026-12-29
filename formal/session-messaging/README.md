# セッション間メッセージの形式仕様

`packages/bridge/src/session-messaging.ts`（`SessionMessenger`）の受信箱、配送、ステア、返信の貸し借り、停止時の後始末を [Quint](https://quint-lang.org/) でモデル化し、実装と突き合わせている。機能の仕様は [docs/session-messaging.md](../../docs/session-messaging.md)。

## 使い方

```bash
bash formal/session-messaging/quint/check.sh   # CI（Formal check）でも走る
bash formal/session-messaging/quint/full.sh    # 全探索と活性。Java が要る。手元で実行
```

動作を変えるときの手順と、失敗の読み方は [formal-check スキル](../../.claude/skills/formal-check/SKILL.md) にある。

| ファイル | 役割 |
|---|---|
| [quint/sessmsg.qnt](quint/sessmsg.qnt) | モデルと性質 |
| [quint/instances.qnt](quint/instances.qnt) | 大きさと仕込んだ退行ごとのインスタンス |
| [quint/check.sh](quint/check.sh) | 型検査、ランダム実行、実装への再生 |
| [quint/full.sh](quint/full.sh) | TLC による全状態の探索と活性の検査 |
| [quint/expected-violations.tsv](quint/expected-violations.tsv) | 破れることが期待される（インスタンス, 性質）。仕込んだ退行と、到達性の確認 |
| [quint/expected-liveness.tsv](quint/expected-liveness.tsv) | 活性の期待結果 |
| [quint/repro/replay.test.ts](quint/repro/replay.test.ts) | モデルのトレースを実際の `SessionMessenger` に流して状態を比べる |
| [../quint.sh](../quint.sh) | Quint のバージョン固定（ここ1か所） |

## 何をモデルにしているか

モデルの関数は `SessionMessenger` のメソッドに1対1で対応する（`sendP` ↔ `send`、`tryDeliver`、`deliverBatch` ↔ `deliverBatchAsNewTurn`、`turnEndP` ↔ `onTurnEnd`、`goneP` ↔ `onSessionGone`、`deliverNowP` / `deliverNowReturnP` ↔ `deliverNow` の `await` の前後、`steerRejectP` ↔ `onSteerRejected`）。

`SessionMessengerHost` の向こう側（`SessionManager` とプロバイダー）は環境で、セッションごとに「動いているか」「ターンの途中か」「入力を受けられないか」だけを持つ。1つの同期ハンドラを1アクションにし、他のイベントが割り込める次の3か所だけを分けている。

- `deliverNow` の `await host.steerNow(...)`。その間にターン終了、送信、停止、二度押しが挟まる。
- Codex と Copilot のステア拒否。`host.steer` が受け取ったあとで `onRejected` が来る。
- `SessionManager` がマイクロタスクで呼ぶ `poke`。

## 何を保証しているか

- **`check.sh`**: 各性質について、2万本×25ステップのランダム実行で反例が出ないこと。モデルから作った1000本のトレースを実装に流し、各ステップ後の状態がモデルと一致すること。証明ではない。
- **`full.sh`**: セッション2個、送信3通、受信箱の上限2の範囲（約850万状態、約4分）で、到達できる全状態で安全性が成り立つこと。活性は、送信2通、「今すぐ送信」とステアの拒否を各2回までに絞った範囲（約79万状態、1性質あたり約2分）。
- **どちらも保証しないこと**: `SessionManager` が実際にどのフックをいつ呼ぶか、プロバイダーがステアをいつ拒否するか。下の「環境についての仮定」として置いているだけ。エージェントがフッターの案内どおりに動くか、WebSocket 層、アプリも範囲外。

再生テストは実装の private フィールド（`mailboxes`、`links`）を読み、メッセージは本文（`m<番号>`）で見分ける。フィールド名を変えたら [replay.test.ts](quint/repro/replay.test.ts) も直す。再生で比べるのは、各セッションの受信箱（順番つき）・`active`・`owed`、リンク、ホストへの `deliver` / `steer` / `steerNow` の中身と順番、`send_message` の結果の種類（Delivered / Queued / Not sent / エラー）、ステア用フッターの有無。

## 性質

| ID | 内容 |
|---|---|
| `S1_noDuplicate` | 同じメッセージをホストに2回渡さない（拒否で戻った分は数えない） |
| `S2_conserved` | 送ったメッセージは、受信箱・ホストに渡し済み・`deliverNow` の処理中・破棄や停止で終了、のちょうど1か所にある |
| `S3_noSilentDrop` | 返信を待つ `message` が、相手に渡らず、送り主への通知もなしに消えることはない |
| `S4_replyOnce` | 1つの `message` への返信・失敗通知は高々1回 |
| `S5_activeInTurn` | 自動返信の対象（`active`）があるのは、そのセッションがターンの途中のときだけ |
| `S6_owedHanded` | `active`・`owed` にあるメッセージは渡し済みで、受信箱には無い |
| `S7_goneClean` | 止まったセッションの受信箱・`active`・`owed`・リンクは残らない |
| `S8_links` | リンクは双方向で、別プロジェクトの間にだけある |
| `S10_failureOnStop` | 停止時の `failure` は、延期した返信・自動返信の対象・受信箱の `message` の送り主にだけ、漏れなく送る。ステア済み（返信任意）の分には送らない |
| `S11_noResteerOnReject` | ステアを拒否されたメッセージを、その場で同じターンへステアし直さない |
| `L1_fair`（活性） | 受信箱に入ったメッセージは、いずれ相手に渡る（か、破棄・停止で終わる） |
| `L2_fair`（活性） | 自動返信の対象は、いずれ返信か失敗通知になる（か、延期される） |

`S9` は欠番（自動ターンの回数の上限。2026-12-24 に上限ごと外した）。

`W_*` は到達できることの確認。ステア、返信の延期、`deliverNow` の処理中、失敗通知、リンクに実際に届いていることを、「破れることが期待される性質」として毎回確かめる。

`M1`〜`M4` は仕込んだ退行。検査のたびに、対応する性質が破れることと、再生が実装と食い違うことを確かめている。

| 定数 | 退行 | 破れる性質 |
|---|---|---|
| `M1` | ステアを拒否されたら、その場で配送をやり直す（実装中に見つかった無限リトライ） | `S11_noResteerOnReject` |
| `M2` | `deliverNow` が `await` の前に受信箱から抜かない | `S1_noDuplicate`、`S2_conserved` |
| `M3` | 停止時に、ステア済みの `message` についても `failure` を送る | `S10_failureOnStop` |
| `M4` | `deliverNow` の `await` 中にセッションが止まりステアも失敗したとき、送り主に知らせない（このモデルで見つけて直した不具合） | `S3_noSilentDrop` |

## 環境についての仮定

- ターンが終わると `onTurnEnd` が呼ばれる（`input_ready`）。ユーザーのキュー入力が先に次のターンを始めていた場合は、ターンの途中のまま呼ばれる。
- ターンが始まったとき、入力を受けられない状態（承認待ち・圧縮・入力の処理中・利用上限）が解けたときに、`poke` が呼ばれる。安全性は、`poke` がそれ以外のいつ呼ばれても成り立つことを見ている。
- ステアの拒否はいつ届いてもよい。受け付け後に拒否が返りうるのは `ASYNC` のセッション（Codex と Copilot）だけ。
- `steerNow` が成功を返すのは、呼んだ時点でステアできる状態だったときだけ。
- `send_message`・`reply_later` は、そのセッションのターンの途中にだけ来る。
- 活性は、次の公平性のもとで見ている。ターンはいずれ終わる。予約された `poke` は走る。入力を受けられない状態はいずれ解ける。ステアの判定はいずれ決まる。`steerNow` はいずれ返る。ユーザーの操作は仮定しない（回数の上限で止まる受信箱が無くなったので、環境が進むだけで配送される）。失敗する「今すぐ送信」とステアの拒否は有限回（どちらも永久に続くと、メッセージは渡らないまま回り続ける）。

## わかっている限界

- **ステア済みの `message` の貸し（`notifyOnStop: false`）に期限が無い**: B が A の `message` をステアで受け取ると、B の次の A あて `send_message` は、どれだけ後でも `reply` になる。B が A に新しい依頼を送ったつもりでも、A には自動返信の付かない返信として届く。貸しは B が A に送るか、A が止まるまで残る。
- **あとからステアされた `message` には自動返信が付かない**: 送った時点で相手が承認待ちなどで受け取れず「Queued」と返したあと、相手が動き出してステアされた場合、送り主には「返信は新しいメッセージとして届く」と伝えてあるが、自動返信は来ない（方針B。相手のフッターには `send_message` で返す案内が出る）。
- **順番**: 拒否されたメッセージは受信箱の先頭に戻すが、その間に後から来たメッセージが先に渡っていることがある。送った順に届くことは性質にしていない。
- **止まった送り主**: 他のセッションの受信箱に残った、止まったセッションからのメッセージは消さない。渡されると `active`・`owed` に止まった送り主が載る。返信は捨てられるので害はないが、`owed` の項目は残る。
- **モデルにないもの**: `host.deliver` の失敗、`host.steerNow` を持たないホスト（`deliverNow` が同期の `host.steer` を使う経路。本番の `SessionManager` は必ず `steerNow` を持つ）、複数宛先の `send_message`、`list_sessions`・`read_session`、名前の解決と `@name` の解析（単体テストの範囲）、本文の整形。
- **ワーカー**: `start_worker` の最初の依頼（`startAssignment`）、それに伴うリンクの追加、`mark_worker_complete` と自動クローズはモデルにない。単体テスト（`session-messaging.test.ts`、`workers/session-workers.test.ts`）で見ている。
- **リンク**: モデル上は「ユーザーの入力でしか増えない」が構造的に成り立つだけ。`[sozoro` / `[ccpocket` で始まる入力を除く判定や `@name` の解析は単体テストで見ている。
- **範囲の大きさ**: 全探索はセッション2個（同じプロジェクト）、送信3通まで。別プロジェクトのセッションを含む3個・4通はランダム実行と再生だけ。
- **ランダム実行の限界**: 2万本のランダム実行では出ず、全探索で初めて出た反例がある（今はない自動ターンの回数の上限を、「今すぐ送信」のステア待ちのあいだに始まったターンの分だけ超えていた）。配送まわりを変えたら `full.sh` まで流す。
