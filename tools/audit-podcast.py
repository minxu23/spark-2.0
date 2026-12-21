"""准备播客验收库，构建独立应用并核对实际窗口截图。"""
import argparse
import ast
import hashlib
import json
import os
import plistlib
import re
import shutil
import stat
import struct
import subprocess
import tempfile
import wave
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[1]
PALETTES = ("cloud", "pine", "ocean", "forest")
SIZES = ((1440, 940), (900, 940))
SCENES = {"legacy": ("note", "speech", "original"), "prototype": ("note", "speech", "quote")}
A16Z_SCENES = {"a16z": ("note", "speech", "quote", "info")}
A16Z_TITLE = "The Two Things That Changed in AI This Year"


def copy_a16z(library, sample):
    if sample.is_symlink() or not sample.resolve(strict=True).is_relative_to(Path("/private/tmp")):
        raise ValueError("仅接受 /private/tmp 下的测试库副本")
    source = sample.resolve() / "播客/a16z Podcast"
    drafts = (
        Path(".manifest.json"),
        Path(f"notes/20261211 {A16Z_TITLE}.md"),
        Path(f"speech/20261211_{A16Z_TITLE}.md"),
        Path(f"transcripts/20261211_{A16Z_TITLE}.md"),
    )
    library.mkdir(mode=0o700)
    # LocalLibrary.scan 通过两个分类目录识别旧库，第二个目录无需任何资料。
    (library / "信息").mkdir()
    for relative in drafts:
        file = source / relative
        if file.parent.resolve(strict=True) != file.parent:
            raise ValueError(f"a16z 样本目录包含链接 {file.parent}")
        with os.fdopen(os.open(file, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as reader:
            info = os.fstat(reader.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                raise ValueError(f"a16z 样本需要普通文件 {relative}")
            destination = library / "播客/a16z Podcast" / relative
            destination.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
            with destination.open("xb") as writer:
                shutil.copyfileobj(reader, writer)


def copy_sample(source, target):
    if source.is_symlink() or not source.is_dir():
        raise ValueError(f"需要普通样本目录 {source}")
    target.mkdir(mode=0o700)
    for file in source.iterdir():
        if file.name in {"保险箱", "废纸篓", "回收站"} or (
            file.name.startswith(".") and file.name not in {".manifest.json", ".tags.json"}
        ):
            continue
        if re.search(r"(^|[._-])(key|keys|token|tokens|secret|secrets|credentials|password|env|api[-_]?key)([._-]|$)",
                     file.name, re.IGNORECASE) or file.suffix.lower() in {".pem", ".key", ".p12", ".pfx"}:
            continue
        destination = target / file.name
        info = file.lstat()
        if stat.S_ISDIR(info.st_mode):
            copy_sample(file, destination)
        elif stat.S_ISREG(info.st_mode) and info.st_nlink == 1:
            with file.open("rb") as reader, destination.open("xb") as writer:
                shutil.copyfileobj(reader, writer)
        else:
            raise ValueError(f"样本包含链接或特殊文件 {file.relative_to(source)}")


def prototype_fixture(library):
    html = (PROJECT / "design/prototypes/apple/播客阅读.html").read_text(encoding="utf-8")

    def array(declaration, following):
        source = html.split(declaration, 1)[1].split(following, 1)[0].strip()
        return ast.literal_eval(source)

    title = re.search(r"<h1>([^<]+)</h1>", html)[1]
    intro = re.search(r"\+text\('([^']+)','[^']+'\)\+points", html)[1]
    chapters = array("const chapters=", ",times=")
    times = array(",times=", "\nconst lines")
    lines = array("const lines=", "\nconst cues")
    cues = array("const cues=", "\nconst points")
    points = array("const points=", "\nfunction text")
    if len(chapters) != len(times) or len(lines) != 5 or cues[1][0] != "19:12":
        raise ValueError("播客原型结构已变化")

    quote = cues[1][2]
    translation = lines[1][0]
    raw = "".join(f"[{stamp}] {line}\n\n" for stamp, _, line in cues)
    attachment = f"attachments/{hashlib.sha256(raw.encode('utf-8')).hexdigest()}.spark.txt"
    prefix = library / "Spark" if (library / "Spark").is_dir() else library
    folder = prefix / "播客" / "造物者访谈" / "audit-fixture"
    (folder / "attachments").mkdir(parents=True, mode=0o700)
    summary = ["## 小结", "### 本期要点", intro]
    summary.append("\n".join(f"- **{name}**　{body}" for name, body, _, _ in points))
    manuscript = ["## 整理稿"]
    for chapter_index, (chapter, seconds) in enumerate(zip(chapters, times)):
        manuscript.append(f"### {chapter}")
        if chapter_index != 2:
            manuscript.append("此章节未提供示例文稿。")
            continue
        for index, ((zh, en), offset) in enumerate(zip(lines, (47, 85, 103, 140, 147))):
            speaker = "许言 · 主持人" if index in (0, 3) else "林澈 · 产品设计师"
            minutes, second = divmod(seconds + offset, 60)
            manuscript.extend([f"**{speaker}　{minutes:02d}:{second:02d}**",
                               quote if index == 1 else en, f"> {zh}"])
    header = [
        "---", 'kind: "播客"', 'source: "造物者访谈"', '播出: 2026-12-17', '时长: "54:28"',
        'audio_file: "attachments/fixture.wav"',
        'spark_id: "17bba0f9-b394-4aa0-bfa1-c06d8fcde128"',
        f'spark_transcript: "{attachment}"', "spark_chapter_times: " + json.dumps(times),
        "---", "", f"# {title}",
    ]
    # 54:28 的静音 PCM，仅供使用本地播放器的真实加载路径。
    with (folder / "attachments/fixture.wav").open("xb") as stream, wave.open(stream, "wb") as audio:
        audio.setparams((1, 1, 8000, 0, "NONE", "not compressed"))
        silence = bytes([128]) * 8000
        for _ in range(54 * 60 + 28):
            audio.writeframesraw(silence)
    for file, contents in ((folder / attachment, raw),
                           (folder / "20261217_造物者访谈第128期.md", "\n\n".join(
                               ["\n".join(header), *summary, *manuscript]) + "\n")):
        with file.open("x", encoding="utf-8") as stream:
            stream.write(contents)
    return {"prototypePath": (folder / "20261217_造物者访谈第128期.md").relative_to(library).as_posix(),
            "quote": quote, "translation": translation, "chapter": chapters[2]}


def verify_images(root, scenes_by_sample=SCENES, scale=1):
    digests = set()
    for sample, scenes in scenes_by_sample.items():
        for palette in PALETTES:
            for width, height in SIZES:
                for scene in scenes:
                    file = root / f"{sample}-{palette}-{scene}-{width}x{height}.png"
                    data = file.read_bytes()
                    if (len(data) < 10000 or data[:16] != b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR"
                            or struct.unpack(">II", data[16:24]) != (width * scale, height * scale)):
                        raise ValueError(f"窗口截图尺寸或格式错误 {file.name}")
                    digest = hashlib.sha256(data).digest()
                    if digest in digests:
                        raise ValueError(f"窗口截图重复 {file.name}")
                    digests.add(digest)
    print(f"已核对 {len(digests)} 张实窗截图，目录 {root}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prepare-only", action="store_true", help="只准备临时验收样本")
    parser.add_argument("--isolated-sample", action="store_true", help="从已隔离的本机 sample 副本取样")
    parser.add_argument("--a16z", action="store_true", help="验收真实 a16z 旧稿的四场景与 2 倍实窗截图")
    parser.add_argument("--sample-copy", type=Path, help="位于 /private/tmp 下的 test_valut 副本")
    args = parser.parse_args()
    if args.a16z != bool(args.sample_copy):
        parser.error("--a16z 与 --sample-copy 必须同时指定")
    if args.a16z and args.isolated_sample:
        parser.error("--a16z 从当前项目的隔离副本 test_valut 取样，请单独使用")
    root = Path(tempfile.mkdtemp(dir="/private/tmp", prefix="spark-podcast-"))
    print(root, flush=True)
    library = root / "test_valut"
    if args.a16z:
        copy_a16z(library, args.sample_copy)
    else:
        source = PROJECT / (".local/library.Jz7vHw/sample" if args.isolated_sample else "test_valut")
        copy_sample(source, library)
        with (root / "fixture.json").open("x", encoding="utf-8") as stream:
            json.dump(prototype_fixture(library), stream, ensure_ascii=False)
    if args.prepare_only:
        return

    build = ["swift", "build", "--package-path", str(PROJECT / "clients/apple/macOS"),
             "--scratch-path", str(PROJECT / ".local/podcast-audit/build"), "-Xswiftc", "-DSPARK_PODCAST_AUDIT"]
    # 阻断 IP 网络，保留本机窗口服务与 WebKit 所需的进程间通信。
    offline = ["/usr/bin/sandbox-exec", "-p",
               '(version 1) (allow default) (deny network* (remote ip))']
    subprocess.run(build, check=True)
    binary = Path(subprocess.check_output(build + ["--show-bin-path"], text=True).strip())
    contents = root / "Spark Podcast Audit.app/Contents"
    executable = contents / "MacOS/SparkMac"
    executable.parent.mkdir(parents=True)
    shutil.copy2(binary / "SparkMac", executable)
    shutil.copytree(binary / "SparkMac_SparkMac.bundle", contents / "Resources/SparkMac_SparkMac.bundle")
    with (contents / "Info.plist").open("xb") as stream:
        plistlib.dump(dict(CFBundleIdentifier="local.spark2.podcastaudit", CFBundleExecutable="SparkMac",
                           CFBundleName="Spark Podcast Audit", CFBundlePackageType="APPL",
                           NSHighResolutionCapable=True), stream)
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", contents.parent], check=True)
    env = dict(HOME=str(root), CFFIXED_USER_HOME=str(root), TMPDIR=str(root) + "/",
               SPARK_NO_BROWSER="1", PATH=os.defpath)
    if args.a16z:
        env["SPARK_PODCAST_A16Z"] = "1"
    subprocess.run(offline + [str(executable)], cwd=root, env=env, check=True, timeout=240)
    if args.a16z:
        verify_images(root, A16Z_SCENES, scale=2)
    else:
        verify_images(root)


if __name__ == "__main__":
    main()
