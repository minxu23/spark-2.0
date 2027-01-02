"""Build the Cloud server package and exercise everything that needs neither root nor systemd."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from servers.service import rotate_owner, service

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
        for name in ("index.html", "subscription.js", "subscription.css", "markdown.js", "reader-text.js", "exact-marks.js", "pairing.js", "access.js", "shelf.js", "lookback.js", "editor.js", "answers.js", "digests.js", "comfort.js", "look.js", "pdf-text.js", "pdf.mjs", "pdf-worker.mjs", "pdf-maps.json", "investment-analysis.js", "investment-reviews.js", "investment.js", "investment.css", "icon-cloud.png"):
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

    def test_backup_with_a_replaced_owner_token_is_recognised(self):
        data, backups = self.root / "data", self.root / "backups"
        data.mkdir()
        state = data / "state"
        with (patch.multiple(self.manage, DATA=data, STATE=state), patch.object(self.manage, "own")):
            with service(state, "cloud", initialize=True):
                pass
            saved = []
            for _ in range(2):
                saved.append(self.manage.backup(backups))
                rotate_owner(state, "cloud")
            self.assertFalse(self.manage.revives_retired_token(self.manage.swap_state(self.manage.backup(backups))))
            for archive in saved:
                self.assertTrue(self.manage.revives_retired_token(self.manage.swap_state(archive)))
                rotate_owner(state, "cloud")
                with service(state, "cloud") as owner:
                    self.assertEqual(owner("capabilities")["role"], "owner")

    def test_restore_applies_later_withdrawals_through_the_packaged_service(self):
        data = self.root / "data"
        data.mkdir()
        state = data / "state"

        def as_service(*args, cwd, **options):
            return subprocess.run(args, cwd=cwd, check=True, timeout=30, **options)
        with (patch.multiple(self.manage, DATA=data, STATE=state, CURRENT=self.unpacked), patch.object(self.manage, "own"),
              patch.object(self.manage, "as_service", as_service)):
            with service(state, "cloud", initialize=True) as owner:
                member = owner.workspace.call("join", owner("invite", role="member")["invitation"], {})
                saved = self.manage.backup(self.root / "backups")
                owner("revoke", id=member["id"])
            previous = self.manage.swap_state(saved)
            self.assertEqual(self.manage.settle_restore(previous), {"same": True, "removed": 1})
            with service(state, "cloud") as owner, self.assertRaises(Exception):
                owner.workspace.call("capabilities", member["token"], {})
            (previous / "service.sqlite").write_bytes(b"damaged")
            with patch.object(self.manage.subprocess, "DEVNULL", None):
                self.assertIsNone(self.manage.settle_restore(previous))

    def test_backup_never_uses_the_last_space(self):
        state, backups = self.root / "state", self.root / "backups"
        with patch.object(self.manage, "STATE", state), service(state, "cloud", initialize=True), \
                patch.object(self.manage.shutil, "disk_usage", return_value=SimpleNamespace(free=self.manage.DISK_RESERVE)):
            with self.assertRaisesRegex(self.manage.Failure, "空间不足"):
                self.manage.backup(backups)
        self.assertEqual(list(backups.iterdir()), [])

    def test_data_from_a_newer_version_is_recognised(self):
        _, known = self.manage.check(self.unpacked)
        state = self.root / "state"
        with service(state, "cloud", initialize=True):
            pass
        self.assertEqual(self.manage.columns(state), known)
        database = self.manage.open_database(state)
        # Created by the optional import of the 1.0 publication history, so this version does know it.
        database.execute("CREATE TABLE legacy_publication_bindings(author TEXT)")
        self.assertEqual(self.manage.unknown_tables(self.manage.columns(state), known, self.unpacked), [])
        database.execute("ALTER TABLE docs ADD COLUMN later TEXT")
        database.execute("CREATE TABLE from_the_future(id TEXT)")
        database.close()
        self.assertEqual(self.manage.unknown_tables(self.manage.columns(state), known, self.unpacked),
                         ["docs", "from_the_future"])

    def test_old_backups_go_only_after_a_new_one_succeeds(self):
        state, backups = self.root / "state", self.root / "backups"
        backups.mkdir(mode=0o700)
        old, recent, other = (backups / name for name in
                              ("spark-cloud-old.tar.gz", "spark-cloud-recent.tar.gz", "notes.txt"))
        for path in (old, recent, other):
            path.write_text("x")
        for path in (old, other):
            os.utime(path, (1, 1))
        args = SimpleNamespace(directory=backups, keep_days=14)
        with patch.object(self.manage, "STATE", state), patch("builtins.print"):
            with self.assertRaises(self.manage.Failure):
                self.manage.make_backup(args)
            self.assertTrue(old.exists())
            with service(state, "cloud", initialize=True):
                self.manage.make_backup(args)
        self.assertFalse(old.exists())
        self.assertTrue(recent.exists() and other.exists())
        self.assertEqual(len(list(backups.iterdir())), 3)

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
