## トラブルシューティング

### 接続できない

- `Connection refused`: アプリが終了したか、URI が古い。`run.log` の最後の `wsUri` を使う。`app.started` が出ていなければビルド中。
- 30秒で失敗する: 端末のスリープやデバッガの一時停止でアプリが応答していない。
- アプリが落ちた: `run.log` のスタックトレースを見て起動し直し、[startup.md](startup.md) の接続からやり直す。

### 要素が見つからない・反応しない

1. `get_interactive_elements` で今の画面を確認する。画面外なら `scroll_to`。
2. `UI integrations` の警告が出ていれば `connect` の結果を確認する（[startup.md](startup.md)）。
3. 操作が成功と返ったのに画面が変わらない場合は、ネイティブのダイアログが前面に出ていないか agent-device で確認する。

### 操作のコツ

- 指定は `key` > `identifier` > `text` > 座標の順に選ぶ。キーがなければコードに `ValueKey` を足す。
- 一覧はボタンの中の文字を `Text` として返す（例: `FilledButton, Key: "approve_button", Text: "今回だけ許可"`）。文字のない `IconButton` は tooltip が `Text` になり、`tap(text: "戻る")` で押せる。文言は言語設定で変わるので、キーがあればキーを使う。
- `Text` に複数行（`\n`）が入る要素は、その全文では `tap(text:)` に一致しない。キーか、中の1つの文字で指定する。
- 同じキーが繰り返される画面（カードの一覧、複数端末プレビュー）は `ancestor_keys` で範囲を絞る。プレビューの端末は `multi_device_preview.screen.<n>`。
- 入力欄は入力中の値、チェックボックスやスイッチは `value`、ラジオは `selected` が一覧に出る。スクリーンショットを撮らずに状態を確認できる。
- `enter_text` の直後の送信は無視されることがある。一覧で値を確認してから `send_button` を押す。
- `get_logs`: アプリの `logger` の記録（直近1000件、起動時から）を返す。`FlutterError` も含む。`print` / `debugPrint` を直接使った出力とネイティブのログは含まないので、`run.log` を見る。
- `take_screenshots`: 画面を見ずに証跡だけ残すときは `inline: false`。
- `hot_reload` は `main()` や初期化の変更を反映しない。`hot_restart` を使い、依存関係の変更後は起動し直す。
- `long_press`: session card の長押しでアクションシートを開ける。ストア撮影用のモック `Session List` は長押しの処理が空なので、実画面で確認する。
- `swipe`: `Slidable`（recent session card、Git画面の stage / unstage / revert）と `Dismissible` に使える。`swipe(key: "recent_session_<id>", direction: "left")` のようにキーで指定し、実行後に一覧を取り直す。長押しで始まるドラッグ（並べ替え）は `hold_duration` を付ける。
- クリップボードは Marionette から読めない。iOSシミュレーターでは agent-device の `clipboard read` を使う。

### ネイティブダイアログで操作が止まる
- **原因:** 権限ダイアログやシステムアラートは Flutter の外側に描画され、Marionette の要素一覧にもタップ対象にも現れない
- **対策:** agent-device の `alert get` / `alert accept` / `alert dismiss` で処理する。詳細は [agent-device.md](agent-device.md)
