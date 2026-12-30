"""Run with SPARK_NO_BROWSER=1 python3 -B -m unittest discover -s tests/integration -p test_migrate_legacy_library.py"""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[2] / "tools/migrate_legacy_library.py"
spec = importlib.util.spec_from_file_location("migration", SCRIPT)
migration = importlib.util.module_from_spec(spec)
spec.loader.exec_module(migration)


def put(root, name, data):
    path = root / name
    path.parent.mkdir(exist_ok=True, parents=True)
    path.write_bytes(data if isinstance(data, bytes) else data.encode())
    return path


def snapshot(root):
    return {str(p.relative_to(root)): (p.stat().st_ino, p.stat().st_mtime_ns,
            hashlib.sha256(p.read_bytes()).hexdigest() if p.is_file() else None)
            for p in root.rglob("*")}


class MigrationTests(unittest.TestCase):
    def setUp(self):
        # Leave synthetic fixtures in the temporary area for inspection.
        self.base = Path(tempfile.mkdtemp(prefix="spark-p2-"))
        self.src = self.base / "source"
        self.dst = self.base / "copy"
        self.note = put(self.src, "笔记/20241231_读书.md", "==同句==[^1][^2]\r\n[^1]: 甲\r\n[^2]: 乙")

    def test_unresolved_links_explain_source_evidence_without_retargeting(self):
        put(self.src, "播客/节目/20250101_例.md",
            '---\n节目: "[[My%20Show|节目]]"\n---\n[[My Show]] [外链](https://example.org) [旧](原链接) '
            '![缺](missing.jpg) [文](missing.md) ![异址](wrong/same.png) [[旧目录/文章]] [普通](旧目录/文章)')
        put(self.src, '剪藏/2025/文章.md', '不能自动重定向')
        put(self.src, "剪藏/attachments/same.png", b"do not guess")
        report = self.copy()
        details = report["unresolved_link_details"]
        self.assertEqual([[d["document"], d["target"]] for d in details], report["unresolved_links"])
        self.assertEqual(report["unresolved_link_counts"], dict(show_metadata=1, needs_review=2,
                         placeholder=1, source_image_absent=1, source_document_absent=1, same_name_elsewhere=2))
        self.assertFalse(report["mirrors"])

    def copy(self, source=None, dest=None):
        source = source or self.src
        expected = migration.migrate(source)["source_sha256"]
        return migration.migrate(source, dest or self.dst, expected)

    def preview_blocked(self):
        with self.assertRaises((ValueError, OSError)):
            migration.migrate(self.src)
        self.assertFalse(self.dst.exists())

    def blocked(self):
        expect = migration.migrate(self.src)["source_sha256"]
        with self.assertRaises((ValueError, OSError)) as error:
            migration.migrate(self.src, self.dst, expect)
        self.assertNotIn("--expect", str(error.exception))
        self.assertFalse(self.dst.exists())

    def test_bom_crlf_quoted_metadata_and_notes_roundtrip(self):
        raw = ("\ufeff---\r\ntitle: '甲''乙'  \r\ndate: 2025-03-01\r\n---\r\n"
               "==引文==[^1]\r\n[^1]: 备注").encode()
        put(self.src, "笔记/旧.md", raw)
        self.copy()
        data = (self.dst / "随手记/2025/20250301_甲'乙.md").read_bytes()
        self.assertEqual(data, raw)
        self.assertEqual(migration.metadata(data.decode())["title"], "甲'乙")

    def test_long_unicode_title_retry_and_collision(self):
        title = "文" * 71 + "😀-　" + "长" * 100
        text = f"---\ntitle: {title}  \ndate: 2025-03-01\n---\n正文"
        original = put(self.src, "笔记/原.md", text)
        target = "随手记/2025/20250301_" + "文" * 71 + "😀.md"
        for _ in range(2):
            self.assertEqual(migration.destination("笔记/原.md", text), target)
        put(self.src, "笔记/另.md", text + "另")
        self.preview_blocked()
        self.assertEqual(original.read_text(), text)

    def test_moved_images_with_parenthesized_titles_and_spaces(self):
        put(self.src, "剪藏/20260302_图.md",
            '![图](attachments/a%20b.png (说明))\n![图](<attachments/中 文.png> "说明")')
        for name in ["a b.png", "中 文.png"]:
            put(self.src, "剪藏/attachments/" + name, name.encode())
        report = self.copy()
        self.assertEqual(report["unresolved_links"], [])
        for name in ["a b.png", "中 文.png"]:
            self.assertEqual((self.dst / "剪藏/2026/attachments" / name).read_bytes(), name.encode())

    def test_moved_attachments_decode_once(self):
        put(self.src, "论文/20250301_图.md",
            "![](attachments/a%20b.png) ![](attachments/%25FF.png) ![](attachments/中文.png)")
        files = {"a b.png": b"space", "%FF.png": b"literal", "中文.png": b"utf8"}
        for name, data in files.items():
            put(self.src, "论文/attachments/" + name, data)
        self.copy()
        for name, data in files.items():
            self.assertEqual((self.dst / "论文/2025/attachments" / name).read_bytes(), data)

    def test_four_drafts_then_missing_english(self):
        fields = ["relative_path", "note_relative_path", "speech_relative_path", "speech_en_relative_path"]
        entry = {field: f"{i}.md" for i, field in enumerate(fields)}
        put(self.src, "播客/节目/.manifest.json", json.dumps({"entries": {"a": entry}}))
        for field, path in entry.items():
            put(self.src, "播客/节目/" + path, field)
        self.copy()
        for field, path in entry.items():
            self.assertEqual((self.dst / "播客/节目" / path).read_text(), field)
        (self.src / "播客/节目/3.md").rename(self.src / "播客/节目/移走.md")
        missing = migration.migrate(self.src)["missing_manifest_refs"]
        self.assertEqual([item["field"] for item in missing], ["speech_en_relative_path"])

    def test_expect_required_api_and_cli(self):
        for expect in (None, "", "xxx", 123):
            with self.subTest(expect=expect), self.assertRaisesRegex(ValueError, "--expect"):
                migration.migrate(self.src, self.dst, expect)
        for args in ([], ["--expect", "0" * 64]):
            result = subprocess.run([sys.executable, "-B", SCRIPT, self.src, "--copy", self.dst, *args],
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("源与预览不一致" if args else "--expect", result.stderr)
        self.assertEqual(list(self.base.iterdir()), [self.src])

    def test_indented_crlf_reference_and_speaker(self):
        text = "  [a]: <a b.pdf>\r\n[主持人]: Hello\r\n[Host]: Hello\r\n[Guest]: memo\r\n[link][Guest]"
        self.assertEqual(list(migration.links(text)), [("a b.pdf", False), ("memo", False)])

    def test_transcript_and_fences_preserve_real_references(self):
        body = """[Host]: Here is [one](real.md).
[Guest]: [applause]
````html
```
<video src="intro.mp4">
````
~~~
![](sample.jpg)
~~~
[ref]: <attachments/a b.jpg> "title"
[other]: missing.md
节目: "[[节目名]]"
"""
        path = put(self.src, "播客/节目名/集.md", body)
        report = self.copy()
        self.assertEqual(report["unresolved_links"], [
            ["播客/节目名/集.md", target]
            for target in ("real.md", "attachments/a b.jpg", "missing.md", "节目名")])
        self.assertEqual((self.dst / path.relative_to(self.src)).read_text(), body)

    def test_transcript_in_frontmatter(self):
        name = "attachments/" + "a" * 64 + ".spark.vtt"
        put(self.src, "笔记/" + name, "字幕")
        put(self.src, "笔记/20241231_读书.md",
            '---\nspark_transcript: "' + name.replace("/", "\\/") + '"\nspark_transcript_sha256: abc\n---\n')
        r = self.copy()
        self.assertEqual(r["links_checked"], 1)
        self.assertFalse(r["unresolved_links"])
        self.assertEqual((self.dst / "随手记/2024" / name).read_text(), "字幕")

    def test_missing_transcript(self):
        put(self.src, "播客/集.md", '---\nspark_transcript: "attachments/missing.vtt"\n---')
        self.assertEqual(migration.migrate(self.src)["unresolved_links"],
                         [["播客/集.md", "attachments/missing.vtt"]])

    def test_hidden_directory_and_trash(self):
        for i, name in enumerate(["废纸篓", "保险箱", "回收站", ".secret", ".manifest.json", ".Trash"]):
            root = self.base / str(i)
            put(root, "笔记/20250501_乙.md", "文稿")
            put(root, "笔记/" + name + "/private.md", "私密")
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, "受保护"):
                migration.migrate(root)

    def test_finder_metadata_excluded(self):
        put(self.src, ".DS_Store", "Finder")
        put(self.src, "笔记/.DS_Store", "Finder")
        self.assertEqual(self.copy()["files"], 1)
        self.assertFalse(list(self.dst.rglob(".DS_Store")))

    def test_hidden_files_and_allowed_sidecars(self):
        for name in (".manifest.json", ".tags.json", ".remarks.json"):
            put(self.src, "笔记/" + name, "{}")
        self.assertEqual(self.copy()["files"], 4)
        for i, name in enumerate([".credentials", ".tags.json.bak", ".private.md"]):
            root = self.base / str(i)
            put(root, "笔记/20250501_乙.md", "文稿")
            put(root, "笔记/" + name, "私密")
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, "受保护"):
                migration.migrate(root)

    def test_hidden_ancestor_and_protected_output(self):
        for part in [".private", "废纸篓"]:
            root = self.base / part / "Spark"
            put(root, "笔记/20250501_乙.md", "文稿")
            with self.assertRaises(ValueError):
                migration.migrate(root)
            with self.assertRaises(ValueError):
                self.copy(dest=root.parent / "copy")

    @unittest.skipUnless(hasattr(os, "chflags"), "macOS hidden flag")
    def test_finder_hidden_flag(self):
        import stat
        os.chflags(self.note, stat.UF_HIDDEN)
        self.preview_blocked()

    def test_stage_directory_swapped_after_mkdir(self):
        outside = self.base / "outside"
        outside.mkdir()
        mkdir = os.mkdir

        def swap(path, *args, **kwargs):
            mkdir(path, *args, **kwargs)
            if path == "2024":
                fd = kwargs["dir_fd"]
                os.rename(path, "original", src_dir_fd=fd, dst_dir_fd=fd)
                os.symlink(outside, path, dir_fd=fd)

        with patch.object(os, "mkdir", swap):
            self.blocked()
        self.assertFalse(list(outside.iterdir()))

    def test_stage_root_swapped_before_generate(self):
        generate = migration.generate
        outside = self.base / "outside"
        outside.mkdir()

        def swap(root, stage, *args):
            path = self.base / stage.name
            path.rename(self.base / "original")
            path.symlink_to(outside)
            generate(root, stage, *args)

        with patch.object(migration, "generate", swap):
            self.blocked()
        self.assertFalse(list(outside.iterdir()))

    def test_swap_or_corruption_after_verification(self):
        publish = migration.publish
        outside = put(self.base, "outside", "私密")
        for mode in ("symlink", "overwrite", "extra", "report"):
            def swap(parent, stage, final):
                path = self.base / stage.name / "随手记/2024" / self.note.name
                if mode == "symlink":
                    path.rename(self.base / "saved")
                    path.symlink_to(outside)
                elif mode == "overwrite":
                    path.write_text("修改")
                elif mode == "report":
                    (self.base / stage.name / ".migration/report.json").write_text("{}")
                else:
                    path.with_name("extra").write_text("附加")
                publish(parent, stage, final)

            with self.subTest(mode=mode), patch.object(migration, "publish", swap):
                self.blocked()
        self.assertEqual(outside.read_text(), "私密")

    def test_substitution_between_last_check_and_rename(self):
        original = migration.Stage.recheck
        saved = self.base / "saved"

        def race(parent, stage, final):
            def swap(instance):
                original(instance)
                path = self.base / instance.name
                path.rename(saved)
                put(path, "unknown", "保留")
            with patch.object(migration.Stage, "recheck", swap):
                publish(parent, stage, final)

        publish = migration.publish
        with patch.object(migration, "publish", race), self.assertRaises(ValueError):
            self.copy()
        self.assertEqual((self.dst / "unknown").read_text(), "保留")
        self.assertFalse((saved / ".migration/report.json").exists())

    def test_changes_after_rename(self):
        publish = migration.publish
        for mode in ("root", "content", "extra", "report"):
            dest = self.base / mode

            def race(parent, stage, final):
                publish(parent, stage, final)
                if mode == "root":
                    dest.rename(self.base / "original")
                    dest.symlink_to(self.base / "original", target_is_directory=True)
                elif mode == "content":
                    note = dest / "随手记/2024" / self.note.name
                    note.write_bytes(b"x" * note.stat().st_size)
                else:
                    put(dest, ".migration/report.json" if mode == "report" else "unknown", "保留")

            with self.subTest(mode=mode), patch.object(migration, "publish", race):
                with self.assertRaises((ValueError, OSError)):
                    self.copy(dest=dest)
                if mode == "report":
                    self.assertEqual((dest / ".migration/report.json").read_text(), "保留")
                else:
                    self.assertFalse((dest / ".migration/report.json").exists())
                if mode == "extra":
                    self.assertEqual((dest / "unknown").read_text(), "保留")
                if mode == "root":
                    self.assertTrue(dest.is_symlink())

    def test_cli_preview_then_verified_copy(self):
        for i in range(9):
            put(self.src, f"信息/{i:040x}.md", '---\npublished: "2026-12-16T11:50:25Z"\n'
                f'title: "题目{i}"\nsource: "AI Insider"\n---\n==原文==[^1]\n[^1]: 批注')
        put(self.src, "信息/原来源/20200101_早期.md", "旧")
        put(self.src, "剪藏/20251201_甲.md", "![图](attachments/a%20b.jpg#foo)\n![[attachments/a b.jpg|200]]")
        put(self.src, "剪藏/attachments/a b.jpg", b"\xff\x00")
        put(self.src, "论文/20231101_论文.md", '---\npdf: "attachments/doc.pdf"\n---\n')
        put(self.src, "论文/attachments/doc.pdf", b"%PDF-test")
        put(self.src, "会议/场次/.manifest.json", '{"entries":{}}')
        put(self.src, "会议/场次/transcripts/原文.md", "[小结](../小结.md)")
        put(self.src, "会议/场次/小结.md", "[原文](transcripts/原文.md)")
        put(self.src, "播客/节目/notes/整理.md", "正文")
        before = snapshot(self.src)

        def run(*args):
            return subprocess.run([sys.executable, "-B", SCRIPT, self.src, *args],
                                  capture_output=True, check=True)
        preview = json.loads(run().stdout)
        self.assertEqual(preview["status"], "preview")
        self.assertEqual(list(self.base.iterdir()), [self.src])
        self.assertEqual(preview["moved"], 12)
        report = json.loads(run("--copy", self.dst, "--expect", preview["source_sha256"]).stdout)
        self.assertEqual(report, json.loads((self.dst / ".migration/report.json").read_bytes()))
        self.assertEqual(report["status"], "verified")
        self.assertEqual(report["unresolved_links"], [])
        self.assertEqual(report["links_checked"], 5)
        self.assertEqual(report["manifests"], 1)
        self.assertEqual(snapshot(self.src), before)
        for old, new in report["paths"].items():
            self.assertEqual((self.dst / new).read_bytes(), (self.src / old).read_bytes())
            self.assertFalse((self.dst / new).samefile(self.src / old))
        for i in range(9):
            self.assertTrue((self.dst / f"信息/AI Insider/20261216_题目{i}.md").exists())
        for name in ["剪藏/2025/attachments/a b.jpg", "论文/2023/attachments/doc.pdf",
                     "随手记/2024/20241231_读书.md", "会议/场次/transcripts/原文.md"]:
            self.assertTrue((self.dst / name).is_file())

    def test_outer_history_and_legacy_prefix(self):
        outer = self.base / "outer"
        put(outer, "Spark/笔记/20241231_读书.md", "文稿")
        put(outer, "Spark/信息/来源/20241231_内容.md", "内容")
        put(outer, "output/旧/.manifest.json", "{}")
        positions = '{"docs":[{"path":"笔记/20241231_读书.md","spots":{"a":2}}]}'
        put(outer, "reading-positions.json", positions)
        put(outer, "reading-log.jsonl", '{"path":"Spark/信息跟进/来源/20241231_内容.md","at":123}\n')
        result = self.copy(outer)
        self.assertFalse(result["unresolved_history"])
        self.assertEqual((self.dst / "reading-positions.json").read_text(), positions)
        history = self.dst / ".migration/history"
        self.assertEqual(json.loads((history / "reading-positions.json").read_bytes())["docs"],
                         [{"path": "Spark/随手记/2024/20241231_读书.md", "spots": {"a": 2}}])
        self.assertEqual(json.loads((history / "reading-log.jsonl").read_bytes())["path"],
                         "Spark/信息/来源/20241231_内容.md")

    def test_mixed_layout_preserves_distinct_sources_and_ambiguous_alias(self):
        put(self.src, "同名/.manifest.json", json.dumps({
            "content_type": "series", "entries": {"a": {"relative_path": "稿.md"}}}))
        names = ["同名/稿.md", "播客/同名/稿.md", "会议/同名/稿.md",
                 "信息/论文/文章.md", "信息跟进/旧源/文章.md"]
        for name in names:
            put(self.src, name, name)
        put(self.src, "reading-log.jsonl", '{"path":"同名/稿.md","at":1}')
        report = self.copy()
        self.assertEqual(report["unresolved_history"], ["同名/稿.md"])
        for name in names:
            self.assertEqual((self.dst / name).read_text(), name)

    def test_unrecognized_folder_and_unverified_series_rejected(self):
        put(self.src, "其他/无关.md", "无关")
        self.preview_blocked()
        put(self.src, "其他/.manifest.json", json.dumps({
            "content_type": "series", "entries": {"a": {"relative_path": "缺失.md"}}}))
        self.preview_blocked()

    def test_ambiguous_history_not_guessed(self):
        for folder in ("播客", "会议"):
            put(self.src, folder + "/同名/稿.md", "文")
        put(self.src, "reading-log.jsonl", '{"path":"同名/稿.md","at":1}')
        r = migration.migrate(self.src)
        self.assertIn("同名/稿.md", r["ambiguous"])
        self.assertEqual(r["unresolved_history"], ["同名/稿.md"])

    def test_new_broken_link_blocks_existing_missing_is_reported(self):
        put(self.src, "论文/20250501_乙.md", "![缺](attachments/缺.png)")
        self.assertEqual(len(migration.migrate(self.src)["unresolved_links"]), 1)
        put(self.src, "报告/甲.md", "[文章](../笔记/20241231_读书.md#定位)")
        self.preview_blocked()

    def test_stale_preview(self):
        old = migration.migrate(self.src)["source_sha256"]
        self.note.write_text("修改")
        with self.assertRaises(ValueError):
            migration.migrate(self.src, self.dst, old)
        self.assertFalse(self.dst.exists())

    def test_changed_source_during_copy(self):
        generate = migration.generate

        def changed(*args):
            self.note.write_text("模拟另一进程写入")
            generate(*args)
        with patch.object(migration, "generate", changed):
            self.blocked()

    def test_copy_corruption(self):
        digest = migration.digest

        def damaged(stream, outputs=()):
            result = digest(stream, outputs)
            for handle in outputs:
                handle.write(b"!")
            return result
        with patch.object(migration, "digest", damaged):
            self.blocked()

    def test_racing_empty_target(self):
        publish = migration.publish

        def race(*args):
            self.dst.mkdir()
            publish(*args)
        with patch.object(migration, "publish", race), self.assertRaises(OSError):
            self.copy()
        self.assertEqual(list(self.dst.iterdir()), [])

    def test_no_overwrite_or_nested_destination(self):
        put(self.dst, "keep", "原件")
        for path in [self.dst, self.src, self.src / "new"]:
            with self.assertRaises(ValueError):
                self.copy(dest=path)
        self.assertEqual((self.dst / "keep").read_text(), "原件")
        self.assertFalse((self.src / "new").exists())

    def test_symlinks(self):
        (self.src / "剪藏").symlink_to(self.base)
        self.preview_blocked()

    def test_hardlinks(self):
        os.link(self.note, self.base / "elsewhere")
        self.preview_blocked()

    def test_unicode_case_conflict(self):
        put(self.src, "笔记/20240101_É.md", "1")
        put(self.src, "随手记/2024/20240101_e\u0301.md", "2")
        self.preview_blocked()

    def test_manifest_single_and_companion_protection(self):
        manifest = {"entries": {
            "drafts": {"relative_path": "原文.md", "speech_relative_path": "整理稿.md"},
            "single": {"relative_path": "20241231_读书.md"}}}
        raw = json.dumps(manifest)
        put(self.src, "笔记/.manifest.json", raw)
        put(self.src, "笔记/原文.md", "原文")
        put(self.src, "笔记/整理稿.md", "整理稿")
        r = self.copy()
        self.assertEqual(len(r["protected_drafts"]), 3)
        self.assertEqual((self.dst / "笔记/.manifest.json").read_text(), raw)
        self.assertEqual(r["manifest_redirects"], {})
        self.assertEqual((self.dst / "笔记" / self.note.name).read_bytes(), self.note.read_bytes())

    def test_missing_manifest_ref_and_shadow(self):
        put(self.src, "笔记/.manifest.json", json.dumps({"entries": {
            "id": {"relative_path": self.note.name, "speech_relative_path": "缺稿.md"}}}))
        report = self.copy()
        self.assertEqual(report["missing_manifest_refs"], [
            dict(manifest="笔记/.manifest.json", entry="id", field="speech_relative_path", path="笔记/缺稿.md")])
        put(self.src, "随手记/.manifest.json", json.dumps({"entries": {
            "id": {"relative_path": "2025/20250101_甲.md"}}}))
        put(self.src, "笔记/20250101_甲.md", "甲")
        with self.assertRaisesRegex(ValueError, "误指"):
            migration.migrate(self.src)

    def test_manifest_escape(self):
        put(self.src, "笔记/.manifest.json", '{"entries":{"x":{"relative_path":"../../other.md"}}}')
        self.preview_blocked()

    def test_attachment_shadow(self):
        put(self.src, "剪藏/20260101_图.md", "![图](attachments/file.png)")
        put(self.src, "剪藏/attachments/file.png", b"1")
        put(self.src, "剪藏/2026/attachments/file.png", b"2")
        self.preview_blocked()

    def test_destination_symlink_ancestor_points_outside(self):
        outside = self.base / "outside"
        (outside / "parent").mkdir(parents=True)
        alias = self.base / "alias"
        alias.symlink_to(outside)
        with self.assertRaisesRegex(ValueError, "符号链接"):
            self.copy(dest=alias / "parent/copy")
        self.assertFalse(list((outside / "parent").iterdir()))

    def test_destination_symlink_parent_points_inside(self):
        link = self.base / "alias"
        link.symlink_to(self.src)
        with self.assertRaises(ValueError):
            self.copy(dest=link / "nested")
        self.assertFalse((self.src / "nested").exists())

    def test_invalid_date(self):
        put(self.src, "信息/abc.md", "---\nsource: a\ntitle: b\npublished: 2025-02-29\n---")
        self.preview_blocked()

    def test_missing_metadata(self):
        put(self.src, "信息/abc.md", "缺失字段")
        self.preview_blocked()

    def test_malicious_title_conflict(self):
        for n in ["a", "b"]:
            put(self.src, f"信息/{n}.md", "---\nsource: ../../来源\ntitle: /同题\npublished: 20250101\n---")
        self.preview_blocked()


if __name__ == "__main__":
    unittest.main()
