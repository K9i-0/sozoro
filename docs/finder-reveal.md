# Show a project file in Finder

The native macOS file preview has a folder button with the tooltip **Show in
Finder / Finderで表示**. It is available while preview content is loading and
when an in-app preview is unavailable, including large videos and other files.
Finder selects the original file; the action does not download the file or launch
its associated application. The user can then use Finder / Quick Look / Open With.

## Locality and permissions

The app must connect to a Bridge on the same Mac. The button is macOS-only.
The UI does not guess locality from the Bridge URL, so a non-loopback address
can also work for a local Bridge.

For each operation the app binds a one-use TCP listener to `127.0.0.1` on an
OS-assigned port and creates a cryptographically random 32-byte token encoded
as 64 hex characters. The new request carries the port and token. The Bridge
connects only to its own `127.0.0.1`, sends no data, and checks that the peer
returns exactly those 64 bytes and closes the connection within 1.5 seconds.
Extra data, invalid tokens, connection errors and timeouts fail closed.
The app closes its listener on the first connection and disposes all sockets
on completion, timeout or preview closure.

This guards against accidental actions on another machine, including ordinary
SSH-forwarded Bridge connections. It is not authentication or a guarantee
against deliberately configured reverse forwarding. Existing authenticated
Bridge access and file permissions remain necessary.

The original temporary-file proof failed for the released sandboxed app:
macOS app-container protection can deny an external process access to its
`Data/tmp`, even under the same user. The new proof avoids that access.
Release builds need `com.apple.security.network.server` for the listener;
Debug/Profile already had it. The listener is bound only to loopback.
See Apple's [app-container protection](https://developer.apple.com/documentation/xcode/protecting-local-app-data-using-containers)
and [server entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.server).

The Bridge then validates the target against its existing lexical and canonical
path allowlist. It invokes `/usr/bin/open` with the separate arguments
`['-R', canonicalPath]` and a five-second timeout. No shell is involved. The proof
is not a replacement for Bridge authentication or its file allowlist; it prevents
accidental actions on a different machine through an otherwise valid connection.

Finder commands are never added to the offline queue or replayed on reconnect.
The app has a ten-second response timeout. A successful reply means the operating
system accepted the reveal command, not that Finder window visibility was observed.

## Protocol and compatibility

New client message:

```text
reveal_file_local { projectPath, filePath, requestId, proofPort, proofToken }
```

Existing response:

```text
reveal_file_result { requestId, errorCode? }
```

`errorCode` is `not_local_mac`, `path_not_allowed`, or `reveal_failed`. An absent
error means success. Responses are correlated by request ID and routed to the
global action stream, not the chat transcript. Old Bridges' `unsupported_message`
response is handled by the Finder UI itself, which asks the user to update Bridge.
The Bridge retains the legacy `reveal_file` temporary-file handler for old clients.
New clients use the new message type so older Bridges explicitly request an update.
No protocol version bump is needed for this optional request/response extension.

## Local Bridge detection

Clients can probe whether the connected Bridge runs on the same machine before
enabling local-only macOS actions (such as external file opening):

```text
check_local_bridge { requestId, proofPort, proofToken }
local_bridge_check_result { requestId, isLocal, platform? }
```

The request uses the same one-use `127.0.0.1` TCP listener and 64-hex-character
token validation as `reveal_file_local`. Bridge runs `verifyFinderSocketProof` and
replies with `isLocal`. `platform` (for example `"darwin"`) is included only
when `isLocal` is `true`.

## Safe external file opening

```text
open_file_local { projectPath, filePath, requestId, proofPort, proofToken }
open_file_result { requestId, errorCode? }
```

`errorCode` is one of:

- `not_local_mac`: Bridge is not running on macOS (`platform !== "darwin"`) or
  the loopback socket proof failed.
- `path_not_allowed`: lexical or canonical (`realpath`) path falls outside the
  Bridge read allowlist (including escaping symlinks).
- `unsafe_file_type`: rejected by the external-open safety checks below.
- `open_failed`: target path resolution failed (such as a missing file) or
  `/usr/bin/open` exited with an error / timed out.

An absent `errorCode` means `/usr/bin/open` accepted the request.

### Executable blocking and security boundaries

After locality verification and lexical + canonical allowlist checks, Bridge
validates the canonical path with `isSafeExternalOpenPath`:

1. Non-absolute paths are rejected.
2. Paths with any segment using a macOS bundle extension (case-insensitive) are
   rejected: `.app`, `.workflow`, `.action`, `.pkg`, `.mpkg`, `.scptd`,
   `.prefpane`, `.qlgenerator`, `.plugin`, `.bundle`, `.kext`, `.saver`,
   `.framework`.
3. Extensionless files, dotfiles without a second extension (such as `.env`),
   and names ending in a trailing dot are rejected.
4. Dangerous executable, script, installer, disk image, shortcut, macro-enabled
   Office, and certificate extensions are rejected (case-insensitive; see
   `BLOCKED_EXTERNAL_OPEN_EXTENSIONS` in `packages/bridge/src/finder-reveal.ts`).
5. Non-regular files (directories, sockets, FIFOs, devices) are rejected.
6. If any POSIX execute bit (`mode & 0o111`) is set, only allowlisted document,
   media, and structured-data extensions (such as `.html`, `.pdf`, images,
   audio/video, `.txt`, `.md`, office formats, `.json`, `.yaml`, `.xml`, `.toml`)
   are allowed; executable source files such as `chmod +x script.py` are rejected.

When validation succeeds, Bridge invokes `/usr/bin/open` with the single
argument `[canonicalPath]` and a 5-second timeout. No shell is used and no
extra flags are passed.

> **Note on HTML files:** Opening an `.html` / `.htm` file launches the user's
> default external browser, which executes embedded JavaScript in that browser
> context. External opening is enabled by default for safe external-facing file
> types on a local macOS Bridge and can be switched to in-app preview or prompt
> mode in app settings.

This check prevents accidental execution of scripts, installers, and bundles,
and prevents accidental actions on a remote machine via ordinary port forwarding.
It is not a substitute for Bridge authentication, filesystem permissions, or
reverse-tunnel threat modeling.

### Protocol compatibility

Both `check_local_bridge` and `open_file_local` are optional request/response
extensions with no protocol version bump. Older Bridges reject them with
`unsupported_message`, which the app handles directly inside the local-open /
preview UI by prompting the user to update Bridge.

## Validation

- Bridge: socket proof, parser, Finder argument handling, allowlist/symlink
  rejection and WebSocket tests: 400 passed; TypeScript check passed.
- Flutter: Finder lifecycle, socket cleanup, timeout, unsupported-message and
  error UI tests: 5 passed. Targeted analysis has no errors or warnings
  (three existing info-level findings).
- Independent protocol/security review: no material findings.
- `node --import tsx scripts/verify-finder-sandbox.mts` compiles the production
  Dart proof into an ad-hoc signed macOS app. It uses the release sandbox and
  network entitlements, omitting the unrelated restricted Keychain entitlement
  and expanding the bundle ID. It checks failure without the server entitlement,
  success with it against the production Bridge verifier, and one-use behavior.
- Full installed app → Bridge → visible Finder selection remains outside this
  automated check. Do not interpret socket verification as a visual Finder test.
