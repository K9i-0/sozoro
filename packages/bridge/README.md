# sozoro-bridge

Bridge server that connects Claude sessions powered by the [Claude Agent SDK](https://code.claude.com/docs/en/agent-sdk), [Codex CLI](https://github.com/openai/codex), [Antigravity CLI](https://antigravity.google/product/antigravity-cli), and [GitHub Copilot CLI](https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/install-copilot-cli) (experimental) to mobile and desktop clients via WebSocket.

This is the self-hosted server component of [Sozoro](https://github.com/K9i-0/sozoro) — a self-hosted, mobile-first ADE (Agentic Development Environment) for Claude, Codex, Antigravity, and GitHub Copilot (experimental).

Website: [sozoro.k9i.app](https://sozoro.k9i.app).

> Sozoro was formerly called CC Pocket, and this package was `@ccpocket/bridge`.
> The old package name still receives every release, and the old
> `ccpocket-bridge` command and `CCPOCKET_*` environment variables keep working.
> Data stays in `~/.ccpocket`, and the background service keeps its name
> (`com.ccpocket.bridge` / `ccpocket-bridge.service`).

## Quick Start

```bash
npx sozoro-bridge@latest
```

A QR code will appear in your terminal. Scan it with the Sozoro mobile app to connect.

Claude sessions use `ANTHROPIC_API_KEY` by default. Subscription authentication
through the Bridge machine's Claude Code login is available only after explicit
opt-in with `BRIDGE_ALLOW_CLAUDE_OAUTH=1`; see
[Claude Subscription Authentication](#claude-subscription-authentication-explicit-opt-in).
Hosts that run Claude Code on Amazon Bedrock or Google Cloud Vertex AI need
neither of those; see [Claude on Amazon Bedrock](#claude-on-amazon-bedrock) and
[Claude on Google Cloud Vertex AI](#claude-on-google-cloud-vertex-ai).

## Installation

```bash
# Recommended: run the latest Bridge directly
npx sozoro-bridge@latest

# Optional: install globally
npm install -g sozoro-bridge
sozoro-bridge

# Show CLI help or version
sozoro-bridge --help
sozoro-bridge --version
```

## Configuration

| Environment Variable | Default | Description |
|---------------------|---------|-------------|
| `BRIDGE_PORT` | `8765` | WebSocket port |
| `BRIDGE_BOTS` | Enabled | Bots stay hidden on each device until you choose Stories or Bottom tabs in Settings → Bot → Bot display. Bot order and worker defaults for permissions, model, reasoning effort, and automatic worker closing apply across devices using this Bridge (covering Claude, Codex, and Antigravity workers). Individual bots can override each worker setting per provider. Set to `0` or `false` to disable bots and their schedules across the Bridge. The Mac setting applies immediately. |
| `BRIDGE_BOT_CALLS` | Disabled | Set to `1` to enable experimental Codex voice calls when bots are enabled. |
| `BRIDGE_IDLE_SESSION_TTL_MINUTES` | Disabled | Automatically stop idle sessions after this many minutes. Only a finite positive number enables this; unset, empty, zero, negative, or invalid values disable it. The 30-idle-session retention cap still applies. |
| `BRIDGE_NOTIFY_GOAL_TURN_COMPLETED` | `false` | Set exactly to `true` to notify intermediate Codex turns while a Goal is active. Goal completion, blockers, limits, approvals and errors remain enabled. Read at session creation; restart Bridge to apply to all sessions. |
| `BRIDGE_SESSION_MESSAGING` | Enabled | Lets running sessions in the same project (and sessions in other projects once mentioned with `@name`) inspect and message each other (`list_sessions` / `send_message` / `read_session` / `reply_later`), and lets non-worker sessions spawn and stop parallel Claude, Codex, or Antigravity workers (`start_worker` / `stop_worker`). Set to `0` to turn it off. Read at startup; applies to sessions started afterwards. |
| `BRIDGE_SESSION_MESSAGING_EXCLUDE_ANTIGRAVITY` | Disabled | Set to `1` to keep Antigravity sessions from getting the session messaging and worker-spawning tools |
| `BRIDGE_MAX_WORKERS` | `20` | Maximum number of worker sessions busy at once, counting those started by bots and by other sessions |
| `SOZORO_WORKERS_FILE` | `~/.ccpocket/workers.json` | Ledger file persisting worker parent/child provenance and shared worker defaults |
| `BRIDGE_HOST` | `0.0.0.0` | Bind address |
| `BRIDGE_API_KEY` | (generated) | API key clients must present. Without it, a key is generated once and stored in `~/.ccpocket/bridge-api-key` (mode `0600`) |
| `BRIDGE_INSECURE_NO_AUTH` | (none) | Set to `1` (or pass `--insecure-no-auth`) to disable API key authentication. Not recommended |
| `BRIDGE_ALLOWED_DIRS` | `$HOME` | Comma-separated list of project directories the Bridge may access; set exactly to `*` to allow any directory |
| `BRIDGE_FILE_DOWNLOAD_ALLOW_ALL_PATHS` | unset (project roots only) | Set to `1` to allow preview, Markdown images, downloads, sharing and same-Mac Finder reveal outside `BRIDGE_ALLOWED_DIRS`. |
| `BRIDGE_DISABLE_TERMINAL` | (none) | Set to `1` to turn off the remote terminal (shells opened from the app on this machine). On by default; a terminal starts in any directory inside `BRIDGE_ALLOWED_DIRS` |
| `BRIDGE_SESSION_SHELL_ENV` | Enabled | Each agent session starts with the environment your login shell (zsh, bash or fish) gives in the project directory, so an upgraded or project-pinned tool is picked up without restarting the Bridge. Bridge settings and agent credentials keep the values the Bridge started with. Set to `0` to give sessions the Bridge's own environment. macOS and Linux only |
| `BRIDGE_WORKTREE_CLONE` | Enabled on macOS | A new worktree copies the unchanged tracked files from your main checkout as APFS clones, which takes no extra disk space. Set to `0` to check every file out instead |
| `BRIDGE_TERMINAL_MAX_SESSIONS` | `8` | Maximum number of terminals open at once |
| `BRIDGE_TERMINAL_IDLE_TTL_MINUTES` | `60` | A terminal no client is attached to is closed after this many minutes |
| `BRIDGE_PUBLIC_WS_URL` | (none) | Public `ws://` / `wss://` URL used for startup deep link and QR code |
| `BRIDGE_CODEX_APP_SERVER_MODE` | `private` | Experimental Codex app-server mode: `private`, `managed`, or `external` |
| `BRIDGE_CODEX_SHARED_APP_SERVER_URL` | `ws://127.0.0.1:8767` in `managed` mode | Experimental shared Codex app-server URL for Codex CLI co-presence |
| `SOZORO_ANTIGRAVITY_API_KEY` | (none) | Gemini API key for Antigravity sessions. Without it they use the Google login from `agy`. See [Antigravity](#antigravity) |
| `SOZORO_COPILOT_BIN` | `copilot` | Executable name or path for the [GitHub Copilot CLI](#github-copilot-experimental). Set it in the Bridge environment |
| `BRIDGE_CODEX_ASSIST_MODEL` | `gpt-5.6-luna` | Codex model used for auto-rename and commit-message assist calls |
| `BRIDGE_CODEX_ASSIST_REASONING_EFFORT` | `none` | Reasoning effort used for Codex assist calls |
| `BRIDGE_DEMO_MODE` | (none) | Demo mode: hide Tailscale IPs and API key from QR code / logs |
| `BRIDGE_RECORDING` | (none) | Enable session recording for debugging (enabled when set) |
| `BRIDGE_ALLOW_CLAUDE_OAUTH` | (none) | Set exactly to `1` to explicitly enable experimental Claude subscription authentication |
| `BRIDGE_PROMPT_HISTORY_FILE` | `$HOME/.ccpocket/prompt-history-v2.json` | Custom prompt history store path |
| `BRIDGE_RECENT_SESSIONS_PROFILE` | (none) | Log recent-session index timing when set to `1` or `true` |
| `BRIDGE_FILE_LIST_MAX_ENTRIES` | `5000` | Maximum file and directory entries returned to a client; non-positive or invalid values use the default |
| `BRIDGE_FILE_LIST_MAX_BYTES` | `524288` | Maximum serialized path bytes returned in a client file list; non-positive or invalid values use the default |
| `BRIDGE_FILE_DOWNLOAD_MAX_SIZE_MB` | `512` | Maximum size in MiB for a file downloaded from Explorer; non-positive or invalid values use the default |
| `BRIDGE_FILE_UPLOAD_MAX_SIZE_MB` | `512` | Maximum size in MiB for one file uploaded from Explorer; non-positive or invalid values use the default |
| `BRIDGE_FILE_UPLOAD_MAX_RESERVED_MB` | `2048` | Maximum total declared bytes reserved by pending Explorer uploads |
| `BRIDGE_FILE_UPLOAD_MAX_CONCURRENT` | `4` | Maximum number of Explorer upload bodies received concurrently |
| `BRIDGE_ATTACHMENTS_MAX_TOTAL_MB` | `5120` | Maximum total size in MiB of the files attached to chats, which are kept for 30 days in `~/.ccpocket/attachments` |
| `BRIDGE_DELTA_BATCH_MS` | `100` | Milliseconds to batch streaming deltas per connected client; set to `0` to disable batching |
| `BRIDGE_DELTA_BATCH_MAX_CHARS` | `4096` | Maximum Unicode characters per batched streaming payload; non-positive or invalid values use the default |
| `DIFF_IMAGE_AUTO_DISPLAY_KB` | `1024` (1 MB) | Auto-display diff images up to this size, in KB |
| `DIFF_IMAGE_MAX_SIZE_MB` | `5` (5 MB) | Maximum diff image size available for on-demand loading, in MB |
| `ANTHROPIC_API_KEY` | (none) | Claude Agent SDK API key; recommended for predictable third-party product usage |
| `ANTHROPIC_AUTH_TOKEN` | (none) | Advanced Claude SDK auth token; prefer `ANTHROPIC_API_KEY` |
| `CLAUDE_CODE_USE_BEDROCK` | (none) | Claude Code setting; when enabled, Claude sessions run on Amazon Bedrock and no Anthropic credential is required |
| `AWS_REGION` / `AWS_PROFILE` | (none) | Bedrock region (required) and optional AWS credential profile read by Claude Code |
| `CLAUDE_CODE_USE_VERTEX` | (none) | Claude Code setting; when enabled, Claude sessions run on Google Cloud Vertex AI and no Anthropic credential is required |
| `OPENAI_API_KEY` | (none) | Codex API key; Codex can also use `~/.codex/auth.json` |
| `HTTPS_PROXY` / `HTTP_PROXY` / `ALL_PROXY` | (none) | Proxy for outgoing fetch requests (`http://`, `https://`, `socks4://`, `socks5://`) |

Lowercase proxy variables (`https_proxy`, `http_proxy`, `all_proxy`) are also
supported. When `BRIDGE_PROMPT_HISTORY_FILE` is not set and `BRIDGE_PORT` is not
`8765`, prompt history is stored in
`$HOME/.ccpocket/prompt-history-v2-<port>.json`.

Push relay uses Firebase Anonymous Auth automatically; no FCM environment
variables are required.

### Config file

Settings can also be saved in `~/.ccpocket/bridge-config.json` (mode `0600`;
`BRIDGE_CONFIG_FILE` overrides the path). The precedence is CLI flag >
environment variable > config file > default, so existing environment-based
setups keep working unchanged. The file is read once at startup.

```json
{
  "version": 1,
  "settings": {
    "port": 8765,
    "host": "0.0.0.0",
    "publicWsUrl": "wss://bridge.example.com",
    "allowedDirs": ["/Users/me/Workspace"],
    "fileDownloadAllowAllPaths": false,
    "insecureNoAuth": false,
    "allowClaudeOAuth": true,
    "codexAppServerMode": "private",
    "codexSharedAppServerUrl": "ws://127.0.0.1:8767",
    "codexAssistModel": "...",
    "codexAssistReasoningEffort": "...",
    "bots": true,
    "sessionMessaging": true,
    "sessionMessagingExcludeAntigravity": false,
    "notifyGoalTurnCompleted": false,
    "disableTerminal": false,
    "antigravityApiKey": "..."
  }
}
```

Every key is optional and maps to the environment variable of the same
meaning (`allowedDirs` is `["*"]` for unrestricted access). Invalid settings
are ignored with a startup warning.

### Local management API

The Sozoro desktop app manages a Bridge on the same machine through
`/admin/*` (status, settings, restart, API key replacement, recent logs).
These endpoints do not accept the API key: like `/pairing`, they require a
loopback connection and the per-start pairing secret in
`~/.ccpocket/pairing-secret-<port>`, which only the Bridge's OS user can read.
A paired phone therefore cannot change what the Bridge may access.

`GET /tools` (API key required) reports the tools Sozoro relies on (Node.js,
Git, Claude Code, Codex, Antigravity, GitHub Copilot, GitHub CLI, Tailscale) with their
install state and install commands. GitHub Copilot is optional until its CLI is
installed, and then counts as an agent.

## Claude Subscription Authentication (Explicit Opt-In)

Anthropic's [Legal and compliance](https://code.claude.com/docs/en/legal-and-compliance)
page says its Commercial Terms do not prevent a platform from hosting the
unmodified Claude Code binary when each end user signs in with their own
subscription or other credentials, subject to the conditions listed there.
Sozoro similarly runs Anthropic's official Agent SDK on the user's Bridge
machine and delegates credential loading to the host's Claude Code environment.
Sozoro does not copy, store, or refresh Claude OAuth credentials itself.

Running Claude Code on a user's computer and controlling it remotely is also a
common pattern among tools such as [OpenClaw](https://github.com/openclaw/openclaw/blob/main/docs/concepts/oauth.md),
[Happy](https://github.com/slopus/happy), and
[Termopus](https://github.com/Termopus/termopus), although their exact
implementations differ from Sozoro.

However, Anthropic's [Agent SDK overview](https://code.claude.com/docs/en/agent-sdk)
also says that, unless previously approved, third-party products should use API
keys rather than offer Claude.ai login or subscription rate limits. The scope of
these two statements is not clear for Sozoro's architecture, so subscription
authentication may be restricted or stop working in the future.

To avoid that uncertainty, use `ANTHROPIC_API_KEY`. If you understand the risk
and want to use the Bridge machine's Claude Code subscription login, enable it
explicitly and restart Bridge:

```bash
BRIDGE_ALLOW_CLAUDE_OAUTH=1 npx sozoro-bridge@latest
```

Only the exact value `1` enables this behavior. Service setup preserves the
setting when it is present in the setup environment.

```bash
# Example: custom port with API key
BRIDGE_PORT=9000 BRIDGE_API_KEY=my-secret npx sozoro-bridge@latest

# Example: allow projects outside $HOME
BRIDGE_ALLOWED_DIRS="$HOME,/scratch/$USER" npx sozoro-bridge@latest

# Example: expose Bridge through a reverse proxy / ngrok
BRIDGE_PUBLIC_WS_URL=wss://example.ngrok-free.app npx sozoro-bridge@latest

# Example: same setting via CLI flag
sozoro-bridge --public-ws-url wss://example.ngrok-free.app

# Example: use an assist model provided by a custom Codex gateway
BRIDGE_CODEX_ASSIST_MODEL=gpt-oss:20b-cloud \
BRIDGE_CODEX_ASSIST_REASONING_EFFORT=none \
npx sozoro-bridge@latest
```

When `BRIDGE_PUBLIC_WS_URL` is set, the startup deep link and terminal QR code
use that public URL instead of the LAN address. This is useful when the Bridge
is reachable through a reverse proxy, tunnel, or public domain.

Without it, the printed QR code is LAN-oriented by default and typically encodes
something like `ws://192.168.x.x:8765`.

## Claude on Amazon Bedrock

Claude Code and the Claude Agent SDK can run against
[Amazon Bedrock](https://code.claude.com/docs/en/amazon-bedrock) instead of the
first-party Anthropic API. Bedrock requests are signed with AWS credentials, so
the Bridge requires neither `ANTHROPIC_API_KEY` nor the subscription opt-in:

```bash
CLAUDE_CODE_USE_BEDROCK=1 \
AWS_REGION=us-west-2 \
npx sozoro-bridge@latest

# AWS_PROFILE optionally selects a specific credential profile. AWS_REGION is
# still required because Claude Code does not read it from the AWS profile:
CLAUDE_CODE_USE_BEDROCK=1 AWS_REGION=us-west-2 AWS_PROFILE=my-profile \
  npx sozoro-bridge@latest
```

AWS credentials remain on the Bridge host and are resolved through the normal
AWS credential provider chain — environment credentials, `AWS_PROFILE`,
`~/.aws/credentials`, `~/.aws/config`, IAM roles, SSO, and EC2/ECS credentials.
Sozoro has no AWS credential store of its own. The Bridge parses the Claude
settings file to detect the Bedrock flag and region, but does not access or
persist credential fields, log credential values, or send AWS configuration to
the mobile app. Claude Code resolves credentials on the Bridge host.

The Bridge also recognizes Bedrock when Claude Code's `/setup-bedrock` wizard
wrote `CLAUDE_CODE_USE_BEDROCK` into the `env` block of the Claude Code user
settings file (`~/.claude/settings.json`, or `$CLAUDE_CONFIG_DIR/settings.json`).
Only the Bedrock flag and `AWS_REGION` are accessed from the parsed settings.

Bedrock normally authenticates without Claude OAuth. If Claude Code reports an
OAuth authentication source despite the Bedrock flag, the Bridge still requires
`BRIDGE_ALLOW_CLAUDE_OAUTH=1` and rejects the session without that explicit
opt-in.

Model IDs, region resolution, and IAM permissions follow the Claude Code
documentation. Sozoro adds no Bedrock-specific configuration of its own.

Verify the result with the doctor command:

```bash
npx sozoro-bridge@latest doctor
```

The Claude Code CLI line then reads
`Amazon Bedrock configured; AWS credentials not verified`. Doctor reports the
configuration only — it does not call AWS, so it never claims that credentials
work. If `AWS_REGION` is missing, doctor warns instead of reporting Bedrock as
configured.

### Amazon Bedrock with the background service

`sozoro-bridge setup` persists only the `BRIDGE_*` settings listed below, so
make the Bedrock configuration reachable from the service environment:

- macOS launchd: the generated plist starts the Bridge through a login shell
  (`zsh -li`), so `export CLAUDE_CODE_USE_BEDROCK=1` and any `AWS_*` variables in
  `~/.zprofile` / `~/.zshrc` are inherited.
- Linux systemd: the generated unit starts the Bridge through a login shell
  (`bash -lc`), so exports in `~/.profile` / `~/.bash_profile` are inherited.
  `Environment=` lines added to
  `~/.config/systemd/user/ccpocket-bridge.service` also work, but re-running
  setup rewrites that file.
- Either platform: keeping the configuration in the Claude Code user settings
  `env` block works too, and survives re-running setup.

## Claude on Google Cloud Vertex AI

Claude Code can also run against
[Google Cloud Vertex AI](https://code.claude.com/docs/en/google-vertex-ai).
Requests are signed with Google Cloud credentials on the Bridge host, so the
Bridge requires neither `ANTHROPIC_API_KEY` nor the subscription opt-in when
`CLAUDE_CODE_USE_VERTEX` is enabled:

```bash
CLAUDE_CODE_USE_VERTEX=1 \
CLOUD_ML_REGION=global \
ANTHROPIC_VERTEX_PROJECT_ID=my-project \
npx sozoro-bridge@latest
```

The flag is read from the Bridge environment or from the `env` block of the
Claude Code user settings file, the same way as the Bedrock flag. The project,
region, and credentials follow the Claude Code documentation: the Bridge does
not read, validate, or forward them. As with Bedrock, an OAuth authentication
source reported by Claude Code still requires `BRIDGE_ALLOW_CLAUDE_OAUTH=1`,
and the notes above on the background service apply to the Vertex variables
too.

Doctor reports `Google Vertex AI configured; Google Cloud credentials not
verified`. It checks the flag only and does not call Google Cloud.

## Persistent service setup

Register the Bridge as a user-level background service:

```bash
npx sozoro-bridge@1 setup
```

Setup supports macOS launchd and Linux systemd. It persists the Bridge settings
that affect startup:

- `BRIDGE_PORT` / `--port`
- `BRIDGE_HOST` / `--host`
- `BRIDGE_API_KEY` / `--api-key`
- `BRIDGE_INSECURE_NO_AUTH` / `--insecure-no-auth`
- `BRIDGE_ALLOWED_DIRS`
- `BRIDGE_FILE_DOWNLOAD_ALLOW_ALL_PATHS`
- `BRIDGE_PUBLIC_WS_URL` / `--public-ws-url`
- `BRIDGE_ALLOW_CLAUDE_OAUTH`
- `BRIDGE_CODEX_APP_SERVER_MODE` / `--codex-app-server-mode`
- `BRIDGE_CODEX_SHARED_APP_SERVER_URL` / `--codex-shared-app-server-url`
- `BRIDGE_CODEX_ASSIST_MODEL`
- `BRIDGE_CODEX_ASSIST_REASONING_EFFORT`

Example:

```bash
BRIDGE_ALLOWED_DIRS="$HOME,/scratch/$USER" \
BRIDGE_API_KEY=my-secret \
npx sozoro-bridge@1 setup
```

To persist the explicit subscription-authentication opt-in:

```bash
BRIDGE_ALLOW_CLAUDE_OAUTH=1 npx sozoro-bridge@1 setup
```

Custom gateway users can persist assist overrides in the same way:

```bash
BRIDGE_CODEX_ASSIST_MODEL=gpt-oss:20b-cloud \
BRIDGE_CODEX_ASSIST_REASONING_EFFORT=none \
npx sozoro-bridge@1 setup
```

### Showing the pairing QR code again

A background service writes its startup output to a log file. To pair another
device, print the QR code of the Bridge running on this machine:

```bash
npx sozoro-bridge@1 qr            # default port 8765
npx sozoro-bridge@1 qr --port 9000
```

Scan it with the scanner inside the Sozoro app; nothing else is needed. The QR
code works for one device and for 10 minutes. It does not contain the API key,
and the key is sent to the phone encrypted.

For the camera app, or to open a link on another device, use `qr --link`. It
contains only the address. Sozoro then shows a 6-digit code; type it on the
machine that runs the Bridge:

```bash
npx sozoro-bridge@1 qr --link
npx sozoro-bridge@1 approve
```

Older Sozoro versions cannot read the one-time QR code. Use `qr --link` and
enter the API key, which `qr --show-api-key` prints. Keep that output private.

Run these commands as the same OS user as the Bridge: it reads the local-only
`/pairing` endpoint with a per-start secret stored in
`~/.ccpocket/pairing-secret-<port>` (mode `0600`). The endpoint also rejects
non-loopback requests and browser requests (`Origin` header), so other
machines, other local users and web pages cannot read the key.

### Security

The Bridge always requires an API key unless you pass `--insecure-no-auth`.
If you do not set `BRIDGE_API_KEY`, the first start generates a key and stores
it in `~/.ccpocket/bridge-api-key`; later starts reuse it. Pair devices with
the QR code shown when the Bridge starts in a terminal, or with
`npx sozoro-bridge@1 qr` for a background service. Desktop apps connect to the
address and show a code for `npx sozoro-bridge@1 approve`. To rotate the key, delete the file and
restart the Bridge, then pair your devices again.

Every HTTP endpoint requires the key (`Authorization: Bearer <key>`), including `/usage`,
`/doctor`, `/tools` and the gallery list, upload and delete. The exceptions are
`/health`, `/version`, the pairing endpoints and the URLs of individual images, media files and upload
slots, which carry an unguessable ID.

Plain `ws://` is not encrypted. Current apps prove that they know the API key
instead of sending it, but prompts, code and tool output stay readable, and
someone who can alter the traffic can take over the connection. On untrusted
networks such as café Wi-Fi use Tailscale or `wss://`. If you set
`BRIDGE_API_KEY` yourself, make it long and random. Details:
[secure pairing](https://github.com/K9i-0/sozoro/blob/main/docs/design/secure-pairing.md).

On Linux, setup gives standalone Codex installs priority by including
`$HOME/.local/bin` before npm-managed Node paths in the service `PATH`.

### Worktree hooks

A project can list shell commands in a `.gtrconfig` file at its root. The
Bridge runs `postCreate` commands in each new worktree of the project and
`preRemove` commands before it removes one. `[copy]` rules copy files from
the project directory into a new worktree before `postCreate` runs, and so
do the patterns in `.worktreeinclude` for git-ignored files:

```ini
[copy]
include = config/local.json

[hooks]
postCreate = npm ci
preRemove = docker compose down
```

These files come with the repository, so the Bridge runs the commands only
after you have approved them on the Bridge machine:

```bash
npx sozoro-bridge@1 trust-hooks /path/to/project
npx sozoro-bridge@1 trust-hooks /path/to/project --revoke
```

The command prints every hook command, copy rule and `.worktreeinclude`
pattern and asks before it records the approval (`--yes` answers for you
when there is no terminal). Run it as the same OS user as the Bridge. No
restart is needed. The approval covers that project directory, however its
path is typed, and the hooks, copy rules and patterns as shown; after any
change to one of them you approve again. It does not cover the contents of
the files that are copied or that the commands run. Copy rules and
`.worktreeinclude` are applied whether or not the hooks are approved; only
the hooks wait for approval. Neither writes outside the new worktree: a
file whose place there is reached through a symlink that leads elsewhere is
not copied, and the session's chat says so.

Approvals are stored in `~/.ccpocket/worktree-hook-trust.json`. The Bridge
relies on that file only as `trust-hooks` leaves it: a regular file with
mode `0600` that belongs to the Bridge's user, in a directory that user owns
and nobody else can write (on Windows only the kind of file is checked).

Creating or removing a worktree from a paired app, an agent, a bot or a
resumed session never approves hooks. To keep an agent's file edits away
from the approvals, `~/.ccpocket` cannot be the project, an additional
directory or the worktree of a session, and `start_worker` refuses a
directory that contains it, such as your home directory. A session that you
start in your home directory yourself can still edit everything in it, and
so can an agent you run without permission checks. The paired app is your
own client: it can upload a file into `~/.ccpocket` or use its terminal.

Until the hooks are approved, a new worktree is still created but its
`postCreate` commands are skipped, and the session's chat shows which
commands were skipped and the command to approve them. A worktree of a
project with unapproved `preRemove` commands is not removed through the
Bridge, and the reply says why. Every hook that runs is written to the Bridge
log; `postCreate` hooks are also listed in the session's chat.

### Claude project settings

A project's own Claude configuration can run commands on the Bridge machine
as soon as a session starts: hooks in `.claude/settings.json` and
`.claude/settings.local.json`, and MCP servers in `.mcp.json`. The Bridge
therefore loads it only for directories you trust. In any other directory a
Claude session uses your user-level settings (`~/.claude`) and shows a notice
that names what was left out, including the project's `CLAUDE.md`.

A directory is trusted when you accepted Claude Code's own trust prompt for
it (run `claude` there once), or when you approve it. The app shows what the
project would run and asks before the first session starts: trust it, or start
restricted with your user-level settings. You can also approve it on the
Bridge machine:

```bash
npx sozoro-bridge@1 trust-claude-project ~/Workspace/my-app
npx sozoro-bridge@1 trust-claude-project ~/Workspace/my-app --revoke
npx sozoro-bridge@1 trust-claude-project --list
```

When its hooks, MCP servers or other settings change, you are asked again. The
content of the scripts they start is not compared.

Review the project's `.claude/` folder and `.mcp.json` first. Approvals are
stored in `~/.ccpocket/claude-project-trust.json`, apply to that exact
directory and to the worktrees the Bridge creates for it, and take effect for
sessions started afterwards. See
[docs/claude-project-trust.md](https://github.com/K9i-0/sozoro/blob/main/docs/claude-project-trust.md).

## Experimental: Join a Sozoro Codex Session from Codex CLI

By default, each Codex session uses a private app-server. To let Codex CLI join
the same live thread that Sozoro started, run the Bridge with shared
app-server mode:

```bash
BRIDGE_CODEX_APP_SERVER_MODE=managed \
BRIDGE_CODEX_SHARED_APP_SERVER_URL=ws://127.0.0.1:8767 \
npx sozoro-bridge@latest
```

Then start or resume a Codex session from Sozoro. When the session is ready,
the session screen can copy a session-specific command like:

```bash
CODEX_REMOTE_TOKEN="$(cat '/Users/me/.ccpocket/codex-app-server-token-8767')" codex resume <thread-id> --remote ws://127.0.0.1:8767 --remote-auth-token-env CODEX_REMOTE_TOKEN
```

Run that command in a terminal on the same machine as the Bridge, as the same
user. The `127.0.0.1` address is for the Mac/Linux machine running the Bridge
and Codex CLI, not for the phone.

The app-server listens on a loopback port, which every user of the machine can
reach, and it can run commands. In `managed` mode the Bridge therefore starts
it with a token (this needs Codex CLI 0.121.0 or later). A new token is created
each time the app-server is started and stored in
`~/.ccpocket/codex-app-server-token-<port>` (mode `0600`); the copied command
reads it from there. If something else already listens on the port, Codex
sessions fail to start instead of connecting to it.

Modes:

- `private`: default behavior. No Codex CLI co-presence.
- `managed`: Bridge starts one local WebSocket Codex app-server, protected by
  a token, and shares it with Codex CLI.
- `external`: Bridge connects to an already-running app-server. In this mode,
  `BRIDGE_CODEX_SHARED_APP_SERVER_URL` is required. The Bridge sends no token,
  so that app-server has to accept connections without one, from any user of
  the machine.

This is experimental and currently targets Codex CLI co-presence only. Codex App
compatibility is not guaranteed and may use a different integration model in the
future.

## Antigravity

The Bridge can run [Google Antigravity](https://antigravity.google/) sessions through
the Antigravity CLI's Agent Client Protocol server (`agy acp`).

**Setup**

1. Install the Antigravity CLI on the Bridge machine so that `agy` is on the `PATH`
   the Bridge runs with.
2. Sign in once by running `agy` in a terminal.
3. Restart the Bridge. `npx sozoro-bridge@latest doctor` lists
   `Antigravity CLI` when it is found, and the app shows an Antigravity tab in the
   new session sheet.

**Authentication**

- By default the Bridge uses the Google login stored by `agy` and never changes it.
- **Using that login from Sozoro is the permitted kind of use.** Google's
  Antigravity team has said that any interactive ACP client, including non-editor
  ones, "may launch the unmodified agy acp binary when a human user is directly
  driving the session"
  ([antigravity-cli#1493](https://github.com/google-antigravity/antigravity-cli/issues/1493)).
  That is how Sozoro works: the Bridge starts the unmodified `agy acp`, and every
  prompt is one you typed or tapped in the app.
- What the same answer rules out for a Google login, and what the
  [Antigravity terms](https://antigravity.google/terms/) are aimed at, is different:
  another agent, an autonomous loop or a background queue writing the prompts;
  taking the login out of `agy` to use its quota from another harness; overriding
  Antigravity's system instructions; rotating accounts. Sozoro does none of these,
  and you should not build them on top of it. For automation, use an API key (below).
- To stay inside that line the Bridge never sends prompts of its own to Antigravity:
  session titles come from Antigravity itself, and auto-rename is off for these
  sessions. The only messages it sends for you are the ones a tap stands for:
  approving a plan (`Approved. Proceed with the implementation plan.`), or the
  feedback or reason you typed when rejecting one. They appear in the conversation
  as your message.
- The statement above is the Antigravity team's answer on GitHub rather than text in
  the terms themselves, so check the linked sources if your situation differs.
- To use a Gemini API key instead, set `SOZORO_ANTIGRAVITY_API_KEY` in the Bridge
  environment (the background service setup keeps it). The Bridge then runs `agy`
  with a separate profile, so your everyday `agy` login is untouched. Usage is billed
  to the key, the model list is Gemini only, and conversations started with the key
  are separate from those started with the Google login.

**Capabilities & limits**

- Supports model and thinking-level selection, plan approvals, forking idle sessions (`agy` 1.5.23+), PDF/audio/video attachments (`agy` 1.5.27+), and promoting Bridge-recorded approvals into shared `~/.gemini/config/config.json` permission rules.
- No rewind, message editing, or sandbox toggle (not exposed by `agy`).
- Plan usage (5-hour / weekly) is read with `agy -p /usage`, a report the CLI answers
  itself without calling a model. The Bridge runs it only when a client asks for
  usage (at most every 15 minutes, or once a minute on a manual refresh), and never
  with an API key. There is no cost figure: Antigravity reports none.
- Antigravity itself only offers "allow once" and "deny". "Always allow" is kept by
  the Bridge for the session: it covers the same command again, or later file edits
  in the session's working directories. Edits outside them, under `.git`, or in
  `~/.ccpocket` and `~/.gemini` are asked each time. The Bypass mode has the Bridge
  allow every request for you.
- Auto mode is listed only for accounts that have it (Google login; not API keys).
- Antigravity conversations appear on the first page of the recent list and under the
  Antigravity filter. Title searches and a project path apply to them; other filters
  do not.
- Not verified on Windows.

## GitHub Copilot (Experimental)

The Bridge runs GitHub Copilot CLI through the Agent Client Protocol
(`copilot --acp`).

**Setup**

1. Install the [GitHub Copilot CLI](https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/install-copilot-cli) on the Bridge machine.
   Put `copilot` on the Bridge's `PATH` or set `SOZORO_COPILOT_BIN` to its path.
   The Bridge checks for `--acp` in `copilot --help` to distinguish it from AWS Copilot.
2. Run `copilot login` on that machine.
3. Restart the Bridge. `npx sozoro-bridge@latest doctor` lists
   `GitHub Copilot CLI` when it is found.
4. In the app, turn on GitHub Copilot under Settings > Agents > Enabled agents.
   It is off by default and appears there only when the Bridge detects the CLI.

**Authentication**

- Sessions use the Copilot plan of the account the Bridge sees. Projects cannot
  override the Bridge's `COPILOT_*`, `GH_TOKEN`, `GITHUB_TOKEN`, or `GH_HOST`
  values. The Bridge strips `COPILOT_ALLOW_ALL` to preserve approval prompts.
- Handoff notes and generated commit messages use the plan when requested.
  Copilot bots also use it for scheduled reports and summaries of worker replies.

**Capabilities & limits**

- Start and resume sessions, stream replies, answer questions, approve tools,
  and choose a model, reasoning effort, and permission mode.
- Images are sent in the message, other files by path. Resuming shows the last 100 history entries
  without images you sent.
- Autopilot, `acceptEdits`, rewind, fork, and sandbox settings are unavailable.
  Session costs and rate limits are not shown.

See [GitHub Copilot over ACP](https://github.com/K9i-0/sozoro/blob/main/docs/copilot-acp-integration.md)
for details.

## Requirements

- Node.js v22.19.0+
- At least one of [Claude Code CLI](https://docs.anthropic.com/en/docs/claude-code), [Codex CLI](https://github.com/openai/codex), [Antigravity CLI](https://antigravity.google/product/antigravity-cli), or [GitHub Copilot CLI](https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/install-copilot-cli) (experimental)

Current Codex CLI docs recommend the standalone installer for macOS/Linux:

```bash
curl -fsSL https://chatgpt.com/codex/install.sh | sh
```

## Health Check

Run the built-in doctor command to verify your environment:

```bash
npx sozoro-bridge@latest doctor
```

It checks Node.js, Git, CLI providers, macOS permissions (Screen Recording, Keychain), macOS sleep settings, network connectivity, and more.

## Architecture

```
Mobile App ←WebSocket→ Bridge Server ←stdio→ Claude Code CLI
```

The bridge server spawns and manages Claude Code CLI processes, translating WebSocket messages to/from the CLI's stdio interface. It supports multiple concurrent sessions.

## License

This package is MIT licensed as part of Sozoro. See [LICENSE](./LICENSE) and
the repository root [LICENSE](../../LICENSE).

### Sharing files by absolute path

Sharing accepts project-relative and absolute file paths. By default, the path
and its symlink target must stay inside `BRIDGE_ALLOWED_DIRS`. The existing
`fileDownloadAllowAllPaths` switch also controls previews, Markdown images and
same-Mac Finder reveal. The Bridge ignores the retired `BRIDGE_READONLY_DIRS`
and `readOnlyDirs` settings. Temporary and Antigravity folders have no special
access.

To allow viewing and sharing files outside project roots:

```bash
BRIDGE_FILE_DOWNLOAD_ALLOW_ALL_PATHS=1 npx sozoro-bridge@latest
```

Connected clients can request regular files readable by the Bridge directly,
even if an agent never shared them. Private bot storage remains excluded.
Downloads still require an allowed project. Authentication, size limits,
capability URLs, project access and write permissions remain unchanged.
Set the variable when running `setup` to persist it in launchd/systemd, or update
the service environment and restart the Bridge. No mobile app update is needed.
