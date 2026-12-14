#!/usr/bin/env python3
"""Export an unsigned archive using only preexisting CI signing resources."""
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import zipfile

from ios_signing import TARGETS, TEAM, verify_bundle


def main():
    root = Path(os.environ["STORE_DELIVERY"])
    archive = root / "Runner.xcarchive"
    apps = list((archive / "Products/Applications").glob("*.app"))
    assert len(apps) == 1
    bundles = [apps[0], *apps[0].glob("PlugIns/*.appex")]
    expected = TARGETS[os.environ["TARGET_APP"]]
    identifiers = [plistlib.loads((b / "Info.plist").read_bytes())["CFBundleIdentifier"] for b in bundles]
    if tuple(identifiers) != expected or identifiers[0] != os.environ["STORE_BUNDLE_ID"]:
        raise ValueError("Unexpected app/extension identity")
    identity = os.environ["IOS_SIGNING_IDENTITY"]
    mapping = json.loads(os.environ["IOS_SIGNING_PROFILES"])
    if set(mapping) != set(expected):
        raise ValueError("Unexpected CI signing profiles")
    options = dict(method="app-store-connect", signingStyle="manual", teamID=TEAM,
                   signingCertificate=identity, provisioningProfiles=mapping,
                   manageAppVersionAndBuildNumber=False, uploadSymbols=True, stripSwiftSymbols=True)
    options_path = root / "ExportOptions.plist"
    options_path.write_bytes(plistlib.dumps(options))
    subprocess.run(["xcodebuild", "-exportArchive", "-archivePath", str(archive),
                    "-exportPath", str(root / "export"), "-exportOptionsPlist", str(options_path)], check=True)
    ipas = list((root / "export").glob("*.ipa"))
    assert len(ipas) == 1
    shutil.copyfile(ipas[0], root / "app.ipa")
    with zipfile.ZipFile(root / "app.ipa") as ipa:
        ipa.extractall(root / "signed")
    signed_app = next((root / "signed/Payload").glob("*.app"))
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(signed_app)], check=True)
    signed = [signed_app, *signed_app.glob("PlugIns/*.appex")]
    if len(signed) != len(expected):
        raise ValueError("Missing or unexpected signed extension")
    for bundle, identifier in zip(signed, expected):
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
        if info["CFBundleIdentifier"] != identifier:
            raise ValueError("Signed bundle identity mismatch")
        verify_bundle(bundle, identifier, mapping[identifier], identity)
        assert info["CFBundleShortVersionString"] == os.environ["VERSION"]
        assert info["CFBundleVersion"] == os.environ["BUILD_NUMBER"]
    print("Exported and verified signed IPA and share extension")


if __name__ == "__main__":
    main()
