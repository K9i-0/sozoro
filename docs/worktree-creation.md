# worktree の作成

Bridge が新しいセッション用の worktree を作る方法と、その判断。

## 背景

以前は `git worktree add` を `execFileSync` で実行していた。追跡ファイルが約12GB・3万6千個あるリポジトリでは、1つの worktree の作成に約3分・13GB かかった。その間は Bridge のイベントループ全体が止まり、アプリとの通信、bot、ほかのセッションがすべて応答しなくなった。

bot が worker を3つ続けて起動したときは、最後の1つを除いて `worker_failed` になった。次の worker の worktree 作成が終わった直後に前の worker が失敗しているので、停止が明けた時点で ACP 要求の60秒タイムアウトが先に発火したと推定している（2026-12-19 の調査）。元のエラーはログに残っていなかったため、以後は bot の操作の失敗理由を Bridge のログに出す。

## 方式

- **非同期で作る。** worktree の作成と postCreate フックは非同期の子プロセスで実行する（[worktree.ts](../packages/bridge/src/worktree.ts)）。`SessionManager.create()` は同期のまま、新しい worktree を作らない。新しい worktree が必要な呼び出し元は、先に `SessionManager.prepareWorktree()` を await し、返ったオプションを `create()` に渡す。準備していない `useWorktree` を渡すと `worktree_not_prepared` で失敗する。
- worktree が不要な開始は待ちを挟まず、従来と同じ順序で同期的に作る。
- 拒否される開始（Codex の service tier、許可外の追加ルート）では worktree を作らない。`createFromStart()` の検査と `needsNewWorktree()` をそろえておく。
- 子プロセスの標準入力は閉じる。`execSync` と同じく、入力を読むフックが待ち続けないようにする。
- プロジェクトがリポジトリのサブディレクトリでも、クローンはリポジトリの最上位から行う。メインのチェックアウトでは `--no-optional-locks` で読み、ほかのセッションのコミットと index のロックを取り合わない。
- ブランチ名は従来どおり `ccpocket/<セッションID>`。`prepareWorktree()` が先にセッションIDを決め、`create()` がそのIDを使う。
- bot は worktree の作成を待つ間も worker の表示名を予約し、同時に起動した worker が同じ名前にならないようにする。
- 作成に失敗したとき、bot の worker は失敗を返す。それ以外のセッションは従来どおりプロジェクトのフォルダで続行し、チャットの先頭に理由を表示する。

## フックの承認

`.gtrconfig` の `postCreate` / `preRemove` はシェルコマンドで、リポジトリと一緒に届く。コミットされていなくても、メインのチェックアウトにあれば読まれる。信頼していないリポジトリを開いただけで実行されないよう、Bridge のマシン上で人が承認したものだけを実行する（[worktree-hook-trust.ts](../packages/bridge/src/worktree-hook-trust.ts)）。

- 承認を記録するのは `sozoro-bridge trust-hooks <プロジェクト>` だけ（[trust-hooks-command.ts](../packages/bridge/src/trust-hooks-command.ts)）。フックのコマンド、コピー規則、`.worktreeinclude` のパターンをすべて表示し、端末で確認を取る。端末がないときは `--yes` が必要。`--revoke` で取り消す。worktree の作成・削除の経路（アプリ、エージェントの `start_worker`、bot、セッションの再開）には、承認を記録する処理が無い。
- 承認は「プロジェクトのディレクトリ」と「worktree の準備内容全体（フックのコマンド列、`[copy]` の規則、`.worktreeinclude` のパターン）の SHA-256」の組。`~/.ccpocket/worktree-hook-trust.json` に保存する。どれかの変更・追加・削除・並べ替えがあれば再承認が必要になる。コメントや空行の変更では不要。
- コピー規則と `.worktreeinclude` を承認に含めるのは、メインのチェックアウトにある未コミットのファイルや gitignore 対象のファイルを worktree に入れてからフックが動くため。規則やパターンを1行足すだけで、承認済みのフックに別のファイルを実行させられる（`make setup` に対する `GNUmakefile` など）。承認が保証するのは表示した行までで、コピーされるファイルやコマンドが実行するファイルの中身は含まない。
- `.gtrconfig` と `.worktreeinclude` は worktree ごとに1回だけ読む。コピー、承認との照合、実行は同じ読み取り結果を使う。`.worktreeinclude` の照合で git に渡すのも、その読み取り結果の写しである。読み取りから照合までは同期処理で、途中に Bridge の他の処理は入らない。
- コピー規則と `.worktreeinclude` は、フックが未承認でも適用する。承認を待つのはフックだけ。
- プロジェクトのディレクトリは、Bridge と `trust-hooks` の両方が同じ関数（`canonicalPath`）で正規化する。シンボリックリンクを解決し、大文字小文字を区別しないファイルシステムでは保存されている表記にそろえる。`trust-hooks` は記録のあとに Bridge と同じ照合を行い、一致しなければ記録を取り消してエラーで終わる。
- 判定は実行箇所の `createWorktree()` と `removeWorktree()` で行い、呼び出し元をすべて覆う。
- 未承認の `postCreate` は実行せず、worktree は作る。スキップしたコマンドと承認用のコマンドを、セッションのチャットの先頭（`worktree_setup_failed`）と Bridge のログに出す。承認済みで正常終了したフックは Bridge のログに出し、失敗したフックだけチャットにも出す。
- `removeWorktree()` は、対象がそのプロジェクトの worktree（`listWorktrees()` が返すもの）でなければ、何も実行せずに失敗する。`remove_worktree` は `worktreePath` も許可ディレクトリ内か確認する。
- 未承認の `preRemove` があるときは、worktree を削除せずにエラーを返す。削除した後ではフックを実行できないため。`preRemove` は非同期で実行し、120 秒で打ち切る。

### コピーは worktree の外に書かない

新しい worktree はリポジトリの内容のチェックアウトなので、コピー先のパスの途中のディレクトリや、コピー先そのものがシンボリックリンクのことがある。大文字小文字を区別しないファイルシステムでは、ディレクトリ `D/` とシンボリックリンク `d` を両方含むツリーが、クローンではディレクトリ、新しい worktree ではリンクになる。リンクをたどってコピーすると、Bridge 自身が worktree の外、たとえば `~/.ccpocket/worktree-hook-trust.json` に書いてしまう。

- `[copy]` と `.worktreeinclude` のコピーは `WorktreeWriter`（[worktree.ts](../packages/bridge/src/worktree.ts)）を通す。コピー先のディレクトリを上から1段ずつ `lstat` で確かめ、シンボリックリンクは解決先が worktree の中のディレクトリであるときだけたどる。存在しないディレクトリは確認済みの実ディレクトリの下に1段ずつ作る。
- ファイルは書き込み用に開かない。新しい名前を排他的に作り（`COPYFILE_EXCL`）、既存のファイルは別名で作ってから `rename` で置き換える。コピー先がシンボリックリンクなら拒否する。`includeDirs` のコピー先がシンボリックリンクのときも拒否する。
- 拒否したものは、セッションのチャットの先頭と Bridge のログに出す。
- 確認と書き込みは同期処理で続けて行うので、Bridge の他の処理は挟まらない。確認した時点のパスにシンボリックリンクは含まれない。その瞬間に worktree の中のディレクトリを別プロセスが差し替えれば書き込み先を変えられるが、それができるプロセスは同じユーザーで任意のファイル操作ができ、承認ファイルを直接書ける。

### 承認ファイルの条件

Bridge が承認として扱うのは、`trust-hooks` が書いたとおりのファイルだけ。通常のファイル（リンクではない）で、Bridge のユーザーが所有し、モードが 0600、置かれているディレクトリも同じユーザーの所有で他者が書き込めないこと。チェックアウトからコピーされたファイルやエディターが作ったファイルは通常 0644 なので無視される。ただし umask が 077 の環境では新しいファイルがすべて 0600 になるため、これは2つ目の歯止めであり、1つ目は上のコピーの制限である。Windows にはこのモードが無いので、ファイルの種類だけを確認する。条件に合わないディレクトリには `trust-hooks` も記録しない。

### 承認の記録をエージェントから守る

エージェントは作業ディレクトリのファイルを確認なしで編集できるモードで動くことがある（Claude の worker の既定は `auto`、使えなければ `acceptEdits`）。承認の記録がその作業ディレクトリに入ると、エージェントが自分で承認できてしまう。

- Bridge のデータディレクトリ（`~/.ccpocket`）とその中は、セッションのプロジェクト・追加ディレクトリ・既存 worktree にできない。`SessionManager.create()` が拒否するので、開始・再開・モード変更・worker・bot のすべてに効く。`createWorktree()` もそこをプロジェクトとする worktree を作らない。
- `start_worker` でエージェントが `project` を名指しするときは、承認の記録を含むディレクトリ（`~/.ccpocket` の親、つまりホームディレクトリやその上）も拒否する。`project` を省いた worker は親と同じ場所で動く。そこはユーザーが選んだ場所なので拒否しない。
- どちらの判定も、パスの文字列に加えてディレクトリのデバイス番号と inode 番号で比べる。macOS の `/System/Volumes/Data/Users/...` のように、`realpath` が解決しない別名でも同じディレクトリと分かる。
- 残る経路：ユーザー自身がホームディレクトリ（またはその上）をプロジェクトにして始めたセッション、権限を制限しないモード（`bypassPermissions`、Codex の Full Access）のエージェント、エージェントに実行を許したコマンド（`trust-hooks --yes` など）。ペアリング済みのアプリは操作している本人のクライアントで、`~/.ccpocket` へのファイルのアップロードや端末で承認ファイルを書ける。

この変更より前からフックを使っているプロジェクトでは、承認するまでフックが実行されない。スキップの通知に出るコマンドを Bridge のマシンで一度実行すれば元に戻る。

アプリからの承認は未実装。追加するときは、新しいクライアントメッセージを古い Bridge の `unsupported_message` に対応させる。

## macOS のクローン

macOS で新しいブランチを HEAD から作るときは、[worktree-clone.ts](../packages/bridge/src/worktree-clone.ts) が次の手順で埋める。

1. `git worktree add --no-checkout -b <branch>` で空の worktree を作る。
2. メインのチェックアウトで HEAD と一致する通常ファイル（`git diff HEAD` に出ないもの）を、ディレクトリごとにまとめて `cp -c -p` でクローンする。APFS では clonefile(2) によりブロックを共有するので、容量はほぼ増えない。
3. `git read-tree HEAD` と `git update-index --refresh` で index を作る。クローンしたファイルの inode と ctime は変わるので、ここで内容を一度ハッシュし直す。
4. `git diff` に残ったもの（シンボリックリンク、メインで変更中のファイル、クローン中に変わったファイル、クローンに失敗したもの）を `checkout-index --force` で HEAD に戻す。worktree は HEAD のきれいな状態で始まる。
5. `git worktree add` と同じく post-checkout フックを実行する。

既存ブランチの checkout、別ボリューム、macOS 以外、途中の失敗では通常のチェックアウト（`git reset --hard`）に切り替える。`BRIDGE_WORKTREE_CLONE=0` で常に通常のチェックアウトにする。

### 計測（mmu、追跡ファイル 34,268 個・約12GB）

| 方式 | 所要時間 | 容量 | イベントループの停止 |
|---|---|---|---|
| 以前（同期 `git worktree add`） | 約3分 | 約13GB | 作成中ずっと |
| クローン | 約70秒（クローン約3秒＋ハッシュ） | 約76MB | 最大51ms |
| クローン、3つ同時 | それぞれ約60秒 | ほぼ増えない | 最大61ms |

所要時間の大半は index のハッシュ計算。メインの index を流用しても inode と ctime が違うため、通常の `git status` で再計算になり省けない。

### 採用しなかった案

- Node の `fs.copyFile` の `COPYFILE_FICLONE`：macOS の libuv では通常のコピーになり、`COPYFILE_FICLONE_FORCE` は `ENOSYS` になる。
- ファイルごとの `cp -c`：3万回以上のプロセス起動になる。ディレクトリ単位でまとめる。
- 重いディレクトリを sparse-checkout で外し、メインを参照する：作業の中心になるディレクトリ自体が大きく、worktree からの書き込みがメインに入ってしまう。
