# Remote Terminal

Sozoro の中から Bridge ホストのシェルを直接操作する。ちょっとしたコマンド実行のために
別のターミナルアプリ（Ghostty など）へ切り替えずに済ませ、さらにモバイルからも同じ
ターミナルへ接続して作業できるようにするのが目的。

状態: 実装済み・未リリース（2026-12-06）。

## 決定済み（2026-12-06、所有者）

1. **デスクトップ配置は中央チャット下のボトムペインにする。** Git / Explore などの
   右ペインと同時に開けるようにする。モバイル（シングルペイン）では既存ツールと同じ
   全画面遷移（スワイプバック対応）として扱い、画面幅変更で接続やバッファを失わない。
2. **`panes` パッケージへの全面置換は今回は見送る。** 既存の
   [adaptive-workspace-layout.md](adaptive-workspace-layout.md) の `Stack` 契約と
   Flutter 3.50 の `material_ui` 移行方針との衝突を避けるため、既存の常設スロット構造に
   ボトムペインを追加する。
3. **Bridge 側のターミナル機能はデフォルト有効＋無効化フラグにする。** 認証済み
   クライアントは元々エージェント経由で任意コマンドを実行できるため、無効化したい環境
   向けに `BRIDGE_DISABLE_TERMINAL=1`（および `bridge-config.json` の `disableTerminal`）
   を用意する。
4. **起動ディレクトリ（`cwd`）は `BRIDGE_ALLOWED_DIRS` 内なら任意のディレクトリを許可する。**
   登録済みプロジェクトに限定しない（ホーム直下なども可）。ファイル閲覧の設定は起動範囲に影響しない。
5. **条件未達・古い Bridge のときは画面内で更新案内または原因案内を出す。** モバイルでは
   キーボード上に補助キーバー（`Ctrl`, `Alt`, `Esc`, `Tab`, 矢印, `^C` 等）を設ける。

## Bridge 設計

### PTY バックエンド

- `@lydell/node-pty` を `packages/bridge` の `optionalDependencies` として追加する。
  Node-API ベースの prebuilt バイナリをプラットフォーム別 `optionalDependencies` で配布する
  ため `node-gyp` ビルドが不要で、Node 22+ を横断して動作する。
- `terminal-manager.ts` で遅延動的 `import("@lydell/node-pty")` を行う。未対応 OS/CPU や
  `--omit=optional` 環境でロードできなくても Bridge 起動自体は失敗させず、ターミナル操作時
  のみ `terminal_unavailable` を返す。
- macOS でパッケージ展開時に `prebuilds/darwin-*/spawn-helper` の実行権限（`+x`）が落ちる
  既知問題に備え、spawn 前に権限を確認し不足時は `chmod 0o755` を試行（失敗したら
  `terminal_unavailable` と修復コマンドを返す）。
- `doctor.ts` に `category: "optional"` の `Terminal (PTY)` チェックを追加する。

### 権限・環境変数・ライフサイクル

- **認証**: 既存の WebSocket API キー認証に従う。
- **`cwd` 検証**: 指定パス（省略時は既定の許可ディレクトリ／ホーム）に対し、
  `isPathAllowed` + `realpath` 後の `isCanonicalPathAllowed` + ディレクトリ実在チェックを行う。
  許可範囲外は `terminal_not_allowed` で拒否する。
- **環境変数**:
  - `BRIDGE_DISABLE_TERMINAL=1`: ターミナル機能を無効化（`bridge-config.json` の `disableTerminal` でも設定可）。
  - `BRIDGE_TERMINAL_MAX_SESSIONS`: 同時 PTY 上限（既定 `8`）。
  - `BRIDGE_TERMINAL_IDLE_TTL_MINUTES`: クライアント未接続時のアイドル終了時間（既定 `60`）。
- **出力バッチングとリングバッファ**:
  - 出力は短い間隔（16ms）またはサイズ上限（16KB）で結合し、attach 中のクライアントのみへ
    `terminal_output` を配信する。
  - 再接続・マルチクライアント共有のため PTY ごとに直近 256KB の出力リングバッファを保持し、
    `terminal_attach_result.replayData` で返す。切り詰めたリプレイは行頭から始める
    （エスケープシーケンスの途中から描画しないため）。
  - 同時起動数が上限のとき、終了済みで誰も attach していない端末があればその枠を新しい端末に
    回す。
- **流量制御**: 1 つのターミナルの出力は 4MB/秒（50ms の窓ごとの予算）までとし、超えたら
  PTY の読み取りを止めて次の窓で再開する。購読クライアントの送信キュー
  （`ws.bufferedAmount`）が 1MB を超えたときも止め、256KB を下回るまで待つ。制御なしでは
  `yes` のような暴走出力が Bridge のイベントループを占有し（実測で CPU 100%）、同じ
  プロセスで動くエージェントセッションを巻き込む。
- **共有時の主導権**: PTY のサイズは 1 つなので、ターミナルごとに「操作中のクライアント」を
  1 つ決める。開いたクライアントが最初の操作中で、以後は**最後に入力したクライアント**に移る。
  - クライアントごとに最後に要求したサイズを覚え、PTY は操作中のクライアントのサイズにする。
    他のクライアントの attach / resize は記録するだけで、相手の画面を作り直させない。
    モバイルが見に来ただけではデスクトップの桁数は変わらず、モバイルで打ち始めた時点で
    モバイルの桁数になる。入力していない側の表示は相手の桁数のまま（tmux と同じ割り切り）。
  - 操作中のクライアントが抜けたら、残っているクライアントへ移す。
  - プログラムからの端末問い合わせ（DA・カーソル位置報告など）へのエミュレータの自動応答は、
    クライアントが `terminal_input` に `reply: true` を付けて送る。Bridge は操作中の
    クライアントの応答だけを PTY へ渡し、応答では主導権を移さない。2 台が同時に表示して
    いても応答は 1 つになる。
- **自動応答として通すのは定型の報告だけ**: 端末の出力は信頼できない（`cat` したファイルや
  リモートコマンドの出力も問い合わせを含められる）。応答は PTY への入力になるので、出力側が
  決めた文字列を返す応答はシェルに「打ち込まれる」。該当するのはウィンドウタイトルの報告
  （`CSI 21 t`）、iTerm2 の変数報告（`OSC 1337 ; ReportVariable`）、優先補助文字集合の報告
  （DECRQUPSS。制御文字を含む 2 バイトをそのまま返す）で、この 3 つには応答しない。
  - 通すのは数字・16 進数・決まった記号だけでできた報告（DA、DSR・カーソル位置、DECRPM、
    XTVERSION、DECRQSS、XTGETTCAP、サイズ、フォーカス、色など）。1 メッセージに報告 1 つ。
  - アプリはそれ以外の応答を送らず、Bridge も `reply: true` の入力がこの形式でなければ PTY へ
    書かずに捨てる。両方で確認するのは、片方だけ更新された組み合わせでも防ぐため。形式の一覧は
    アプリの `isTerminalQueryReply`（`terminal_cubit.dart`）と Bridge の
    `isTerminalQueryReply`（`terminal-manager.ts`）にあり、揃えて更新する。
  - `reply` のない入力（ユーザーの打鍵・貼り付け）は従来どおり検査しない。
- **読まないクライアント**: 送信キューが詰まったまま 10 秒経ったクライアント（バックグラウンドに
  回ったモバイルなど）は接続を切る。Bridge には ping による切断がなく、放置すると他の
  クライアントの出力まで止まり続けるため。切られた側は再接続時にリプレイで追いつく。
- **クリーンアップ**:
  - クライアント切断（`ws.on("close")`）時は購読解除のみ行い、PTY は即終了しない（スマホの
    バックグラウンド復帰やデスクトップ↔モバイル共有のため）。購読者ゼロの状態でアイドル TTL
    を超えた PTY を自動回収する（タイマーは `.unref()`）。
  - Bridge 終了時（`wsServer.close()`）は `terminalManager.destroyAll()` で全 PTY を確実に
    終了させる。

## プロトコル（v1 後方互換）

`protocolVersion` は `1` のまま追加する。

- `BRIDGE_PROTOCOL_CAPABILITIES` に **`terminal_v1`** を追加する（「Bridge がターミナル
  プロトコル v1 を理解する」ことを表す。無効化や PTY 非対応とは別で、古い Bridge との
  判別に使う）。
- `OPT_IN_SERVER_MESSAGE_TYPES` に **`terminal_output`** と **`terminal_exit`** を追加する。

### Client → Bridge

| `type` | フィールド |
| --- | --- |
| `terminal_list` | `requestId`, `projectPath?` |
| `terminal_open` | `requestId`, `projectPath?`, `sessionId?`, `cols`, `rows` |
| `terminal_attach` | `requestId`, `terminalId`, `cols`, `rows` |
| `terminal_detach` | `terminalId` |
| `terminal_input` | `terminalId`, `data`, `reply?` |
| `terminal_resize` | `terminalId`, `cols`, `rows` |
| `terminal_close` | `requestId`, `terminalId` |

### Bridge → Client

| `type` | フィールド |
| --- | --- |
| `terminal_list_result` | `requestId`, `terminals?`, `projectCwd?`, `error?`, `errorCode?` |
| `terminal_open_result` | `requestId`, `terminal?`, `error?`, `errorCode?` |
| `terminal_attach_result` | `requestId`, `terminalId`, `terminal?`, `replayData?`, `error?`, `errorCode?` |
| `terminal_output` (opt-in) | `terminalId`, `data` |
| `terminal_exit` (opt-in) | `terminalId`, `exitCode?`, `signal?`, `closed?` |
| `terminal_close_result` | `requestId`, `terminalId`, `error?`, `errorCode?` |

`terminal_list` は Bridge 上の全ターミナルを返す（`projectPath` で絞り込まない）。
`projectCwd` は要求の `projectPath` を正規化したパスで、`TerminalSummary.cwd` と比較できる。
クライアントはこれで「このプロジェクトのシェルが既にあるか」を判定する。

`terminal_exit` は 2 通りある。シェルが終了しただけのときは `closed` なしで届き、端末は
Bridge に残る（出力を読み返せる。`terminal_close` で消す）。`closed: true` は端末が Bridge
から消えたことを表し（どれかのクライアントが閉じた、または購読者なしでアイドル TTL を
超えた）、attach 中の全クライアントへ届く。受け取ったクライアントはタブを取り除く。

`TerminalSummary`: `{ terminalId, cwd, sessionId?, shell, title, cols, rows, createdAt, exited, exitCode? }`

`errorCode`:
- `terminal_disabled`: `BRIDGE_DISABLE_TERMINAL=1` で無効化されている
- `terminal_unavailable`: PTY バックエンドがこの環境で利用できない
- `terminal_not_allowed`: `cwd` が `BRIDGE_ALLOWED_DIRS` 外またはディレクトリではない
- `terminal_not_found`: 指定 `terminalId` が存在しない
- `terminal_limit_reached`: 同時起動数上限に達した
- `terminal_spawn_failed`: シェル起動に失敗した

### 互換性・エラー UI

- 古い Bridge（`protocolCapabilities` に `terminal_v1` がない、または `unsupported_message`
  が返る）では、ターミナル UI 内で既存画面（`GitHubErrorView` / `GitHistoryErrorView` /
  `FileEditorScreen`）と同じ「Bridge の更新が必要です」画面＋アップデートコマンドコピー導線を
  表示する。`_unsupportedActions` には登録しない。
- 新しい Bridge で `terminal_disabled` / `terminal_unavailable` / `terminal_not_allowed` 等が
  返った場合は、原因に応じたメッセージと `sozoro-bridge doctor` 等の案内を表示する。

## App 設計（Flutter）

### ターミナルとセッションの関係

- ターミナルペインはワークスペースに 1 つで、セッションを切り替えても開いたまま、タブも
  そのまま残る。タブには Bridge 上の全ターミナルが並ぶ（他のプロジェクト・他の端末で
  開いたものを含む）。
- ペインを開いたとき、選択中セッションのプロジェクト（worktree があればそのパス）に
  生きているシェルがあればそれを選び、なければそこで新しく開く。「+」も選択中セッションの
  プロジェクトで開く。
- セッションを閉じる（Back / `⌘W` / Close Session）とペインも閉じる。PTY は Bridge に
  残るので、開き直せば続きから使える。
- シングルペインでは、ターミナルがチャットの裏に回っている間のトグルは「閉じる」ではなく
  「前面に出す」になる。
- セッション一覧のカードは、そのセッションのディレクトリ（worktree があればそのパス）で
  シェルが動いているとターミナルのアイコンを出す。2 つ以上なら数も出す。終了済みのタブは
  数えない。ターミナルはセッションではなくディレクトリに属するので、同じディレクトリの
  セッションには全部アイコンが付く。Bridge は `session_list` の各セッションに
  `terminalCount`（0 のときは省略）を載せ、シェルの起動・終了・クローズのたびに一覧を
  配信し直す。この項目を送らない Bridge ではアイコンは出ない。

### 接続と復帰

- 再 list / 再 attach は WebSocket が開いた時点ではなく、Bridge が capability を通知した
  後（`session_list` 受信後）に行う。それより前の `terminal_*` は `BridgeService` が破棄し、
  capability も未確定で「古い Bridge」と誤判定するため。
- list / open / attach は 15 秒で応答がなければ失敗として再試行ボタンを出す。
- 切断中はターミナルを読み取り専用で表示したままバナーで知らせる。再接続後は一覧を
  取り直し、消えた端末のタブを外し、アクティブな端末へ attach し直す（Bridge が再起動して
  いた場合は新しいシェルを開く）。
- attach 時のリプレイは PTY のサイズに合わせてから書き込み、その間エミュレータの応答
  （DA / カーソル位置報告など）は送らない。過去の問い合わせへの応答が今のシェルへ入力
  されるのを防ぐ。
- この端末が attach 済みのタブへの切り替えは再 attach しない（バッファは出力を受け続けて
  いる）。

### 既知の制約

- Windows / Linux / iPad では、ターミナルにフォーカスがあっても `Ctrl+J`（iPad は `⌘J`）は
  ペインの開閉になり、シェルには届かない（VS Code と同じ）。macOS の `Ctrl+J` はシェルに届く。
- 修飾キー（補助キーバーの `Ctrl` / `Alt`）は 1 文字の入力にだけ掛かる。貼り付けと IME の
  確定文字列には掛けない。

- **パッケージ**: `xterm2` (`^5.6.0`, MIT)。
- **状態管理**: `apps/mobile/lib/features/terminal/` 配下に Freezed `TerminalState` と
  `TerminalCubit` を配置。複数ターミナルのタブ切替・新規作成・既存 PTY への attach・
  再接続リプレイを管理する。
- **Workspace 統合**:
  - `WorkspaceNavigationState` にボトムターミナルペイン状態（`terminal`, `terminalEntry`,
    `terminalInFront`）を追加し、`WorkspaceShellScreen` に常設の `workspace_bottom_slot`
    （`WorkspacePaneNavigator` + 水平リサイズハンドル + `SharedPreferences` 高さ永続化）を
    追加する。
  - マルチペイン時は中央チャットの下に配置し、右ペイン（Git / Explore / GitHub / Gallery）と
    同時に開ける。シングルペイン（モバイル）時は全幅前面スライド遷移として表示する。
  - デスクトップショートカット（`⌘J` / `Ctrl+J`）と macOS メニューから開閉でき、ターミナルに
    フォーカスがある間は `Ctrl+W` / `Ctrl+K` / `Ctrl+R` 等のアプリショートカットがシェル入力を
    奪わないようにガードする。
- **モバイル補助キーバー（`TerminalAccessoryBar`）**:
  - キーボード直上に 1 行の横スクロールバーを配置：`Esc`, `Tab`, `Ctrl`（トグル/ロック）,
    `Alt`（トグル/ロック）, `^C`, `^D`, `↑`, `↓`, `←`, `→`, `|`, `-`, `/`, `~`, 貼り付け,
    キーボード収納。
  - `Ctrl` / `Alt` がトグルされている状態でソフトウェアキーボードから文字入力した場合も、
    対応する制御文字 / ESC プレフィックスへ変換して送信する。
