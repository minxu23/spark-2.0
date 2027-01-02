"""Exercise the Beta staging and launcher preflight with a synthetic release."""

import os
import shutil
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
LAUNCHERS = ("Spark Team.command", "Spark Cloud.command")
RELEASE_ERROR = "构建输入或产物已变更"
PREFLIGHT_ERROR = "Team、Cloud 与 Web 文件版本不一致或不完整"
MODEL_PROMPT = "未指定小结模型"


class Stage17ReleaseTests(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="spark-release-")))
        self.project = root / "project"
        self.home = root / "home"
        self.home.mkdir()
        bin_dir = root / "bin"
        bin_dir.mkdir()
        (bin_dir / "python3").symlink_to(sys.executable)
        self.env = {
            "HOME": str(self.home),
            "TMPDIR": str(root),
            "PATH": os.pathsep.join((str(bin_dir), os.defpath)),
            "SPARK_NO_BROWSER": "1",
        }
        # Replace signing, plist editing, process probes and the final publish step.
        # Keep the actual shell staging, copying and verification in the test.
        for name, body in {
            "codesign": "exit 0",
            "plutil": "exit 0",
            "pgrep": "exit 1",
            "lsof": "exit 1",
            "ditto": 'exec /bin/cp -R "$1" "$2"',
            "swift": 'if test "$1" = tools/launcher-icons.swift; then test -f "$3/Spark Team.command"; '
                     'else test "$1" = - && test -d "$2/runtime" && test -d "$3"; fi',
        }.items():
            self.write(bin_dir / name, f"#!/bin/bash\n{body}\n").chmod(0o700)

        tools = self.project / "tools"
        tools.mkdir(parents=True)
        for name in ("verify-baseline.py", "start-baseline.command", "package-baseline.sh"):
            shutil.copyfile(ROOT / "tools" / name, tools / name)
        self.make_build_inputs()
        self.app = root / "build/Spark 2.0.app"
        self.write(self.app / "Contents/MacOS/SparkMac", "#!/bin/bash\nexit 99\n").chmod(0o700)
        self.write(self.app / "Contents/Resources/fixture.txt", "synthetic app resource\n")
        self.write(self.app / "Contents/Library/LaunchAgents/fixture.plist", "synthetic agent\n")
        (self.app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "local.spark2.macos.baseline14"}))

        inputs = root / "inputs.json"
        self.assert_ok(self.verify("begin", inputs))
        self.assert_ok(self.verify("finish", self.app, inputs))
        result = self.run_command("/bin/bash", tools / "package-baseline.sh", self.app)
        self.assert_ok(result)
        beta = root / "Spark 2.0 Beta"
        self.assertEqual(Path(result.stdout.strip()), beta)
        stages = list(beta.iterdir())
        self.assertEqual(len(stages), 1, stages)
        self.stage = stages[0]
        self.assertTrue(self.stage.name.startswith(".build."), self.stage)

    @staticmethod
    def write(path, data):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(data, encoding="utf-8")
        return path

    def make_build_inputs(self):
        for package in ("clients/apple/macOS", "clients/apple/Shared", "packages/ingestion"):
            self.write(self.project / package / "Package.swift", "// synthetic package\n")
            self.write(self.project / package / "Sources/Fixture.swift", "// synthetic source\n")
        for directory in ("clients/apple/Shared/Tests", "clients/apple/macOS/Tests",
                          "clients/apple/macOS/LaunchAgents", "clients/apple/macOS/DockTile", "clients/apple/macOS/Share",
                          "design/system"):
            self.write(self.project / directory / "fixture.txt", "synthetic build input\n")
        for name in ("build-mac-demo.sh", "mac-icon.swift", "launcher-icons.swift", "design.py", "check-mac-layout.py"):
            self.write(self.project / "tools" / name, "synthetic build tool input\n")
        for name, data in {
            "packages/foundation/__init__.py": "# synthetic foundation\n",
            "packages/episodes/speech.py": "# synthetic episodes\n",
            "servers/service.py": (
                "from pathlib import Path\n"
                'Path.home().joinpath("service-imported").touch()\n'
                'raise AssertionError("service reached after preflight")\n'
            ),
            "servers/transport.py": "# synthetic transport\n",
            "clients/web/index.html": "<title>Synthetic Web</title>\n",
            "clients/web/subscription.css": "body { color: black; }\n",
            "clients/web/subscription.js": '"use strict";\n',
            "clients/web/markdown.js": '"use strict";\n',
            "clients/web/reader-text.js": '"use strict";\n',
            "clients/web/exact-marks.js": '"use strict";\n',
            "clients/web/pairing.js": '"use strict";\n',
            "clients/web/access.js": '"use strict";\n',
            "clients/web/shelf.js": '"use strict";\n',
            "clients/web/lookback.js": '"use strict";\n',
            "clients/web/editor.js": '"use strict";\n',
            "clients/web/answers.js": '"use strict";\n',
            "clients/web/digests.js": '"use strict";\n',
            "clients/web/comfort.js": '"use strict";\n',
            "clients/web/look.js": '"use strict";\n',
            "clients/web/pdf-text.js": '"use strict";\n',
            "clients/web/pdf.mjs": '"use strict";\n',
            "clients/web/pdf-worker.mjs": '"use strict";\n',
            "clients/web/pdf-maps.json": "{}\n",
            "clients/web/investment.css": "p { margin: 0; }\n",
            "clients/web/investment-analysis.js": '"use strict";\n',
            "clients/web/investment-reviews.js": '"use strict";\n',
            "clients/web/investment.js": '"use strict";\n',
            "clients/web/icon-team.png": "synthetic icon\n",
            "clients/web/icon-cloud.png": "synthetic icon\n",
            "contracts/schemas/investment/records.json": "{}\n",
            "docs/使用与迁移/基线版使用说明.md": "# 合成使用说明\n",
        }.items():
            self.write(self.project / name, data)

    def run_command(self, *argv):
        return subprocess.run(
            argv, cwd=self.project, env=self.env, stdin=subprocess.DEVNULL,
            capture_output=True, encoding="utf-8", timeout=15, check=False,
        )

    def verify(self, *args):
        return self.run_command(sys.executable, "-I", "-B",
                                self.project / "tools/verify-baseline.py", *args)

    def assert_ok(self, result):
        self.assertEqual(result.returncode, 0, f"{result.stdout}\n{result.stderr}")

    def assert_launchers(self, valid):
        for name in LAUNCHERS:
            with self.subTest(launcher=name):
                result = self.run_command(self.stage / name)
                # A valid runtime reaches the prompt and exits on EOF without importing service.py.
                self.assertEqual(result.returncode, 1, f"{result.stdout}\n{result.stderr}")
                if valid:
                    self.assertIn(MODEL_PROMPT, result.stdout)
                    self.assertEqual(result.stderr, "")
                else:
                    self.assertIn(PREFLIGHT_ERROR, result.stderr)
                    self.assertNotIn(MODEL_PROMPT, result.stdout)
                self.assertEqual(list(self.home.iterdir()), [])

    def assert_rejected(self, verify_error=RELEASE_ERROR):
        result = self.verify("verify", self.app, self.stage)
        self.assertEqual(result.returncode, 1, f"{result.stdout}\n{result.stderr}")
        self.assertIn(verify_error, result.stderr)
        self.assert_launchers(valid=False)

    def replace_with_link(self, path):
        target = self.stage.parent / (path.name + "-target")
        path.rename(target)
        path.symlink_to(target)

    def test_complete_release_reaches_model_prompt_then_exits_on_eof(self):
        self.assert_ok(self.verify("verify", self.app, self.stage))
        team, cloud = (self.stage / name for name in LAUNCHERS)
        self.assertEqual(team.read_bytes(), cloud.read_bytes())
        for launcher in (team, cloud):
            self.assertEqual(launcher.stat().st_mode & 0o777, 0o700)
        self.assert_launchers(valid=True)

    def test_packaged_service_finds_all_its_modules(self):
        """The launcher checks the files against the package's own list, so a folder missing from the list goes unnoticed there."""
        runtime = self.stage.parent / "runtime"
        listed = self.run_command(sys.executable, "-I", "-B", "-c", (
            "import runpy,sys\n"
            f"m=runpy.run_path({str(ROOT / 'tools/verify-baseline.py')!r})\n"
            "print(*[name for name in m['packaged_files']() if name.startswith('runtime/')], sep='\\n')"))
        self.assert_ok(listed)
        for name in listed.stdout.splitlines():
            path = runtime.parent / name
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name.removeprefix("runtime/"), path)
        modules = [".".join(path.relative_to(runtime).with_suffix("").parts) for path in runtime.rglob("*.py") if path.stem != "__main__"]
        self.assertIn("packages.episodes.speech", modules)
        self.assert_ok(subprocess.run([sys.executable, "-B", "-c", "import importlib,sys\nfor name in sys.argv[1:]: importlib.import_module(name)", *modules],
                                      cwd=runtime, env=self.env, capture_output=True, encoding="utf-8", timeout=30, check=False))

    def test_launchers_with_different_versions_are_rejected(self):
        with (self.stage / LAUNCHERS[1]).open("ab") as stream:
            stream.write(b"\n# Older Cloud launcher\n")
        self.assert_rejected()

    def test_stale_mac_worker_is_rejected(self):
        (self.stage / "Spark 2.0.app/Contents/MacOS/SparkMac").write_bytes(b"stale")
        self.assert_rejected()

    def test_missing_web_asset_is_rejected(self):
        (self.stage / "runtime/clients/web/subscription.js").unlink()
        self.assert_rejected()

    def test_extra_legacy_service_file_is_rejected(self):
        self.write(self.stage / "runtime/servers/legacy_service.py", "# synthetic legacy file\n")
        self.assert_rejected()

    def test_launcher_symlink_is_rejected(self):
        self.replace_with_link(self.stage / LAUNCHERS[1])
        self.assert_rejected("构建目录存在符号链接")

    def test_runtime_file_symlink_is_rejected(self):
        self.replace_with_link(self.stage / "runtime/clients/web/index.html")
        self.assert_rejected("构建目录存在符号链接")

    def test_runtime_directory_symlink_is_rejected(self):
        self.replace_with_link(self.stage / "runtime")
        self.assert_rejected("构建目录存在符号链接")
