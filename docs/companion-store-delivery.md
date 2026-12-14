# T2QR / Bookmark Safe delivery

The Sozoro repository holds the App Store Connect and Google Play credentials.
T2QR and Bookmark Safe build unsigned iOS archives and locally signed Android
bundles. All three iOS apps use the same Apple Distribution identity on GitHub
Actions. No private-repository token or signing key is copied between repositories.

1. Run the app's `scripts/store-review/dispatch.py inspect --platform both`.
   Inspection includes all iOS builds/upload attempts and Android uploaded codes
   and tracks, as well as the published version. Choose a larger build number.
2. Run the app's release skill: update notes/version, test, commit, build and
   verify the archive or signed AAB, push main and the release tag, and confirm Test CI.
3. Run `scripts/store-review/apps/pack-delivery.py <app-root> --platform ios
   --output /tmp/delivery.zip` from the hub. The app's submit dry-run verifies
   clean main, remote tag/version and successful candidate CI; it does not submit.
   Android uses `--platform android`. For iOS use `flutter build ipa --release
   --no-codesign` with the app’s usual flavor flags and verify both bundle IDs
   and versions. The packer always takes `build/ios/archive/Runner.xcarchive`
   for iOS. The old `--unsigned-archive` flag remains accepted.
4. Create a **draft** GitHub release in `K9i-0/sozoro` with the tag name
   `companion-staging/<app>/<version>+<build>/<candidate-sha-first-12>/<platform>`
   and upload `delivery.zip`. Keep it draft; never publish this transport release.
   Only the unsigned iOS archive or signed Android bundle, final Duo screenshots and a manifest are transferred.
5. Dispatch `companion-store-delivery.yml` with app, platform, operation `upload`,
   version, build_number, candidate_sha, expected_ref_sha (hub main SHA),
   payload_release_id and payload_sha256. The hub validates the draft identity,
   archive SHA-256, exact file allowlist, per-file hashes and app identity before
   exposing store credentials to the upload step. Payload files are never executed.
6. Verify the run's inputs, workflow SHA, completion and summary. iOS uploads the
   exact IPA and checks processing; it creates the exact App Store version if
   absent, then adds six images to `APP_IPHONE_DUO` for each of en-US and ja.
   The order is cover 01–03 then inner 01–03. Filename, MD5, order and `COMPLETE`
   state are reread from Apple. Other display sets are unchanged. Android uploads
   only to internal as a draft and rereads the version code and draft state.
7. Submit using the application's existing `dispatch.py submit` after delivery
   success. T2QR iOS remains manual release; Bookmark Safe remains after approval.
   Production promotion/review is deliberately separate from delivery.

## Failure and compatibility

- Both workflows share per-app concurrency so inspect/delivery/submission do not
  overlap. A separate app can proceed independently.
- An existing build number stops upload; never assume an existing binary matches
  local bytes. If IPA upload succeeded but screenshots failed, verify the prior
  upload result and retry the same pinned payload with operation `screenshots`.
- Existing Duo images must be an exact ordered prefix of the requested images.
  Different content stops the run; no automatic deletion or replacement occurs.
- `asc` is pinned to 6.3.0 for companion operations because 4.9.2 lacks Duo.
  API uses a single `APP_IPHONE_DUO` set containing both cover and inner images.
- Google API cannot establish actual review/publication state or Managed
  publishing. Inspection continues to label those fields unknown. Internal
  delivery and production submission use `ERROR_IF_IN_REVIEW`.
- The hub cannot read the private app repositories. The local packer establishes
  candidate provenance; the hash-pinned manifest carries it across that boundary.
- Draft payload releases remain private transport records and are not app release
  announcements. Remove them only after completion when no retry needs them.

## Shared iOS signing

`ios-release.yml` and `companion-store-delivery.yml` use
`scripts/store-review/apps/ios_signing.py`. The existing App Store Connect
team key labelled **Codemagic CI** authenticates GitHub Actions. The name
predates the current workflow. Codemagic CLI Tools runs on the GitHub runner.
The API key and the Apple Distribution private key serve different purposes.
Keep both in the hub’s secrets. Neither needs to be copied to a developer Mac.

Check all targets without uploading a build or changing Apple resources.

```sh
gh workflow run inspect-store-state.yml --repo K9i-0/sozoro --ref main -f platform=ios-signing
```

The check selects the newest matching Apple Distribution identity, confirms
the exact team, bundle IDs and capabilities, and signs and verifies five
temporary binaries. Nothing from the signing job is published. Each profile
must contain only the shared certificate. Regular releases can continue using
an older, still-valid identity while replacement profiles are being prepared.
The final IPA must embed the selected profiles and use the matching signer.
Old signed IPA payloads may only resume screenshots for an existing build.

| Target | App ID |
| --- | --- |
| Sozoro | `com.k9i.ccpocket` |
| T2QR | `com.kotahayashi.t2qr` |
| T2QR Share | `com.kotahayashi.t2qr.Share-Extension` |
| Bookmark Safe | `com.k9i.b72` |
| Bookmark Safe Share | `com.k9i.b72.MyShareExtension` |

Keep existing app IDs and capabilities. Release jobs only read signing resources
and never create or revoke certificates. A failed signing check must be resolved
before retiring an old identity. Retain any identity still used by unsubmitted
builds until they are no longer needed. Development, Apple-managed and Developer
ID identities have separate lifecycles.

### Annual renewal

Start about 30 days before the shared expiry printed by `ios-signing`.
The initial set expires on 2027-02-14 at 13:43 JST. Plan its replacement in
mid-January 2027. All three apps and the two extensions move together.

1. On a trusted Mac with a current GitHub CLI, run the command below once
   from the hub. Choose a fresh output filename. This manual operation asks
   the existing GitHub key to sign a certificate signing request (CSR). The
   runner returns only an encrypted request, retained for one day. The
   temporary decryption key stays on this Mac and is discarded on exit.
   If interrupted, rerun the command. It also works after expiry.

   ```sh
   bash scripts/store-review/apps/prepare-ios-renewal.sh "$HOME/Downloads/Shared-iOS.certSigningRequest"
   ```

2. As Account Holder or Admin for team `X4XA2SC7M4`, use that CSR to issue
   **one Apple Distribution** certificate in [Certificates, Identifiers & Profiles](https://developer.apple.com/account/resources/certificates/list).
   Leave the existing GitHub secrets in place. If issuance is interrupted,
   check for an existing replacement before issuing another certificate.
3. Create an **App Store Connect** provisioning profile for each of the five
   App IDs above. Select only the new certificate for all five. Use
   `<target> - App Store - GitHub Actions YYYY-MM` with the new expiry month.
   Retain the previous profiles during this step.
4. Run the `ios-signing` check above and verify that all five signatures
   succeed with the new expiry. Retire the previous set only after checking
   pending App Store builds and any other distribution use. No app upload
   is required for this check.

The manual CSR job has no App Store Connect credentials. No certificate or
profile is created, revoked or deleted by either GitHub check. For development
on an iPhone or iPad see [local device signing](ios-device-signing.md).

## Lessons verified on 2026-11-01

- Draft release downloads require `contents: write`; `contents: read` returned 403 even though the job only downloaded the asset. Keep the existing delivery permission and pass the token only to the validating download step. Checkout must retain `persist-credentials: false`; do not publish the draft or introduce a PAT to work around this.
- Local keychain identities being visible does not prove codesign can use them. T2QR hit `errSecInternalComponent`; unsigned archives exported and verified successfully on macos-26 with the hub's existing signing key. Preserve each app's release/flavor flags when building unsigned archives.
- Ensure all five distribution profiles exist before delivery. Exact bundle ID matching keeps development variants and obsolete extension IDs out of releases.
- asc 6.3 returns nested `versions view` data; shared inspection/submission scripts retain compatibility with older flattened data. `review submit --build` was removed in 5.0: companion review sets `ASC_REVIEW_BUILD_FLAG=--build-id`, while legacy callers retain their default. When changing asc pins, inspect command help and response shapes for both inspection and mutation paths; an inspection-only test misses submission flag changes.
- Duo uses one `APP_IPHONE_DUO` set per locale, including cover and inner images. T2QR PNGs needed opaque output (`-background white -alpha remove -alpha off`). Verify final images, not only generator inputs; the uploader checks filenames, checksums, order and COMPLETE state.
- Google bundle upload uses the authenticated API client directly; calling Supply helpers without initialized `Supply.config` failed. Retain the direct upload path and verify the resulting internal draft before submission.
- Both successful iOS deliveries took several minutes in upload/processing/image verification. Inspect the active step and completion rather than canceling or redispatching a pending run. After a partial failure, retry only the unfinished stage with the original candidate/payload; never treat an existing build number as proof of identical binary content.

Verified submissions: [T2QR iOS](https://github.com/K9i-0/sozoro/actions/runs/41273125006), [T2QR Android](https://github.com/K9i-0/sozoro/actions/runs/41272105800), [Bookmark Safe both platforms](https://github.com/K9i-0/sozoro/actions/runs/41273136582). Both iOS runs confirmed WAITING_FOR_REVIEW; Android runs committed production changes for review. These are historical results, not current store status.
