## アプリ起動ワークフロー

### シミュレーターの画面表示

Xcode 27.2 以降、Simulator.app は廃止され Apple の `DeviceHub.app`（bundle id `com.apple.dt.Devices`）に置き換わった。`open -a Simulator` は失敗する。画面を表示するときは次を使う。

```bash
open "$(xcode-select -p)/../Applications/DeviceHub.app"
```

`xcrun simctl` と `flutter run -d <udid>` は GUI がなくても動く。sim-preview の「Expo Device Hub」は別製品。

### Step 1: 起動

`flutter devices` でデバイスIDを確認し、長時間実行を管理できるツール（バックグラウンド実行）で起動する。`--machine` は stdin が閉じると落ちるので、`sleep` で開いたままにする。

```bash
cd apps/mobile
(sleep 7200 | flutter run -d <device-id> --machine > /tmp/<作業名>/run.log 2>&1)
```

ログに `app.started` が出たら起動完了。`app.debugPort` の `wsUri` が接続先になる。出ていなければビルド中かエラーなので、ログを見る。

```bash
grep -o '"wsUri":"[^"]*"' /tmp/<作業名>/run.log | tail -1
```

### Step 2: Marionette 接続

```
mcp__marionette__connect
  uri: <wsUri>          # http://127.0.0.1:<port>/<token>=/ の形でもよい
  required_ui_libraries: ["material_ui", "cupertino_ui"]
```

- `UI integrations: configured` と返れば、ボタン・入力欄・トグルを操作部品として認識できる状態。`missing` なら `apps/mobile/lib/services/marionette_configuration.dart` の設定が外れている。
- 自動接続はしない。アプリを起動し直したら新しい URI で `connect` し直す。
- MCP サーバーは `.mcp.json` / `.codex/config.toml` で版を固定している。`marionette_flutter` を上げるときは `marionette_material` / `marionette_cupertino` と両設定の `marionette_mcp@<版>` を揃える。設定の変更はセッションの再起動後に効く。

### Step 3: 接続確認

`get_interactive_elements` で要素一覧が返れば操作できる。

### MCP ツールが使えないとき（marionette CLI）

サブエージェントなどで `mcp__marionette__*` が見えない場合は、同じ操作を CLI で行う。版は MCP と揃える（`dart pub global activate marionette_cli <版>`）。

```bash
marionette --uri "$URI" get-interactive-elements
marionette --uri "$URI" tap --key approve_button
marionette --uri "$URI" enter-text --key message_input --input "..."
marionette --uri "$URI" take-screenshots --output /tmp/<作業名>/a.png
marionette --uri "$URI" get-logs
```

カスタム拡張（`ccpocket.*`）を呼ぶ CLI コマンドはない。VM Service の `ext.flutter.<拡張名>` を直接呼ぶ。

## profile ビルドで検証する

Marionette は release 以外（debug / profile）で有効。性能計測（`ccpocket.performance.*`）や release に近い挙動の確認は profile で行う。

- iOS シミュレーターは profile を実行できない。Android エミュレーター、実機、macOS を使う。
- profile は hot reload 不可。コード変更後は再ビルドする。
- 下の手順で起動し、出力の VM Service URI をそのまま Marionette `connect` に渡す。

```bash
cd apps/mobile
flutter build apk --profile
flutter run -d emulator-5554 --profile --use-application-binary build/app/outputs/flutter-apk/app-profile.apk
```

`flutter run --profile` を直接使うと Android で `package identifier or launch activity not found` になる場合がある。先に APK をビルドして `--use-application-binary` で渡す。

## ツールの使い分け

| 目的 | 使うもの |
|------|---------|
| 起動・停止・テスト・解析・整形 | CLI（`flutter run`、`flutter test`、`dart analyze`、`dart format`） |
| Flutter 画面の確認・操作、アプリのログ、スクリーンショット、hot reload / restart | Marionette |
| ウィジェットツリーの詳細、レイアウト例外などのランタイムエラー | dart-mcp。`dtd` の `listDtdUris` → `connect` の後に `widget_inspector` / `get_runtime_errors` |
| 権限ダイアログ・システムアラート・回転などのネイティブUI | [agent-device](agent-device.md) |

ツールの引数は MCP のスキーマに従う。操作のコツは [troubleshooting.md](troubleshooting.md)。

## macOS で動かす

macOS の debug / profile ビルドは、リリース版とは別のアプリ「Sozoro Dev」（`com.k9i.ccpocket.dev`、DEV 帯つきアイコン）として起動する。データはリリース版と分かれているので、インストール済みの Sozoro を動かしたまま使える。初回は保存済みの接続先がない。

署名で失敗したら `bash scripts/macos-dev-signing.sh` を実行する。詳細は [docs/macos-dev-app.md](../../../../docs/macos-dev-app.md)。
