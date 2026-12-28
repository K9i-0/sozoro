# ACP プロバイダーの追加

Sozoro は App と Bridge の間で [WebSocket Protocol v1](protocol-versioning.md) を使い、Bridge と CLI の間で Agent Client Protocol（ACP）を使う。両者のバージョンと capability は別々に交渉する。登録済みの [Antigravity](antigravity-acp-integration.md) を例に、GitHub Copilot、Cursor、OpenCode などを追加する手順を示す。

## Bridge の責務

| 場所 | 担当 |
| --- | --- |
| [acp-transport.ts](../packages/bridge/src/acp-transport.ts) | 標準入出力による起動・終了、行単位の JSON-RPC、双方向の要求 ID、タイムアウト、通知と応答の配送 |
| [acp-protocol.ts](../packages/bridge/src/acp-protocol.ts) | ACP の設定・モード・ツール・添付の共通変換。CLI 固有の値を解釈する箇所はアダプターに置く |
| [acp-provider.ts](../packages/bridge/src/acp-provider.ts) | カタログ、実行中の設定、起動引数、プロセスの操作とイベント、最近のセッションの型 |
| [acp-provider-registry.ts](../packages/bridge/src/acp-provider-registry.ts) | 固定 ID から検出処理、カタログ、履歴、再開時の保存値、プロセスクラスを引く。クライアントから実行ファイルやコマンドを受け取らない |
| [session.ts](../packages/bridge/src/session.ts) と [session-start.ts](../packages/bridge/src/websocket/handlers/session-start.ts) | `start` の検証済みの値をまとめ、登録したプロセスを生成する。`SessionManager.create` の第8引数は従来の Antigravity の呼び方を受け付ける共通の `acpOptions`。追加の CLI も同じ引数を使う |

## WebSocket Protocol v1

`session_list.protocolCapabilities` で `acp_providers_v1` は共通メッセージの実装を示す。`<provider>_v1` はその CLI を検出できたときだけ広告する。App はこの2つを確認して共通カタログを要求する。検出結果は接続後に更新されることがある。

| 方向 | メッセージ | 内容 |
| --- | --- | --- |
| App → Bridge | `get_provider_catalog` | `provider`、任意の `requestId`。新規セッション向けの選択肢を取得する |
| Bridge → App | `provider_catalog` | 要求した `provider` と `requestId` を返す。成功時は `catalog`、未検出・対象外・取得失敗時は `error`。要求元にだけ送る |
| Bridge → App | `session_list` | 検出済みで有効なキャッシュがある場合に `providerCatalogs[provider]` を載せる。一覧の配信自体は CLI を起動しない。実行中の設定は `sessions[].acpSettings` |
| App → Bridge | `start` | `provider` と任意の `model`、`thoughtLevel`、`permissionMode`。思考レベルは CLI の ID をそのまま渡せる。旧 App の `effort` も受け付ける |
| App → Bridge | `set_provider_settings` | 任意の `sessionId` と、空でない `model`、`thoughtLevel` の少なくとも一方。App は対象の Bridge セッション ID を指定する。省略時は既存の `resolveSession` で解決する。承認モードは従来の `set_permission_mode` を使う |
| Bridge → App | `system` | `acpSettings` はそのセッションの設定全体。初期化・設定変更・履歴の再同期時に反映する。新しい CLI の設定通知は `subtype: "acp_settings"` |

`AcpCatalog` は `models: [{id, name}]`、`modelOptions: [{id, name, thoughtLevels}]`、`permissionModes` と、任意の `model`、`baseModel`、`thoughtLevel`、`agentVersion`、`authMode`、`tier` を持つ。系統を区別しない CLI は `modelOptions: []` とし、App は `models` を表示する。`AcpSettings` には現在選べる `thoughtLevels` や現在の `permissionMode` なども入る。

モデルで選択肢が変わるため、Bridge はモデルを変更してから思考レベルを適用する。対象外なら `set_provider_settings_unsupported`、途中で拒否されたら `set_provider_settings_rejected` と実際の設定を返す。未登録の ID や形式が不正な要求は従来のパーサーで拒否し、`unsupported_message` を返す。

最近のセッションは `list_recent_sessions.provider` で絞る。一覧に複数の CLI を混ぜる場合は `includeProviders` に App が扱える追加の ID だけを指定し、Antigravity には従来の `includeAntigravity` を維持する。`resolve_session_link` は同じプロバイダーの実行中セッションと最近の履歴を順に確認する。

## 互換性

- **旧 App と新 Bridge**　`antigravity_v1`、`antigravity_v2`、その他の専用 capability と旧要求・応答を維持する。Antigravity では `session_list.antigravityCatalog`、`sessions[].antigravitySettings`、`system.antigravity` に共通キーと同じ値を載せ、設定通知の subtype も `antigravity_settings` を保つ。
- **新 App と旧 Bridge**　`antigravity_v2` があれば `get_antigravity_catalog` / `antigravity_catalog` と `set_antigravity_settings`、単一モデルの変更には `set_antigravity_model` を使う。`antigravity_v1` のみなら事前カタログを要求しない。起動時は旧 `effort` が受理する値だけ変換し、その他のレベルは省略して CLI の既定値に任せる。オフラインで保留した起動も接続先に合わせる。
- **未対応の応答**　`unsupported_message` は [chat_message_handler.dart](../apps/mobile/lib/services/chat_message_handler.dart) の `_unsupportedActions` に登録する。設定変更では対象のチャットで選択を戻して更新を案内し、カタログでは要求した画面で案内する。接続先の変更や CLI の消失で待機中の要求を解除する。

以上の旧 Wire 経路は Protocol v1 のサポート終了まで維持する。保存済みの `antigravityModel` / `antigravityThoughtLevel` も読み書きし、保存形式を移行するまで削除しない。

## 新しい CLI を追加する PR

### 1. Bridge

1. 対象 CLI の公式仕様、バージョン、認証方法を確認する。まず [ACP の設定 API](https://agentclientprotocol.com/protocol/v1/session-config-options) と [セッション一覧](https://agentclientprotocol.com/protocol/v1/session-list) の対応を確認し、独自の推定やログの使用が必要なら不足点と適用範囲を記録する。
2. [providers.ts](../packages/bridge/src/providers.ts) の `PROVIDERS` に永続的な ID を加える。同じ ID でレジストリに `label`、`detect`、`extraCapabilities`、`Process`、`cachedCatalog`、`catalog`、`listRecent`、`forgetRecent`、`isNamed`、`resumeOptions` を実装する。キャッシュは接続先・認証に応じて分離する。履歴には正しい `provider` とその CLI の `sessionId` を入れる。
3. `AcpSessionProcess` と `AcpProcessEvents` に沿って起動・再開、入力、承認、設定変更、停止を実装する。初期化と設定変更で `system.acpSettings` を配信する。CLI が明示したモードだけを対応付け、引き継ぎ時も未対応の権限を渡さない。ワーカーやセッション間ツールの利用は別途対応が必要。
4. CLI がない場合、カタログの成功と失敗、履歴とリンク、起動・再開、設定の部分失敗、旧 Antigravity 経路をテストする。リポジトリ直下で `npm test --workspace=packages/bridge`、`npx tsc --noEmit -p packages/bridge/tsconfig.json`、`npm run bridge:build` を実行する。

### 2. App

1. [provider_descriptor.dart](../apps/mobile/lib/models/provider_descriptor.dart) の `Provider` に、例えば `example('example', 'Example', requiredBridgeCapability: 'example_v1')` を追加する。共通の承認モードに対応する場合だけ `supportsPermissionMode: true` を指定する。試験的な CLI は `optIn: true` で既定をオフにする。オフの間はタブ・フィルター・最近のセッションに出さず、カタログも要求しない。Bridge が検出するまで設定にも表示しない。Sozoro のツール、コミットメッセージの生成、追加ディレクトリに対応しない CLI は、それぞれのフラグを `false` にする。
2. `Provider.isOptional` を通じて [BridgeService](../apps/mobile/lib/services/bridge_service.dart)、新規作成、表示モデル設定、チャットの選択画面を共用する。タブ間の選択の分離、再接続、非対応の Bridge、実行中の設定反映を `Provider.optional` のテストで確認する。
3. メッセージを変更した場合は [契約チェック](protocol-contract-check.md) に従い、`apps/mobile` で `dart run tool/protocol_surface.dart` を実行して生成差分をコミットする。`flutter test test/protocol_surface_test.dart` とリポジトリ直下の `npx tsc --noEmit -p packages/bridge/tsconfig.json` の両方を通す。
