import datetime as dt
import importlib.util
import plistlib
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("package_device", Path(__file__).with_name("package-device.py"))
packaging = importlib.util.module_from_spec(spec)
spec.loader.exec_module(packaging)


class DevicePackagingTests(unittest.TestCase):
    def setUp(self):
        self.now = dt.datetime.now(dt.timezone.utc).replace(tzinfo=None)
        self.info = {"CFBundleIdentifier": "test.spark", "UIDeviceFamily": [1, 2]}
        self.signature = {
            "entitlements": {
                packaging.APP_ID: "TESTTEAM.test.spark",
                packaging.TEAM: "TESTTEAM",
                packaging.GROUPS: ["group.test.spark"],
                "get-task-allow": True,
            },
            "certificate": b"test certificate",
        }
        self.profile = {
            "CreationDate": self.now - dt.timedelta(days=1),
            "ExpirationDate": self.now + dt.timedelta(days=363),
            "Entitlements": self.signature["entitlements"].copy(),
            "TeamIdentifier": ["TESTTEAM"],
            "ProvisionedDevices": ["test-device"],
            "DeveloperCertificates": [b"test certificate"],
        }

    def check(self):
        return packaging.check_profile(self.info, self.signature, self.profile, self.now)

    def test_accepts_paid_development_profile(self):
        self.assertEqual(self.check(), ({"test-device"}, self.profile["ExpirationDate"]))

    def test_short_lifetime_is_rejected_without_local_flag(self):
        self.profile["ExpirationDate"] = self.profile["CreationDate"] + dt.timedelta(days=7)
        with self.assertRaisesRegex(packaging.InvalidPackage, "paid development"):
            self.check()

    def test_local_profile_is_rejected_even_with_long_lifetime(self):
        self.profile["LocalProvision"] = True
        with self.assertRaisesRegex(packaging.InvalidPackage, "paid development"):
            self.check()

    def test_expired_profile_is_rejected_even_if_issued_for_a_year(self):
        self.profile["CreationDate"] = self.now - dt.timedelta(days=365)
        self.profile["ExpirationDate"] = self.now - dt.timedelta(days=1)
        with self.assertRaisesRegex(packaging.InvalidPackage, "not currently valid"):
            self.check()

    def test_mismatched_signing_identity_is_rejected(self):
        self.profile["Entitlements"][packaging.APP_ID] = "TESTTEAM.test.other"
        with self.assertRaisesRegex(packaging.InvalidPackage, "identity differ"):
            self.check()

    def test_mismatched_app_group_is_rejected(self):
        self.profile["Entitlements"][packaging.GROUPS] = ["group.test.other"]
        with self.assertRaisesRegex(packaging.InvalidPackage, "App Group"):
            self.check()

    def test_unauthorized_signing_certificate_is_rejected(self):
        self.profile["DeveloperCertificates"] = [b"another test certificate"]
        with self.assertRaisesRegex(packaging.InvalidPackage, "signing certificate"):
            self.check()

    def test_distribution_profile_without_devices_is_rejected(self):
        self.profile.pop("ProvisionedDevices")
        with self.assertRaisesRegex(packaging.InvalidPackage, "registered devices"):
            self.check()

    def test_share_short_profile_blocks_ipa_creation(self):
        self.package_with_share("short")

    def test_disjoint_device_coverage_blocks_ipa_creation(self):
        self.package_with_share("disjoint")

    def test_valid_profiles_produce_an_ipa_with_both_bundles(self):
        self.package_with_share("valid")

    def package_with_share(self, scenario):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            app = root / "Spark.app"
            share = app / "PlugIns" / "Share.appex"
            share.mkdir(parents=True)
            (app / "Info.plist").write_bytes(plistlib.dumps(self.info))
            share_entitlements = self.signature["entitlements"] | {packaging.APP_ID: "TESTTEAM.test.spark.share"}
            share_signature = self.signature | {"entitlements": share_entitlements}
            share_info = self.info | {
                "CFBundleIdentifier": "test.spark.share",
                "NSExtension": {"NSExtensionPointIdentifier": "com.apple.share-services"},
            }
            (share / "Info.plist").write_bytes(plistlib.dumps(share_info))
            share_profile = self.profile | {"Entitlements": share_entitlements}
            if scenario == "short":
                share_profile["ExpirationDate"] = self.profile["CreationDate"] + dt.timedelta(days=7)
            if scenario == "disjoint":
                share_profile["ProvisionedDevices"] = ["other-test-device"]

            run_command = packaging.run

            def staged_commands(command, diagnostic):
                if command[0] == "/usr/bin/security":
                    profile = share_profile if command[-1].parent.name == share.name else self.profile
                    return plistlib.dumps(profile)
                return run_command(command, diagnostic)

            output = root / "Spark.ipa"
            expected_error = {"short": "Share extension: Requires a paid", "disjoint": "No registered device"}
            with (patch.object(packaging, "run", side_effect=staged_commands),
                  patch.object(packaging, "read_signatures", return_value=[self.signature, share_signature])):
                if scenario in expected_error:
                    with self.assertRaisesRegex(packaging.InvalidPackage, expected_error[scenario]):
                        packaging.package(app, app, output)
                    self.assertFalse(output.exists())
                    return
                packaging.package(app, app, output)
            with zipfile.ZipFile(output) as archive:
                self.assertIn("Payload/Spark.app/Info.plist", archive.namelist())
                self.assertIn("Payload/Spark.app/PlugIns/Share.appex/Info.plist", archive.namelist())


if __name__ == "__main__":
    unittest.main()
