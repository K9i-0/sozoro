# Landing page captures

The LP uses screenshots of Sozoro's real widgets, with curated fixture
conversations. No chat bubbles, network indicators, or playback controls are
redrawn in HTML. Crops on the LP open the original full screenshot.

## Capture on macOS

Run `flutter run -d macos --debug` in `apps/mobile_preview`. Keep the preview
window in front. Restart the process after Dart changes because a hot restart
can crash the media player. For LP Video and LP Audio only, prepare and serve
the two media files as described below.

To refresh the collaboration images, run these commands from the repository
root in a second terminal. Set `VM` to the WebSocket URI for this preview
(`ws://127.0.0.1:PORT/TOKEN=/ws`). The keys limit writes to the requested
scenarios. The iPhone capture also saves the Duo outer screen.

```bash
raw=apps/mobile/fastlane/screenshots/en-US
assets=docs/install/assets
tmp=$(mktemp -d)
node scripts/store-preview/capture.mjs "$VM" --only iphone --keys 01_running_sessions
node scripts/store-preview/capture.mjs "$VM" --only ipad --keys 05_dark_workspace
node scripts/store-preview/capture.mjs "$VM" --only site --keys bot-chat,session-messaging --out "$tmp"
cwebp -q 88 -resize 804 0 "$raw/01_running_sessions.png" -o "$assets/running-sessions.webp"
for key in bot-chat session-messaging; do
  cwebp -q 88 -resize 804 0 "$tmp/$key.png" -o "$assets/$key.webp"
done
cwebp -q 88 -resize 1600 0 "$raw/ipad_05_dark_workspace.png" -o "$assets/workspace-en.webp"
bash apps/mobile/fastlane/screenshots/compose.sh
bash scripts/feature-graphic/generate.sh
python3 scripts/store-preview/validate.py
for locale in en-US ja zh-Hans ko; do
  asc screenshots validate --path "apps/mobile/fastlane/screenshots/store_duo/$locale" --device-type APP_IPHONE_DUO
done
```

The validator also reads the Android changelog for the current build number
from `apps/mobile/pubspec.yaml`. It stops if that file is missing. The separate
Duo check uses `asc` 6.3.0 and works without signing in.

Check the resulting WebPs and README banners visually. Quit the preview with
`q` and stop the fixture server if you started it.

## Capture on an iPhone simulator

1. Run `bash scripts/landing-preview/prepare.sh` (requires ffmpeg).
2. Run `node scripts/landing-preview/serve.mjs`. This serves only three media
   fixtures on `127.0.0.1:8898`, with HTTP range support. The generated files
   stay in `/private/tmp/ccpocket-lp-media`; they are not bundled with the app.
3. Launch `apps/mobile/lib/main.dart` in debug mode on an iPhone simulator.
   Use Dart MCP when available, otherwise `flutter run -d <simulator-id>`.
4. Connect Marionette to the VM Service URI. Set `ccpocket.setLocale` to `en`
   and `ccpocket.setTheme` to `dark`.
5. Open `ccpocket.mock.openScenario` with one of the names below (or use the
   **Landing Page** section in Mock Preview). Between captures, call
   `ccpocket.popToRoot`.
6. Capture with `xcrun simctl io <simulator-id> screenshot <output.png>`.
   For Video, tap `file_peek_video_viewport` to reveal the controls before
   capturing. The sample clip and audio should both report a 12s duration.
7. Convert with `cwebp -q 88 -resize 804 0 <output.png> -o <asset.webp>`.
8. Restore the locale/theme, clear any `simctl status_bar` override, and stop
   the app and fixture server after capture.

| Scenario | Actual UI | LP asset |
| --- | --- | --- |
| Self-Hosted Agents (store scenario) | Three agents with grouped parallel workers | running-sessions.webp |
| Dark Workspace (iPad store scenario) | Expanded worker group, Codex conversation and matching Git diff | workspace-en.webp |
| LP Bot Chat | Mugi delegates checkout tests in a separate worktree and reports the result | bot-chat.webp |
| LP Session Messaging | Codex starts a Claude worker, messages an Antigravity session and receives a reply | session-messaging.webp |
| Task Progress (store scenario) | CodexSessionScreen with a task list in progress | task-progress.webp |
| Approval List (store scenario) | Session list with inline approvals | approvals.webp |
| Git Actions (store scenario) | Git changes screen | git-review.webp |
| LP Network | Network Resilience store scenario + real pending-delivery panel | network.webp |
| LP Imagegen | CodexSessionScreen + generated-image chat group | imagegen.webp |
| LP Video | CodexSessionScreen + File Peek video player | video.webp |
| LP Audio | CodexSessionScreen + File Peek audio player | audio.webp |

The site build copies `docs/install/assets/` to `site/public/assets/`.
The full store run writes seven iPhone, seven Duo and five iPad captures to
`apps/mobile/fastlane/screenshots/en-US/`. Use `--only site --out <dir>` for
Git Actions, Bot Chat, Session Messaging, Video and Audio. Only the last two need the
fixture server. To capture just those, add `--keys video,audio`.

In Session Messaging, the sent text names `@UI Polish`. The unsent follow-up
shows the Antigravity mention color in the composer. The inbox bar shows the
queued count and delivery controls. Expand it to read the reply from UI Polish.
The phone preview uses 82% text size for this conversation only. The iPad
shows a longer exchange and the matching diff. Session links stay in the
preview, and the list is read-only if a live workspace is mounted behind it.

LP scenarios are registered only in debug mode. The app's actual theme and
controls remain unchanged. Imagegen loads `assets/ui-concepts-abc.jpg`
from the fixture server; the short MP4 and WAV are local playback
fixtures. Preview fixtures do not invoke an AI provider.

The iPad Pro landscape image (2752×2064) becomes a 1600×1200 WebP. The
iPhone 17 Pro images (1206×2622) become 804×1748 WebPs.

To use another fixture host, set `--dart-define=LP_MEDIA_BASE_URL=<origin>`.
For Android emulators, the host loopback is typically `http://10.0.2.2:8898`.
The default host is for an iOS simulator on the same Mac.

## Playback verification

The iPhone 17 Pro simulator loaded both 12s fixtures. Video playback advanced
and paused successfully. Audio loaded its duration and responded to mute and
play/pause controls, but its playback position stayed at zero in this simulator.
Audio playback therefore remains unverified on a physical device; the LP image
captures the real loaded audio player, not a simulated playback state.
