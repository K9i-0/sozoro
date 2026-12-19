# File Index Sync (`file_index_sync_v1`)

Revisioned, delta-synced full file index protocol for `@` file mentions on large repositories.

## Problem

The legacy `list_files` / `file_list` response serves both file explorer metadata and `@` mentions within tight caps (`DEFAULT_FILE_LIST_MAX_ENTRIES = 5000`, `DEFAULT_FILE_LIST_MAX_BYTES = 512 KiB`). On large repositories (for example `mmu` with 35,936 files), entries past the 5,000-entry cutoff—such as `characters/Sobaya.jpg` at index 5,798—are silently truncated and cannot be matched by `@` mentions.

Previously, `listProjectFilesAndDirectoriesForClient` also spawned `git ls-files --ignored` in parallel even when the visible file listing had already reached `maxEntries` or `maxBytes`, wasting work on large repos whose ignored trees can never fit in the response.

## Protocol

Bridges advertising `"file_index_sync_v1"` in `session_list.protocolCapabilities` handle `sync_file_index` and respond with `file_index_sync`.

### Request: `sync_file_index`

```ts
{
  type: "sync_file_index";
  projectPath: string;     // required, non-empty trimmed string
  requestId?: string;      // optional, non-empty trimmed string (<= GALLERY_MAX_REQUEST_ID_LENGTH)
  knownRevision?: string;  // optional, non-empty trimmed string
}
```

Unknown keys are rejected by `parseClientMessage`.

### Response: `file_index_sync`

```ts
{
  type: "file_index_sync";
  projectPath?: string;
  requestId?: string;
  mode: "full" | "delta" | "unchanged";
  revision?: string;       // 24-hex-char SHA-256 prefix
  files?: string[];        // present when mode === "full"
  added?: string[];        // present when mode === "delta"
  removed?: string[];      // present when mode === "delta"
  totalFiles?: number;     // omitted when truncated === true
  truncated?: boolean;
  error?: string;
}
```

### Revision & Ordering

- Paths are normalized to POSIX relative paths (leading `/` stripped; trailing `/` preserved for submodules/gitlinks).
- Entries are deduplicated and sorted by UTF-16 code-unit order (`a < b ? -1 : a > b ? 1 : 0`), not `localeCompare`, so Bridge and Dart (`String.compareTo`) agree deterministically across locales and OSes.
- `revision` is the first 24 hex characters of SHA-256 over `(truncated ? "1\n" : "0\n")` followed by each sorted path separated by `"\0"`.

### Sync Modes

Given the canonical snapshot for `realpath(projectPath)`:

1. `unchanged`: returned when `knownRevision === current.revision`.
2. `delta`: returned when `knownRevision` exists in the project's recent history ring and both hold:
   - `added.length + removed.length <= deltaMaxChanges` (default `2000`)
   - `(added.length + removed.length) * 2 < current.files.length`
   Diffs are computed with an O(N + M) two-pointer pass over the code-unit-sorted arrays.
3. `full`: returned otherwise (no `knownRevision`, evicted/unknown revision, or large change where sending the full list is cheaper or clearer).

### Errors & Access Control

- `handleSyncFileIndex` validates `msg.projectPath` with `isPathAllowed` and the resolved `realpath` with `isCanonicalPathAllowed`.
- On disallowed paths or listing failures, Bridge responds with `mode: "full"`, `files: []`, and `error`.

## File Discovery

- **Git repositories**: streams `git ls-files -z --cached --others --exclude-standard --stage` via `listGitFilesForClient` (respecting `maxEntries` and `maxBytes`, preserving submodule trailing `/`, deduplicating unmerged conflict stages).
- **Non-Git directories**: falls back to `collectFileSystemFiles` with `maxDepth: 12`, `maxFiles: maxEntries + 1`, and `DEFAULT_FILESYSTEM_FILE_LIST_EXCLUDED_DIRS`.
- A final normalization, deduplication, code-unit sort, and `maxEntries` / `maxBytes` pass ensures the response strictly stays within both limits. Whenever either limit or traversal depth cuts off entries, `truncated` is `true` and `totalFiles` is omitted.

## Bridge Caching

`ProjectFileIndexStore` caches snapshots per canonical `realpath(projectPath)`:

- `ttlMs`: `1500` (avoids redundant `git ls-files` bursts)
- `inFlight`: coalesces concurrent rescans for the same project
- `maxHistoryPerProject`: `5` recent revisions retained for delta sync
- `maxCachedProjects`: `16` (LRU eviction)
- `deltaMaxChanges`: `2000`

## Limits & Transport

| Setting | Env Variable | Default |
| --- | --- | --- |
| `fileIndexMaxEntries` | `BRIDGE_FILE_INDEX_MAX_ENTRIES` | `100_000` |
| `fileIndexMaxBytes` | `BRIDGE_FILE_INDEX_MAX_BYTES` | `16 MiB` (`16 * 1024 * 1024`) |

Byte limits count uncompressed JSON-serialized entry bytes (`JSON.stringify(path)` plus separating commas), matching `list_files`. Payloads are sent over the existing WebSocket `perMessageDeflate` configuration (`serverNoContextTakeover: true`, `clientNoContextTakeover: true`, `threshold: 1024`, deflate level `3`), which compresses path lists heavily on the wire because sibling directory prefixes repeat.

## Client Architecture

Clients pair `file_index_sync_v1` with:

- **SQLite gzip BLOB cache**: stores each project's sorted path list compressed on disk keyed by project and `revision`, allowing cold starts and reconnects to send `knownRevision` and apply `delta` or `unchanged` responses without re-downloading the full index.
- **Frecency ranking**: boosts recently and frequently mentioned files for a project ahead of purely alphabetical/fuzzy ties.
- **Worker-isolate fuzzy matcher**: filters and scores large indexes (35k–100k+ entries) off the UI isolate so `@` autocomplete stays responsive.

## Backward Compatibility

- **New App + Old Bridge** (no `"file_index_sync_v1"` capability): the app skips `sync_file_index` and falls back to legacy `list_files` / `file_list`.
- **Old App + New Bridge**: old apps ignore the unknown `"file_index_sync_v1"` capability string and continue sending `list_files`.
- **Legacy `list_files` optimization**: `listProjectFilesAndDirectoriesForClient` now runs `listGitFilesForClient` first and skips `listGitIgnoredFilesForClient` when `visible.truncated` is `true` or `visible.files.length >= maxEntries`.
