## Widget Keys 一覧

各画面のインタラクティブ要素に付与されたValueKey。`tap` や `enter_text` では key 指定が最も確実。

### Session List Screen (ホーム画面)
- `session_list` — セッション一覧ListView
- `search_field` — セッション検索入力
- `search_button` — 検索トグルボタン
- `refresh_button` — セッション一覧リフレッシュ
- `disconnect_button` — サーバー切断
- `new_session_fab` — 新規セッション作成FAB
- `load_more_button` — セッション追加読み込み

### 接続画面 (未接続時)
- `machine_connect_button` — 保存済みマシンの接続ボタン
- `machine_menu_<id>` — 保存済みマシンのメニュー（編集・削除）
- `scan_qr_button` — QRスキャンボタン
- `demo_try_button` — 接続せずに試す（iOS のみ表示）

デスクトップと Web の「マシンを追加」は1欄のシートを開く。
- `quick_connect_input` — 接続リンク・URL・アドレスの入力欄
- `quick_connect_paste_button` — クリップボードから貼り付けて接続
- `quick_connect_hidden_summary` — API キー入りの入力を伏せた表示（`quick_connect_clear_button` で解除）
- `quick_connect_api_key_input` — Bridge がキーを要求したときだけ出る欄
- `quick_connect_submit_button` — 接続
- `quick_connect_advanced_button` — 従来の多項目フォームを開く

従来のマシン追加フォームの入力欄（ホスト・ポート・APIキー）にはキーがない。E2E の接続は `bash scripts/e2e-env.sh connect`（ディープリンク）を使う（[e2e.md](e2e.md)）。

### Chat Input Bar
- `message_input` — メッセージテキスト入力
- `send_button` — メッセージ送信
- `voice_button` — 音声入力
- `stop_button` — ストリーミング停止
- `slash_command_button` — スラッシュコマンドメニュー

### Approval Bar (承認バー)
- `approve_button` — ツール実行承認
- `reject_button` — ツール実行拒否
- `approve_always_button` — Always承認モード
- `view_plan_header_button` — プランヘッダー表示
- `plan_feedback_input` — プランフィードバック入力

### Message Action Bar
- `copy_button` — メッセージコピー
- `plain_text_toggle` — プレーンテキスト表示切替
- `share_button` — メッセージ共有

### Plan Card & Detail Sheet
- `view_full_plan_button` — プラン詳細シート表示

### New Session Sheet
- `dialog_project_path` — プロジェクトパス選択
- `dialog_permission_mode` — パーミッションモード選択
- `dialog_worktree` — Worktreeトグル
- `dialog_worktree_branch` — Worktreeブランチ入力
- `dialog_start_button` — セッション開始ボタン

## Mock UI テスト (Bridge不要)

Bridge なしで、チャットや承認などの見た目と挙動を確認できる。Marionette のカスタム拡張でシナリオを直接開く。

```
1. アプリ起動・接続（startup.md）
2. call_custom_extension  ccpocket.mock.openScenario  scenario: "Approval Flow"
3. get_interactive_elements → 操作 → get_logs でエラーを確認
4. call_custom_extension  ccpocket.popToRoot
```

- シナリオ名は `apps/mobile/lib/mock/mock_scenarios.dart` の `name` と完全一致。同名が複数ある場合は先にあるもの（チャット側）が開く。
- よく使うもの: `Approval Flow`、`AskUserQuestion`、`Multi-Question`、`Streaming`、`Plan Mode`、`Error`、`Full Conversation`、`All Approval UIs`、`Session List (All Providers)`。
- 表示の切り替え: `ccpocket.setTheme`、`ccpocket.setLocale`（`locale`: `en` / `ja` など。空文字で端末の設定に戻す）。
- 使える拡張と引数は `list_custom_extensions` で確認する。
