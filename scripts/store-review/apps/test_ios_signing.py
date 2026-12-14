import copy
import datetime
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).parent))
import delivery
import ios_signing as ios


class SigningTests(unittest.TestCase):
    now = datetime.datetime(2027, 1, 1)
    cert = b"shared"

    def profile(self, bundle, **kwargs):
        ent = {"application-identifier": f"{ios.TEAM}.{bundle}", "beta-reports-active": True,
               "get-task-allow": False, "com.apple.developer.team-identifier": ios.TEAM}
        if bundle in ios.GROUPS:
            ent["com.apple.security.application-groups"] = [ios.GROUPS[bundle]]
        if bundle == "com.k9i.b72":
            ent["com.apple.developer.applesignin"] = ["Default"]
        if bundle in {targets[0] for targets in ios.TARGETS.values()}:
            ent["aps-environment"] = "production"
        return dict({"Entitlements": ent, "TeamIdentifier": [ios.TEAM], "DeveloperCertificates": [self.cert],
                     "ExpirationDate": self.now + datetime.timedelta(days=60)}, **kwargs)

    @patch("ios_signing.subprocess.run")
    def test_exact_read_only_lookup(self, run):
        ios.fetch(Path("/tmp/staging"), ios.ALL)
        self.assertEqual(len(ios.ALL), 5)
        self.assertEqual([call.args[0][2] for call in run.call_args_list], list(ios.ALL))
        for call in run.call_args_list:
            args = call.args[0]
            self.assertIn("--strict-match-identifier", args)
            self.assertNotIn("--create", args)
            self.assertNotIn("--delete-stale-profiles", args)

    def test_one_certificate_for_all_targets(self):
        profiles = [(self.profile(bundle), bundle) for bundle in ios.ALL]
        profiles.append((self.profile(ios.ALL[0], DeveloperCertificates=[self.cert, b"old"],
                                      ExpirationDate=self.now + datetime.timedelta(days=200)), "mixed"))
        selected = ios.select_profiles(profiles, ios.ALL, self.cert, self.now)
        self.assertEqual([path for _, path in selected.values()], list(ios.ALL))
        for index in range(len(ios.ALL)):
            with self.subTest(index=index), self.assertRaises(ValueError):
                ios.select_profiles(profiles[:index] + profiles[index + 1:], ios.ALL, self.cert, self.now)

    def test_rotation_requires_complete_set_and_preflight_never_silently_falls_back(self):
        identities = {self.cert: (1, "old"), b"new": (2, "new")}
        profiles = [(self.profile(bundle), bundle) for bundle in ios.ALL]
        replacements = [(self.profile(bundle, DeveloperCertificates=[b"new"]), bundle) for bundle in ios.ALL]
        partial = profiles + replacements[:-1]
        chosen, _ = ios.choose_identity(identities, partial, "Bookmark-Safe", self.now)
        self.assertEqual(chosen, self.cert)
        with self.assertRaises(ValueError):
            ios.choose_identity(identities, partial, "all", self.now)
        chosen, _ = ios.choose_identity(identities, profiles + replacements, "all", self.now)
        self.assertEqual(chosen, b"new")

    def test_reject_non_store_mismatches_and_expired_profiles(self):
        bundle = ios.ALL[0]
        for field, value in [("DeveloperCertificates", [b"old"]), ("TeamIdentifier", ["other"]),
                             ("ExpirationDate", self.now), ("ProvisionsAllDevices", True),
                             ("ProvisionedDevices", ["test"])]:
            with self.subTest(field=field):
                self.assertFalse(ios.check_profile(self.profile(bundle, **{field: value}), bundle, self.cert, self.now))
        for bundle in ios.ALL:
            p = self.profile(bundle)
            for key in p["Entitlements"]:
                invalid = copy.deepcopy(p)
                del invalid["Entitlements"][key]
                with self.subTest(bundle=bundle, key=key):
                    self.assertFalse(ios.check_profile(invalid, bundle, self.cert, self.now))

    def test_only_screenshot_retries_accept_legacy_ipas(self):
        env = dict(TARGET_APP="T2QR", VERSION="5.8.0", BUILD_NUMBER="65", CANDIDATE_SHA="a"*40,
                   PLATFORM="ios", DELIVERY_OPERATION="upload")
        files = {f"screenshots/{locale}/{screen}-{n:02}.png": "b"*64
                 for locale in ("ja", "en-US") for screen in ("cover", "inner") for n in (1, 2, 3)}
        manifest = dict(app="T2QR", version="5.8.0", build="65", candidate="a"*40, platform="ios", files=files)
        files["archive.zip"] = "a"*64
        self.assertEqual(delivery.validate_manifest(manifest, env), set(files))
        files["app.ipa"] = files.pop("archive.zip")
        with self.assertRaises(ValueError):
            delivery.validate_manifest(manifest, env)
        self.assertEqual(delivery.validate_manifest(manifest, dict(env, DELIVERY_OPERATION="screenshots")), set(files))
