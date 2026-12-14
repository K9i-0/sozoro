# Local iPhone and iPad signing

Build on the Mac with Xcode automatic signing and the team’s Apple Development
identity. A release-mode Flutter build can use development signing on a device.
The shared [App Store delivery](companion-store-delivery.md#shared-ios-signing)
identity stays in GitHub Actions.

From the Sozoro repository root, run these commands in order.

```sh
(cd apps/mobile && mise exec -- flutter build ios --release) &&
  python3 scripts/verify-ios-device.py --ipad
```

The check uses the paired iPad known to Xcode, including when disconnected.
Use `--ipad --device UDID` to choose among several iPads or `--device UDID`
for an iPhone. Omit both flags to check signing without checking a particular
device. For another Flutter project, pass its `build/ios/iphoneos/Runner.app`
as the positional argument. Keep its normal flavor and target flags when building.

The check verifies code signatures, the development certificate, the team and
bundle IDs, expiration and device coverage for the app and each embedded share
extension. It does not install or launch the app. Only report a device run
after actually running it. A failed build can leave an older signed app on disk.

## Recover automatic signing

1. Confirm that Xcode has an Apple account for the team and that
   `security find-identity -v -p codesigning` lists a usable Apple Development
   identity. A revoked identity can still appear with a revocation error.
2. Check the team and automatic signing on every target. Connect the device
   and select it as the run destination in Xcode. An app using push or app
   groups needs a matching explicit profile. A wildcard cannot grant these.
3. For a stale profile, follow [Apple’s profile refresh instructions](https://developer.apple.com/help/account/provisioning-profiles/edit-download-or-delete-profiles/).
   Move only the affected cached development profile out of
   `~/Library/Developer/Xcode/UserData/Provisioning Profiles/`. Keep it until
   the replacement works. Confirm the device is registered and enabled.
4. Rebuild and recheck the app and extensions. If the local Xcode account
   is unavailable, an authorized operator can refresh profiles once using
   [Xcode’s App Store Connect API key arguments](https://developer.apple.com/documentation/xcode-release-notes/xcode-13-release-notes).
   Run this in the Flutter app directory after preparing the matching build
   configuration. Supply credentials through the local shell, outside the
   repository. Keep unrelated secrets out of the build environment and logs.

```sh
mise exec -- flutter build ios --release --config-only &&
  xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner \
    -configuration Release -destination 'generic/platform=iOS' \
    -allowProvisioningUpdates \
    -authenticationKeyPath "$ASC_KEY_PATH" \
    -authenticationKeyID "$ASC_KEY_ID" \
    -authenticationKeyIssuerID "$ASC_ISSUER_ID" build
```

For a debug build use `--debug` and `-configuration Debug`. After the refresh,
use the normal Flutter build again without API credentials. Never work around
a device signing failure with `--no-codesign` or an ad hoc signature.
Unsigned archives are intermediate inputs to the companion store delivery job.
