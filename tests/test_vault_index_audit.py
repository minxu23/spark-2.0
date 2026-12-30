"""Synthetic-only checks for the read-only vault health tool."""
from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import runpy
import tempfile
import unittest

tool = runpy.run_path(str(Path(__file__).resolve().parents[1] / "tools" / "audit-vault-index.py"))


class AuditTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve() / "vault"
        self.root.mkdir()

    def put(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(text if isinstance(text, bytes) else text.encode())

    def test_index_paths_and_private_boundaries(self):
        self.put("index.md", """# Index
## 阅读
[[#阅读]] [[资料/来源|别名]] [[重名]] [[缺失]]
[检索](obsidian://search?query=path%3A%22%E8%B5%84%E6%96%99%22)
~~~md
[[代码示例]]
~~~
""")
        for name in ["a/重名.md", "b/重名.md", "资料/来源.md", ".hidden/秘密.md",
                     "保险箱/秘密.md", "回收站/a.md", "废纸篓/a.md", ".d.md"]:
            self.put(name, "私人内容")
        (self.root / "shortcut.md").symlink_to(self.root / "保险箱/秘密.md")
        (self.root / "linked").symlink_to(self.root / "保险箱")
        original = (self.root / "index.md").read_bytes()
        scan = tool["audit"](self.root)
        self.assertEqual(scan["counts"]["md"], 4)
        self.assertEqual(scan["index"]["links"],
                         dict(self=1, resolved=1, ambiguous=1, unresolved=1, search=1))
        for word in ["私人内容", "来源", "秘密", str(self.root)]:
            self.assertNotIn(word, json.dumps(scan, ensure_ascii=False))
        self.assertEqual(original, (self.root / "index.md").read_bytes())

    def test_health_and_delta(self):
        self.put("index.md", "[[bad]] [[#absent]] [find](obsidian://search?query=path%3A%22missing%22)")
        self.put("bad.md", "old")
        self.put("change.md", "a")
        self.put("empty.md", "---\r\ntags: []\r\n---\r\n")
        old = tool["audit"](self.root)
        self.put("bad.md", "a\0b\x01")
        self.put("change.md", "b")
        self.put("new.markdown", "b")
        self.put("invalid.md", b"\xff\xff")
        new = tool["audit"](self.root)
        report = tool["summary"](new, old)
        self.assertEqual(report["change"], dict(newPaths=2, missingPaths=0, bodyChanged=1, becameUnreadable=1))
        self.assertEqual(report["home"]["unreadableMarkdown"], 1)
        self.assertEqual(report["home"]["links"]["checkHeading"], 1)
        self.assertEqual(report["home"]["links"]["missingSearchPath"], 1)
        for error in ("encoding", "nul", "empty"):
            self.assertEqual(report["markdown"][error], 1)
        self.assertEqual(report["filesToCheckByReason"]["sameBody"], 2)

    def test_opt_in_links_do_not_contain_body(self):
        self.put("a/b #1.md", "test private body \ufffd")
        paths = {}
        result = tool["audit"](self.root, local_paths=paths)
        out = io.StringIO()
        with redirect_stdout(out):
            tool["local_sheet"](self.root, result, paths)
        self.assertIn("file=a%2Fb%20%231.md", out.getvalue())
        self.assertNotIn("private body", out.getvalue())

    def test_root_symlink_is_rejected(self):
        link = self.root.parent / "vault-link"
        link.symlink_to(self.root)
        with self.assertRaises(ValueError):
            tool["audit"](link)

    def test_manuscript_check_uses_metadata_only(self):
        self.put("Spark/论文/attachments/a.pdf", b"no PDF decoder needed")
        self.put("Spark/论文/a.md", '---\npdf: "attachments/a.pdf"\n---\n## 摘要\n\n导读\n## 正文\n\nx\0y')
        self.put("Spark/论文/b.md", "---\npdf: attachments/b.pdf\n---\n## 第 1 页\n\nabc")
        self.put("Spark/论文/c.md", "---\npdf: attachments/c.pdf\n---\n未识别到文本层，请阅读 PDF 原件。")
        result = tool["summary"](tool["audit"](self.root))
        self.assertEqual(result["papers"], dict(manuscripts=3, linkedPDFs=1, withBody=2,
                                                withGuide=1, rawReadIssue=1))
        self.assertEqual(result["filesToCheckByReason"]["checkOriginal"], 2)
        self.assertEqual(result["filesToCheckByReason"]["checkManuscript"], 1)


if __name__ == "__main__":
    unittest.main()
