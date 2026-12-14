"""Select one Apple Distribution identity and exact App Store profiles on an ephemeral Mac."""
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile

TEAM = "X4XA2SC7M4"
TARGETS = {
    "Sozoro": ("com.k9i.ccpocket",),
    "T2QR": ("com.kotahayashi.t2qr", "com.kotahayashi.t2qr.Share-Extension"),
    "Bookmark-Safe": ("com.k9i.b72", "com.k9i.b72.MyShareExtension"),
}
ALL = sum(TARGETS.values(), ())
GROUPS = {bundle: "group." + main for main, *extensions in TARGETS.values()
          if extensions for bundle in (main, *extensions)}
PROFILE_DIR = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"


def check_profile(profile, bundle, certificate, now):
    entitlements = profile["Entitlements"]
    if (profile["TeamIdentifier"] != [TEAM] or profile["DeveloperCertificates"] != [certificate]
            or profile["ExpirationDate"] <= now or profile.get("ProvisionsAllDevices")
            or "ProvisionedDevices" in profile or entitlements.get("get-task-allow") is not False
            or entitlements.get("beta-reports-active") is not True
            or entitlements.get("application-identifier") != f"{TEAM}.{bundle}"
            or entitlements.get("com.apple.developer.team-identifier") != TEAM):
        return False
    if bundle in GROUPS and GROUPS[bundle] not in entitlements.get("com.apple.security.application-groups", []):
        return False
    if bundle == "com.k9i.b72" and "Default" not in entitlements.get("com.apple.developer.applesignin", []):
        return False
    return bundle not in {targets[0] for targets in TARGETS.values()} or entitlements.get("aps-environment") == "production"


def decode_profile(path):
    return plistlib.loads(subprocess.check_output(["security", "cms", "-D", "-i", path], stderr=subprocess.DEVNULL))


def select_profiles(profiles, bundles, certificate, now):
    selected = {}
    for bundle in bundles:
        matches = [(data, path) for data, path in profiles if check_profile(data, bundle, certificate, now)]
        if not matches:
            raise ValueError(f"Missing single-certificate App Store profile or capabilities for {bundle}")
        selected[bundle] = max(matches, key=lambda pair: pair[0]["ExpirationDate"])
    return selected


def choose_identity(identities, profiles, scope, now):
    if not identities:
        raise ValueError("No valid Apple Distribution identity matches the CI key and team")
    bundles = ALL if scope == "all" else TARGETS[scope]
    ordered = sorted(identities, key=lambda der: identities[der][0], reverse=True)
    # A release can finish with its previous identity while annual renewal is
    # in progress. The all-targets check must report an incomplete new set.
    for certificate in ordered:
        try:
            selected = select_profiles(profiles, bundles, certificate, now)
        except ValueError:
            if scope == "all" or certificate == ordered[-1]:
                raise
            continue
        return certificate, selected


def verify_bundle(path, bundle, profile_uuid, identity):
    embedded = decode_profile(path / "embedded.mobileprovision")
    if (embedded["UUID"] != profile_uuid or
            embedded["Entitlements"]["application-identifier"] != f"{TEAM}.{bundle}"):
        raise ValueError(f"Unexpected embedded profile for {bundle}")
    with tempfile.TemporaryDirectory() as tmp:
        prefix = Path(tmp) / "chain"
        subprocess.run(["codesign", "-d", f"--extract-certificates={prefix}", path], check=True)
        leaf = Path(f"{prefix}0").read_bytes()
        if hashlib.sha1(leaf).hexdigest().upper() != identity or embedded["DeveloperCertificates"] != [leaf]:
            raise ValueError(f"Incorrect signing identity for {bundle}")


def fetch(directory, bundles):
    # No --create or wildcard lookup. Release and inspection must never mutate Apple resources.
    for bundle in bundles:
        subprocess.run(["app-store-connect", "fetch-signing-files", bundle, "--type", "IOS_APP_STORE",
                        "--strict-match-identifier", "--profiles-dir", directory,
                        "--certificates-dir", directory], check=True)


def install(scope):
    # Use the same Python environment as the pinned Codemagic CLI.
    from cryptography.hazmat.primitives.serialization import Encoding
    from cryptography.x509 import load_pem_x509_certificate
    from cryptography.x509.oid import NameOID

    bundles = ALL if scope == "all" else TARGETS[scope]
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        fetch(root, bundles)
        for secret in ("APP_STORE_CONNECT_PRIVATE_KEY", "CERTIFICATE_PRIVATE_KEY",
                       "APP_STORE_CONNECT_ISSUER_ID", "APP_STORE_CONNECT_KEY_IDENTIFIER"):
            os.environ.pop(secret, None)
        now = datetime.now(timezone.utc)
        identities = {}
        for path in root.glob("*.p12"):
            # The CLI exports PEM under a .p12 filename when no container password is supplied.
            cert = load_pem_x509_certificate(path.read_bytes())
            if (cert.not_valid_before_utc <= now < cert.not_valid_after_utc
                    and cert.subject.get_attributes_for_oid(NameOID.COMMON_NAME)[0].value.startswith("Apple Distribution:")
                    and cert.subject.get_attributes_for_oid(NameOID.ORGANIZATIONAL_UNIT_NAME)[0].value == TEAM):
                identities[cert.public_bytes(Encoding.DER)] = (cert.not_valid_after_utc, path)
        profiles = [(decode_profile(path), path) for path in root.glob("*.mobileprovision")]
        certificate, selected = choose_identity(identities, profiles, scope, now.replace(tzinfo=None))
        expiry, p12 = identities[certificate]
        subprocess.run(["keychain", "initialize"], check=True)
        subprocess.run(["keychain", "add-certificates", "--certificate", p12], check=True)
        # SHA-1 is the identity selector required by codesign, not the signature algorithm.
        identity = hashlib.sha1(certificate).hexdigest().upper()
        if identity not in subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning"], text=True):
            raise ValueError("Apple Distribution identity is not trusted by the keychain")
        PROFILE_DIR.mkdir(parents=True, exist_ok=True)
        print(f"Shared Apple Distribution expires {expiry.isoformat()}")
        for bundle, (data, path) in selected.items():
            installed = PROFILE_DIR / (data["UUID"] + ".mobileprovision")
            shutil.copyfile(path, installed)
            print(f"{bundle} — {data['Name']} — {data['ExpirationDate'].date()}")
        with open(os.environ["GITHUB_ENV"], "a") as env:
            env.write(f"IOS_SIGNING_IDENTITY={identity}\n")
            mapping = {bundle: data["UUID"] for bundle, (data, _) in selected.items()}
            env.write(f"IOS_SIGNING_PROFILES={json.dumps(mapping)}\n")
            if scope == "Sozoro":
                env.write(f"IOS_APP_PROFILE={installed}\n")
        if scope == "all":
            verify_signing(root, identity, selected)


def verify_signing(root, identity, selected):
    """Exercise codesign without building, uploading or running any application."""
    binary = root / "probe"
    subprocess.run(["xcrun", "--sdk", "iphoneos", "clang", "-arch", "arm64", "-miphoneos-version-min=15.0",
                    "-x", "c", "-", "-o", binary], input=b"int main(void) { return 0; }", check=True)
    for bundle, (data, _) in selected.items():
        entitlements = root / "entitlements.plist"
        entitlements.write_bytes(plistlib.dumps({k: v for k, v in data["Entitlements"].items()
                                                 if k in {"application-identifier", "com.apple.developer.team-identifier",
                                                          "aps-environment", "com.apple.security.application-groups",
                                                          "com.apple.developer.applesignin", "get-task-allow"}}))
        subprocess.run(["codesign", "--force", "--timestamp=none", "--sign", identity,
                        "--identifier", bundle, "--entitlements", entitlements, binary], check=True)
        subprocess.run(["codesign", "--verify", "--strict", binary], check=True)
        print(f"Verified signing for {bundle}")


if __name__ == "__main__":
    if os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("RUNNER_OS") != "macOS":
        raise SystemExit("Use a GitHub Actions macOS runner with a disposable keychain")
    if sys.argv[1] == "verify-sozoro":
        app = Path(sys.argv[2])
        bundle = TARGETS["Sozoro"][0]
        subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
        verify_bundle(app, bundle, json.loads(os.environ["IOS_SIGNING_PROFILES"])[bundle],
                      os.environ["IOS_SIGNING_IDENTITY"])
    else:
        install(sys.argv[1])
