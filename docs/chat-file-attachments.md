# チャットへのファイル添付

どのエージェントのチャットにも、種類を問わずファイルを添付できる（Issue #430）。ファイルは
Bridge のPCに保存し、そのパスをメッセージに書き足す。中身はエージェントが自分のツールで開く。

画像（最大5枚）と、Antigravity の PDF・音声・動画は、これまでどおりメッセージに入れて直接送る。

## 流れ

1. 添付シートの「ファイルを添付」で選ぶ（1メッセージ最大10件、1件512 MBまで）。この時点では送らない。
2. 送信すると、アプリが [ファイルアップロード](file-upload.md) と同じ手順で1件ずつ送る。WebSocket に中身は載せない。
3. すべて送れたら、`input.fileAttachments` に添付IDを付けてメッセージを送る。
4. Bridge はIDからファイルを探し、パスを書いた添付ブロックを本文の末尾に足してエージェントに渡す。

アップロードに失敗したとき、または未接続のときは送信せず、入力欄の本文とファイルを残す。送信済みの
ファイルはIDを覚えているので、もう一度送っても再アップロードしない。アップロード中にファイルを
外すと、送信も取りやめる。

## 本文のない送信

画像やファイルだけを送ると、本文は空のまま送る。何を求めているかは、会話の流れからエージェントが判断する。

- Bridge は画像があるとき、空のテキストブロックを付けずに渡す（Claude の API は空のテキストを拒否する）。
- これができる Bridge は `input_without_text_v1` を通知する。通知しない Bridge には、アプリがこれまでどおり
  「What is in this image?」などの既定文を付ける。古い Bridge に空の本文を送ると、Codex が次の入力を受け付けなくなる。
- 履歴では、画像だけのメッセージの本文が `[Image attached]` になることがある。アプリは画像を表示できればこれを出さない。
- Copilot は再開時に、画像だけのメッセージを空のテキストとしてリプレイする。Bridge はこれを `[Image attached]` として履歴に残す。
- Antigravity は再開時に、本文のないメッセージを何もリプレイしない。Bridge は `agy` の表示用ログから位置と添付の種類を補う（[詳細](antigravity-acp-integration.md)）。

## 保存場所と期限

```
~/.ccpocket/attachments/<会話ごとのID>/<添付ID>/<元のファイル名>
~/.ccpocket/attachments/.sessions/<ハッシュ>   # プロバイダーのセッションID → 会話ごとのID
```

- アプリは用途（`purpose: "attachment"`）とセッションだけを伝える。場所は Bridge が決め、アプリからパスは受け取らない。
- 会話ごとのIDは、再開・フォーク・巻き戻し・引き継ぎでも引き継ぐ。過去のメッセージのパスを開けるままにするため。
- 保存から30日で削除する（起動時と1日1回）。セッションの終了では消さない。期限は添付IDの時刻から計算する。
- 合計の上限は5 GiB（`BRIDGE_ATTACHMENTS_MAX_TOTAL_MB`）。1件512 MBを30日残すため、上限がないとディスクを埋めうる。
  超えるときは新しい添付を断る。古いものを先に消すと、画面に出ている期限より早く開けなくなる。
- `~/.ccpocket` には APIキーがあるので、エージェントに読ませるのは会話ごとのフォルダだけにする。

## 添付ブロック

```
<ユーザーの本文>

[sozoro attachments]
The user attached the files below. They are outside the project and read-only; open them with your own tools.
- /Users/me/.ccpocket/attachments/<会話ID>/<添付ID>/売上.csv (123 bytes, kept until 2027-01-30T00:00:00.000Z)
```

本文の一部にするのは、エージェント側の履歴に残るのが本文だけだから。再開した会話でも、アプリは同じ
表示を作れる。書く側は [attachment-store.ts](../packages/bridge/src/attachment-store.ts)、読む側は
[attachment_block.dart](../apps/mobile/lib/utils/attachment_block.dart)。形式は両方を一緒に変える。

アプリはブロックを本文から外し、ファイル名とサイズのチップで見せる。期限を過ぎたものは取り消し線と
「期限切れ」にする。セッション一覧の最初・最後のプロンプトと自動命名では、Bridge がブロックを外す。
本文の編集（送信済み・キュー中）ではファイルを引き継ぎ、送信の取り消しでは入力欄にファイルを戻す。

## 読み取りの許可

書き込みはどのエージェントにも許可しない。

| エージェント | 方法 |
| --- | --- |
| Claude | 権限ルール `Read(//<フォルダ>/**)` を `settings.permissions.allow` に渡す |
| Codex | 何もしない。サンドボックスはもともとプロジェクトの外を読める |
| Copilot | フォルダ内だけを対象にした読み取り・検索の承認要求に、Bridge が `allow_once` で答える |
| Antigravity | 同上 |

Claude の `additionalDirectories` は使わない。`acceptEdits` で添付ファイルの編集まで承認なしになる。
Antigravity の `additionalDirectories` も同じ理由で使わない。Bridge が答えるときは、要求にあるすべての
絶対パスについてリンクを解決し、フォルダの外を指すものが1つでもあれば通常の承認に回す。

### 確認結果（2026-12-31、実際のCLI）

| エージェント | 承認なしで読めた | 承認を求められた |
| --- | --- | --- |
| Claude（SDK 0.3.358） | `default` / `acceptEdits` / `plan` / `auto`、サンドボックス有効時の `default` / `acceptEdits`。Read・`cat`・`grep` | `default` / `acceptEdits` での隣のフォルダと編集、`python3 -c` などの一般のコマンド |
| Codex 0.177.3 | read-only、workspace-write、danger-full-access | `untrusted`（プロジェクト内の `cat` でも同じ）、書き込み |
| Copilot CLI 1.0.129 | `view`・`grep` | 隣のフォルダ、シェルの `cat` |
| Antigravity（agy 1.6.6） | `default` / `accept-edits` / `plan` | — |

- Copilot は、手元のアカウントで実モデルを使えなかった（403）。公式のオフラインモードと台本どおりに答えるモデルで、実際のCLIの承認要求だけを確かめた。
- iOS シミュレーターのアプリから添付した CSV を、Claude・Codex・Antigravity が承認なしで読んだ。セッションを再開したあとも読めた。
- 中身を取り出すのに一般のコマンドが要る形式（zip の `unzip` など）では、そのコマンドの承認が出る。
- Claude の `auto` と `plan` では、隣のフォルダも承認なしで読めた。モード自体の動作で、この許可によるものではない。`auto` では、頼まれた編集も承認なしで実行した。

## プロトコルと互換性

追加だけで、既存のメッセージの意味は変えない。Bridge は `protocolCapabilities` に `file_attachments_v1` を載せる。

| 項目 | 内容 |
| --- | --- |
| `prepare_file_upload.purpose` | `"attachment"`。`sessionId` が必須になり、`directoryPath` は使わない |
| `file_upload_ready.attachmentId` / `expiresAt` | 添付のときだけ付く |
| `input.fileAttachments` | `{ id, name?, mimeType?, size?, expiresAt? }` を最大10件。Bridge が使うのは `id` だけで、残りは送信待ちの表示用 |

- 新しいアプリと古い Bridge: 「ファイルを添付」を出さない。Antigravity の「PDF・音声・動画を添付」はこれまでどおり。
- 古いアプリと新しい Bridge: 添付は送れない。別の端末から添付したメッセージは、ブロックが本文としてそのまま見える。
- 添付が期限切れなどで見つからないとき、Bridge は `input_rejected` とエラーを返し、メッセージをエージェントに渡さない。

## 制限

- Bot のチャットには付けられない。
- 送信前のファイルは下書きに残らない。画面を離れると消え、アップロード中なら中止する。
- ID を指定しない Claude の「続きから」は、新しいフォルダになる。
