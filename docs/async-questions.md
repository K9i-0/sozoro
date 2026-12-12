# チャットに残す任意質問

2026-12-12 に Codex CLI 0.177.3、Claude Code 2.1.345 と Agent SDK
0.3.341、Antigravity CLI 1.5.30 で確認した。

## プロバイダーの違い

- Codex の Default では `request_user_input_async` が使える。app-server が返す
  `agentMessage.questions` をカードにする。本文と旧 RPC との互換性は
  [Codex API 移行記録](codex-api-migration.md) を参照。
- [Claude Agent SDK](https://code.claude.com/docs/en/agent-sdk/user-input) の
  `AskUserQuestion` は canUseTool の回答を待つ。タイムアウト設定では
  任意のタイミングで回答できるカードにならない。
- [Antigravity ACP](https://antigravity.google/docs/ide/extensions/acp/) の
  `ask_question` は `elicitation/create` の応答を待つ。form を宣言しないと
  質問が通常のテキストになる。

Claude と Antigravity の通常セッションには Sozoro の MCP ツール
`ask_user_async` を追加する。質問文を `question`、任意の選択肢を改行区切りの
`options` に入れる。たとえば「配色の希望は ask_user_async で聞いて、
回答を待たずにレイアウトを進めて」と依頼できる。ツール選択はモデルが行う。
必須の質問、機密情報、承認には使わない。ツールは投稿した旨だけを返し、
ユーザーの同意や回答を合成しない。

Claude は SDK の MCP サーバー、Antigravity は ACP で渡す stdio サーバーを使う。
セッション間通信がオフのときは質問だけを公開する。Antigravity の単独モードは
HTTP リスナーもセッショントークンも使わない。既存の MCP 呼び出し履歴を
カードとして表示するため、古いアプリには通常のツール呼び出しとして見える。
各プロバイダーで実際に選択肢を投稿し、未回答で次の出力が届くことを確認した。

## 回答と承認

カードはチャット履歴に残り、入力欄を置き換えない。回答は質問を引用した
通常の入力として送る。送信直前に状態が変わっても処理を中断しないよう、
対応 Bridge には steer を指定し、実行中かどうかを Bridge が判定する。
実行中なら現在のターンに追加し、待機中なら次のターンを開始する。
非同期の質問には回答を特定する公式 ID がないため、後続のユーザー入力が
最初の質問文を引用している場合に回答済みと表示する。同文の再質問などで
判定がずれる可能性がある。履歴の表示だけに使い、権限の判断には使わない。

Codex の従来の RPC で `isBlocking: false` の質問には、解決まで既存の
`answer` を使う。必須質問やツール承認が届いたらそちらを優先し、解決後に
任意質問へ戻る。実行対象のコマンド、ファイル変更、権限要求、プラン承認を
カードで許可することはできない。
