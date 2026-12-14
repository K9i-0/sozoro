#!/usr/bin/env python3
"""Check a local Flutter device build and its extensions without installing it."""

import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile


def run(*args):
    return subprocess.check_output(args, stderr=subprocess.PIPE)


def paired_ipad(directory, requested):
    output = directory / "devices.json"
    run("xcrun", "devicectl", "list", "devices", "--json-output", output)
    devices = json.loads(output.read_text())["result"]["devices"]
    ids = {d["hardwareProperties"]["udid"].upper() for d in devices
           if d["hardwareProperties"].get("reality") == "physical"
           and d["hardwareProperties"].get("deviceType") == "iPad"
           and d["connectionProperties"].get("pairingState") == "paired"}
    if requested:
        ids &= {requested.upper()}
    if len(ids) != 1:
        raise ValueError("Pair an iPad in Xcode first. If several are paired, specify --device UDID.")
    return ids.pop()


def verify(path, directory, device, ipad, team):
    info = plistlib.loads((path / "Info.plist").read_bytes())
    bundle = info["CFBundleIdentifier"]
    if ipad and 2 not in info.get("UIDeviceFamily", []):
        raise ValueError(f"{bundle} does not support iPad")
    embedded = path / "embedded.mobileprovision"
    if not embedded.is_file():
        raise ValueError(f"{bundle} has no embedded profile. Rebuild for a device with signing enabled.")
    run("codesign", "--verify", "--deep", "--strict", path)
    profile = plistlib.loads(run("security", "cms", "-D", "-i", embedded))
    allowed = profile["Entitlements"]
    signed = plistlib.loads(run("codesign", "-d", "--entitlements", "-", "--xml", path))
    app_id = f"{team}.{bundle}"
    if (profile["TeamIdentifier"] != [team] or signed.get("application-identifier") != app_id
            or signed.get("com.apple.developer.team-identifier") != team
            or allowed.get("application-identifier") not in {app_id, f"{team}.*"}
            or not allowed.get("get-task-allow") or not profile.get("ProvisionedDevices")):
        raise ValueError(f"{bundle} needs a matching development profile for team {team}")
    if device and device.upper() not in {v.upper() for v in profile["ProvisionedDevices"]}:
        raise ValueError(f"{bundle} does not include this device. Refresh the development profile.")
    if profile["ExpirationDate"] <= datetime.now(timezone.utc).replace(tzinfo=None):
        raise ValueError(f"{bundle} has an expired development profile")
    if signed.get("aps-environment") != allowed.get("aps-environment") and "aps-environment" in signed:
        raise ValueError(f"{bundle} push environment differs from its profile")
    groups = "com.apple.security.application-groups"
    if not set(signed.get(groups, [])).issubset(allowed.get(groups, [])):
        raise ValueError(f"{bundle} has unprovisioned app groups")
    prefix = directory / "cert"
    run("codesign", "-d", f"--extract-certificates={prefix}", path)
    leaf = directory / "cert0"
    certificate = leaf.read_bytes()
    if certificate not in profile["DeveloperCertificates"]:
        raise ValueError(f"{bundle} was signed by a certificate absent from its profile")
    run("security", "verify-cert", "-p", "codeSign", "-c", leaf)
    return certificate, f"{bundle}  {profile['Name']}  expires {profile['ExpirationDate'].date()}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    default = Path(__file__).resolve().parents[1] / "apps/mobile/build/ios/iphoneos/Runner.app"
    parser.add_argument("app", type=Path, default=default, nargs="?")
    parser.add_argument("--team", default="X4XA2SC7M4")
    parser.add_argument("--ipad", action="store_true", help="Check native iPad support and paired iPad eligibility")
    parser.add_argument("--device", help="Require this device UDID in every profile")
    args = parser.parse_args()
    if args.device is not None and not args.device.strip():
        parser.error("--device requires a nonempty UDID")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        device = paired_ipad(root, args.device) if args.ipad else args.device
        paths = [args.app, *sorted(args.app.glob("PlugIns/*.appex"))]
        results = []
        for i, path in enumerate(paths):
            directory = root / str(i)
            directory.mkdir()
            results.append(verify(path, directory, device, args.ipad, args.team))
        if len({cert for cert, _ in results}) != 1:
            raise ValueError("The app and extensions must share one signing identity")
        for _, message in results:
            print(message)
        print("Development signatures verified." + (" Device included in all profiles." if device else ""))


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"{error.cmd[0]} failed: {error.stderr.decode(errors='replace').strip()}") from None
    except (KeyError, OSError, ValueError, plistlib.InvalidFileException) as error:
        raise SystemExit(f"Cannot verify device signing: {error}") from None
