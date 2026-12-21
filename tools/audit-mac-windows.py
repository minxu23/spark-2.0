"""构建独立验收应用，只从项目测试样本制作临时副本。"""
import hashlib
import plistlib
import shutil
import stat
import subprocess
import tempfile
from pathlib import Path


def copy_sample(source, target):
    if source.is_symlink() or not source.is_dir():
        raise ValueError("需要独立的 test_valut 目录")
    target.mkdir(mode=0o700)
    for file in source.iterdir():
        destination = target / file.name
        info = file.lstat()
        if stat.S_ISDIR(info.st_mode):
            copy_sample(file, destination)
        elif stat.S_ISREG(info.st_mode) and info.st_nlink == 1:
            with file.open("rb") as reader, destination.open("xb") as writer:
                shutil.copyfileobj(reader, writer)
        else:
            raise ValueError("样本中存在链接或特殊文件")


def main():
    project = Path(__file__).resolve().parents[1]
    root = Path(tempfile.mkdtemp(dir="/private/tmp", prefix="spark-window-"))
    print(root, flush=True)
    copy_sample(project / "test_valut", root / "test_valut")
    build = ["swift", "build", "--package-path", str(project / "clients/apple/macOS"),
             "--scratch-path", str(project / ".local/window-audit/build"), "-Xswiftc", "-DSPARK_WINDOW_AUDIT"]
    subprocess.run(build, check=True)
    binary = Path(subprocess.check_output(build + ["--show-bin-path"], text=True).strip())
    app = root / "Spark 2.0.app"
    contents = app / "Contents"
    executable = contents / "MacOS/SparkMac"
    executable.parent.mkdir(parents=True)
    shutil.copy2(binary / "SparkMac", executable)
    shutil.copytree(binary / "SparkMac_SparkMac.bundle", contents / "Resources/SparkMac_SparkMac.bundle")
    with (contents / "Info.plist").open("xb") as stream:
        plistlib.dump(dict(CFBundleIdentifier="local.spark2.windowaudit", CFBundleExecutable="SparkMac",
                           CFBundleName="Spark 2.0", CFBundlePackageType="APPL",
                           NSHighResolutionCapable=True), stream)
    subprocess.run(["codesign", "--force", "--sign", "-", app], check=True)
    env = dict(HOME=str(root), CFFIXED_USER_HOME=str(root), TMPDIR=str(root) + "/",
               SPARK_NO_BROWSER="1", PATH="/usr/bin:/bin")
    subprocess.run([executable], cwd=root, env=env, check=True, timeout=125)
    images = set()
    for palette in ("cloud", "pine", "ocean", "forest"):
        for width in (1260, 900):
            for name in ("team", "jobs", "sync", "public", "square"):
                file = root / f"{palette}-{name}-{width}.png"
                data = file.read_bytes()
                digest = hashlib.sha256(data).digest()
                if len(data) < 10000 or data[:8] != b"\x89PNG\r\n\x1a\n" or digest in images:
                    raise ValueError(f"窗口图缺失或重复 {file.name}")
                images.add(digest)
    print(f"已核对 {len(images)} 张独立窗口图")


if __name__ == "__main__":
    main()
