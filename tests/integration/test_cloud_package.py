"""Build the Cloud server package and exercise everything that needs neither root nor systemd."""
import hashlib
import importlib.util
import json
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch

from servers.service import service

PROJECT = Path(__file__).resolve().parents[2]


def build(output):
    result = subprocess.run(["bash", PROJECT / "deploy/cloud/build.sh", "--output", output],
                            capture_output=True, text=True, timeout=120)
    if result.returncode:
        raise AssertionError(result.stdout + result.stderr)
    return Path(result.stdout.strip().splitlines()[-1])


class CloudPackage(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.output = Path(cls.enterClassContext(tempfile.TemporaryDirectory()))
        cls.package = build(cls.output / "one")

    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        with tarfile.open(self.package) as tar:
            tar.extractall(self.root, filter="data")
        self.unpacked, = self.root.iterdir()
        spec = importlib.util.spec_from_file_location("spark_cloud_manage", self.unpacked / "manage.py")
        self.manage = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.manage)

    def test_same_source_gives_the_same_package(self):
        self.assertEqual(self.package.read_bytes(), build(self.output / "two").read_bytes())
        checksum = self.package.with_name(self.package.name + ".sha256").read_text().split()
        self.assertEqual(checksum, [hashlib.sha256(self.package.read_bytes()).hexdigest(), self.package.name])

    def test_package_holds_the_service_and_the_web_client_only(self):
        files = json.loads((self.unpacked / "manifest.json").read_text())["files"]
        for name in ("index.html", "subscription.js", "subscription.css"):
            packaged = self.unpacked / "runtime/clients/web" / name
            self.assertEqual(packaged.read_bytes(), (PROJECT / "clients/web" / name).read_bytes())
        modules = {p.name for p in (PROJECT / "packages/foundation").glob("*.py")}
        self.assertEqual({Path(n).name for n in files if "/foundation/" in n}, modules)
        self.assertFalse([n for n in files if "test" in n or "node_modules" in n])

    def test_changed_missing_and_added_files_are_rejected(self):
        script = self.unpacked / "runtime/clients/web/subscription.js"
        original = script.read_bytes()
        script.write_bytes(original + b"\n")
        with self.assertRaisesRegex(self.manage.Failure, "subscription.js"):
            self.manage.verify(self.unpacked)
        script.unlink()
        with self.assertRaisesRegex(self.manage.Failure, "subscription.js"):
            self.manage.verify(self.unpacked)
        script.write_bytes(original)
        (self.unpacked / "runtime/extra.py").write_text("")
        with self.assertRaisesRegex(self.manage.Failure, "extra.py"):
            self.manage.verify(self.unpacked)

    def test_backup_while_running_then_restore(self):
        data, backups = self.root / "data", self.root / "backups"
        data.mkdir()
        state = data / "state"
        with (patch.multiple(self.manage, DATA=data, STATE=state), patch.object(self.manage, "own")):
            with service(state, "cloud", initialize=True) as owner:
                owner("put", id="kept", title="t", body="备份前", base=0, request="1")
                saved = self.manage.backup(backups)
                owner("put", id="late", title="t", body="备份后", base=0, request="2")
            self.assertEqual(saved.stat().st_mode & 0o777, 0o600)
            self.assertEqual(backups.stat().st_mode & 0o777, 0o700)
            self.assertEqual(list(backups.iterdir()), [saved])

            previous = self.manage.swap_state(saved)
            with service(state, "cloud") as owner:
                self.assertEqual([d["id"] for d in owner("search")["items"]], ["kept"])
            with service(previous, "cloud") as owner:
                self.assertEqual(owner("read", id="late")["body"], "备份后")

    def test_wrong_archive_leaves_the_data_alone(self):
        data = self.root / "data"
        data.mkdir()
        state = data / "state"
        with (patch.multiple(self.manage, DATA=data, STATE=state), patch.object(self.manage, "own")):
            with service(state, "cloud", initialize=True):
                pass
            token = (state / "owner.token").read_text()
            with self.assertRaisesRegex(self.manage.Failure, "不是 spark-cloud backup"):
                self.manage.swap_state(self.package)
            self.assertEqual((state / "owner.token").read_text(), token)
            self.assertEqual(list(data.iterdir()), [state])


if __name__ == "__main__":
    unittest.main()
