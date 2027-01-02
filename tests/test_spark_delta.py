"""Run with python3 -m unittest discover -s tests -p test_spark_delta.py."""

import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from tools.spark_delta.markdown import (
    digest,
    front,
    stable_id,
)
from tools.spark_delta.run import conflict_list, links, rollback, run
from tools.spark_delta.store import ROOTS, initialize, scan

URL = "https://www.youtube.com/watch?v=abcdefghijk"
NOTES = "Spark/播客/访谈/notes/20260102 草原.md"
SPEECH = "Spark/播客/访谈/speech/20260102_草原.md"
CAP = "Spark/播客/访谈/transcripts/20260102_草原.md"
DOC = "播客/单集收录/2026/20260102 访谈 · 草原.md"
UID = stable_id(NOTES)


def put(root, p, s):
    f = root / p
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_text(s)


def episode():
    return {
        NOTES: f'---\n节目: "访谈"\n链接: "{URL}"\n播出: 2026-01-02\n---\n# 草原\n\n### 本期要点\n\n旧摘要\n',
        SPEECH: f"# 草原\n\n- 链接：{URL}\n- 播出时间：2026-01-02\n\n## 演讲稿\n\n第一段\n\n第二段\n",
        CAP: f"# 草原\n\n- 链接：{URL}\n- 播出时间：2026-01-02\n\n## 文字记录\n\n[00:01] 字幕原话\n",
    }


def v2():
    return (
        f'---\nspark_id: {UID}\ntitle: "草原"\nkind: "播客"\nsource: "访谈"\n'
        f'url: "{URL}"\n资料分类: "访谈与对谈"\n资料体检: "可用"\n收录方式: "单集收录"\n'
        "---\n\n# 草原\n\n## 本期要点\n\n旧摘要\n\n## 整理稿\n\n第一段\n\n第二段\n"
    )


class Migration(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        root = Path(self.temp.name).resolve()
        self.old, self.new, self.state = root / "old", root / "new", root / "db"
        for r in ROOTS:
            (self.old / r).mkdir(parents=True)
        self.new.mkdir()
        self.old_data = episode()
        for p in (NOTES, SPEECH):
            put(self.old, p, self.old_data[p])
        put(self.new, DOC, v2())
        records = root / "records"
        r = records / "当前迁移记录"
        put(
            records,
            "inventory.json",
            json.dumps({p: [0, 0, 0, h] for p, h in scan(self.old, True).items()}),
        )
        put(r, "library-mapped.json", json.dumps({NOTES: DOC, SPEECH: DOC}))
        put(r, "library-assets.json", "{}")
        put(r, "verified.json", json.dumps(scan(self.new)))
        put(r, "library-manifest.json", json.dumps({DOC: {"h": {"spark_id": UID}}}))
        initialize(self.old, self.new, self.state, records)

    def apply(self):
        return run(self.state, run(self.state)["preview"])

    def test_noop(self):
        self.assertEqual(self.apply()["batch"], None)
        self.assertEqual(self.apply()["files_written"], 0)

    def test_links_name_the_article_of_every_old_text(self):
        out = self.state.parent / "library-links.json"
        before = scan(self.old, True), scan(self.new)
        self.assertEqual(links(self.state, out)["texts"], 2)
        data = json.loads(out.read_text())
        self.assertEqual(data["numbers"], {NOTES: UID, SPEECH: UID})
        self.assertEqual((data["from"], data["to"]), (str(self.old), str(self.new)))
        self.assertEqual(data["skipped"], [])
        self.assertEqual(before, (scan(self.old, True), scan(self.new)))
        # A list that was made too early would leave the new texts behind.
        put(self.old, CAP, self.old_data[CAP])
        with self.assertRaises(ValueError):
            links(self.state, out)
        self.apply()
        self.assertEqual(links(self.state, out)["texts"], 3)
        self.assertEqual(json.loads(out.read_text())["numbers"][CAP], UID)
        with self.assertRaises(ValueError):
            links(self.state, self.new / "links.json")

    def test_an_episode_of_2_0_comes_over_whole(self):
        uid, folder = "bbbaf139-f366-4ba6-a2c1-770c9d079953", "Spark/播客/新节目/transcripts/"
        text = (
            f'---\nspark_subtitles: true\nspark_transcript: "attachments/abc.vtt"\nspark_edition: podcast-v1\n'
            f'spark_subscription_key: {"a" * 64}\nspark_id: {uid}\npublished: "2027-01-01T16:00:13+00:00"\n'
            'title: "合成一期"\nkind: "播客"\nsource: "新节目"\nurl: "https://www.youtube.com/watch?v=zbcdefghijk"\n---\n\n'
            "# 合成一期\n\n## 合成要点\n\n- 一\n\n## 整理稿\n\n正文\n\n[原文](<https://www.youtube.com/watch?v=zbcdefghijk>)\n"
        )
        put(self.old, folder + "20270102 合成一期.md", text)
        put(self.old, folder + "attachments/abc.vtt", "WEBVTT\n")
        result = self.apply()
        self.assertEqual((result["added"], result["attachments"]), (1, 1))
        self.assertEqual(result.get("pending", 0), 0)
        f = self.new / "播客/新节目/20270102 合成一期.md"
        h, _, body = front(f.read_text())
        before, _, old_body = front(text)
        self.assertEqual(body, old_body)
        self.assertEqual({k: h[k] for k in before}, before)
        self.assertEqual((h["资料分类"], h["资料体检"]), ("播客节目", "可用"))
        self.assertEqual((f.parent / h["spark_transcript"]).read_text(), "WEBVTT\n")
        self.assertEqual(self.apply()["files_written"], 0)
        out = self.state.parent / "library-links.json"
        links(self.state, out)
        self.assertEqual(json.loads(out.read_text())["numbers"][folder + "20270102 合成一期.md"], uid)
        rollback(self.state, result["batch"])
        self.assertFalse(f.exists())

    def test_an_episode_stays_apart_from_the_letter_of_the_same_day(self):
        head = 'title: "合成来信"\npublished: 2027-01-01\nurl: "https://letter.example/p/one"\nsource: "合成来信社"\n'
        put(self.old, "Spark/信息/合成来信社/20270101_合成来信.md", f"---\n{head}kind: 信息\n---\n\n# 合成来信\n\n来信的正文。\n")
        self.assertEqual(self.apply()["added"], 1)
        uid = "a0409f6b-21cc-4d97-b797-aca6a60e9c8e"
        put(
            self.old,
            "Spark/播客/合成来信社/transcripts/20270101 合成来信.md",
            f"---\nspark_rss_link: true\nspark_subscription_key: {'b' * 64}\nspark_id: {uid}\n{head}kind: 播客\n---\n\n# 合成来信\n\n节目说明。\n",
        )
        result = self.apply()
        self.assertEqual((result["added"], result.get("pending", 0)), (1, 0))
        self.assertTrue((self.new / "播客/合成来信社/20270101 合成来信.md").is_file())

    def test_a_report_keeps_the_names_of_documents_outside(self):
        put(self.old, "Spark/报告/合成/报告.md", "# 合成报告\n\n见[项目说明](../../../docs/说明.md#一)，以及正文。\n")
        result = self.apply()
        self.assertEqual((result["added"], result.get("pending", 0)), (1, 0))
        (f,) = (self.new / "报告").rglob("*.md")
        self.assertIn("见项目说明，以及正文。", f.read_text())

    def test_move_edit_add_caption_and_rollback(self):
        p = "播客/访谈/20260102 手工改名.md"
        f = self.new / p
        f.parent.mkdir()
        (self.new / DOC).rename(f)
        local = (
            v2().replace("旧摘要", "我的摘要").replace("title:", 'tags: ["跟进"]\ntitle:')
            + "\n## 我的批注\n\n保留\n"
        )
        f.write_text(local)
        put(self.old, SPEECH, self.old_data[SPEECH].replace("第二段", "更新"))
        put(self.old, CAP, self.old_data[CAP])
        result = self.apply()
        self.assertEqual(result["files_written"], 2)
        s = f.read_text()
        self.assertIn("我的摘要", s)
        self.assertIn("更新", s)
        self.assertIn("保留", s)
        h = front(s)[0]
        self.assertEqual(h["tags"], ["跟进"])
        self.assertEqual(h["spark_id"], UID)
        self.assertEqual((f.parent / h["spark_transcript"]).read_text(), "[00:01] 字幕原话\n")
        self.assertFalse((self.new / DOC).exists())
        self.assertEqual(self.apply()["files_written"], 0)
        rollback(self.state, result["batch"])
        self.assertEqual(f.read_text(), local)
        self.assertFalse((f.parent / h["spark_transcript"]).exists())

    def test_conflict_same_section_and_other_change(self):
        put(self.new, DOC, v2().replace("第一段", "本人修订"))
        put(self.old, SPEECH, self.old_data[SPEECH].replace("第一段", "后台重写"))
        put(self.old, NOTES, self.old_data[NOTES].replace("旧摘要", "新摘要"))
        r = self.apply()
        self.assertEqual(r["conflicts"], 1)
        s = (self.new / DOC).read_text()
        self.assertIn("本人修订", s)
        self.assertIn("新摘要", s)
        self.assertNotIn("后台重写", s)
        self.assertIn("后台重写", (self.state / r["batch"] / "conflicts.diff").read_text())
        self.assertEqual(self.apply()["files_written"], 0)
        (field,) = conflict_list(self.state)
        self.assertEqual(field["field"], "## 整理稿")
        self.assertEqual(conflict_list(self.state, (r["batch"], UID, field["field"])), [])
        self.assertEqual((self.new / DOC).read_text(), s)

    def test_paragraph_changes(self):
        put(self.new, DOC, v2().replace("第一段", "保留"))
        put(self.old, SPEECH, self.old_data[SPEECH].replace("第二段", "新增"))
        self.assertEqual(self.apply()["open_conflicts"], 0)
        self.assertIn("保留\n\n新增", (self.new / DOC).read_text())
        put(self.old, SPEECH, self.old_data[SPEECH].replace("第二段", "再次更新"))
        self.apply()
        self.assertIn("保留\n\n再次更新", (self.new / DOC).read_text())

    def test_deleted_target_suppresses_reimport(self):
        (self.new / DOC).unlink()
        put(self.old, CAP, self.old_data[CAP])
        self.assertEqual(self.apply()["suppressed"], 1)
        self.assertFalse(list(self.new.rglob("*.md")))
        self.assertEqual(self.apply()["files_written"], 0)

    def test_source_rename_and_removal(self):
        (self.old / NOTES).rename((self.old / NOTES).with_name("改名.md"))
        (self.old / SPEECH).unlink()
        r = self.apply()
        self.assertEqual((r["old_renamed"], r["old_missing"]), (1, 2))
        self.assertEqual((self.new / DOC).read_text(), v2())

    def test_same_time_add_and_missing_subtitle(self):
        p = "播客/已保存/同一期.md"
        put(
            self.new,
            p,
            v2()
            .replace(UID, stable_id("another"))
            .replace("abcdefghijk", "12345678901")
            .replace("第二段", "我的正文"),
        )
        for k, v in self.old_data.items():
            put(
                self.old,
                k.replace("草原", "草地"),
                v.replace("abcdefghijk", "12345678901")
                .replace("草原", "草地")
                .replace("2026-01-02", "2026-01-03"),
            )
        self.apply()
        self.assertEqual(len(list(self.new.rglob("*.md"))), 2)
        self.assertIn("我的正文", (self.new / p).read_text())
        self.assertIn("spark_transcript", (self.new / p).read_text())

    def test_new_episode_all_three(self):
        for k, v in self.old_data.items():
            put(
                self.old,
                k.replace("草原", "草地"),
                v.replace("abcdefghijk", "12345678901").replace("草原", "草地"),
            )
        r = self.apply()
        self.assertEqual(r["added"], 1)
        (f,) = self.new.rglob("*草地*.md")
        self.assertEqual(f.parent, (self.new / DOC).parent)
        s = f.read_text()
        self.assertEqual(s.count("## 本期要点"), 1)
        self.assertIn("## 整理稿", s)
        self.assertIn("attachments/subtitles/", s)
        self.assertEqual(self.apply()["files_written"], 0)

    def test_clip_and_image_duplicate(self):
        s = '---\ntitle: "文章"\nurl: "https://example.org/1"\n---\n# 文章\n\n天空之城城主 2026 年1 ⽉25 ⽇ 13:28 北京 Original Web3天空之城\n\n![图](img.png)\n'
        for name in ("原文", "另存"):
            put(self.old, "Spark/剪藏/" + name + ".md", s)
        put(self.old, "Spark/剪藏/img.png", "image")
        r = self.apply()
        self.assertEqual(r["added"], 1)
        (f,) = self.new.rglob("20260125_*.md")
        self.assertEqual(front(f.read_text())[0]["source"], "Web3天空之城")
        self.assertIn("attachments/images/", f.read_text())
        self.assertEqual(len(list(self.new.rglob("*.png"))), 1)
        self.assertEqual(self.apply()["files_written"], 0)

    def test_stale_preview_and_rollback_guard(self):
        put(self.old, NOTES, self.old_data[NOTES].replace("旧摘要", "更新"))
        token = run(self.state)["preview"]
        f = self.new / DOC
        f.write_text(v2() + "\n## 我的批注\n\n不被改\n")
        with self.assertRaises(ValueError):
            run(self.state, token)
        r = self.apply()
        f.write_text(f.read_text() + "\n再改\n")
        with self.assertRaises(ValueError):
            rollback(self.state, r["batch"])
        self.assertIn("再改", f.read_text())

    def test_link_escape(self):
        (self.new / "link").symlink_to(self.old)
        with self.assertRaises(ValueError):
            self.apply()

    def test_personal_note_and_local_heading(self):
        src = "Spark/笔记/20260304_阅读.md"
        put(self.old, src, "# 阅读\n\n原文。\n")
        self.assertEqual(self.apply()["added"], 1)
        (f,) = self.new.rglob("*阅读*.md")
        self.assertIn("---\n\n# 阅读\n\n原文。", f.read_text())
        self.assertEqual(self.apply()["files_written"], 0)

    def test_shared_url_is_not_identity(self):
        for i in (1, 2):
            put(
                self.old,
                f"Spark/信息/来源/新闻{i}.md",
                f"---\nurl: https://example.org/\ntitle: 新闻{i}\n---\n# 新闻{i}\n\n正文 {i}\n",
            )
        self.assertEqual(self.apply()["added"], 2)

    def test_pending_partial_input_retry(self):
        for k in (CAP, NOTES):
            put(
                self.old,
                k.replace("草原", "草地"),
                self.old_data[k].replace("abcdefghijk", "12345678901").replace("草原", "草地"),
            )
            if k == CAP:
                r = self.apply()
                self.assertEqual(r["pending"], 1)
                self.assertEqual(r["files_written"], 0)
        self.assertEqual(self.apply()["added"], 1)
        self.assertEqual(self.apply()["files_written"], 0)

    def test_manuscript_then_notes(self):
        for k in (SPEECH, NOTES):
            put(
                self.old,
                k.replace("草原", "草地"),
                self.old_data[k].replace("abcdefghijk", "12345678901").replace("草原", "草地"),
            )
            self.apply()
            (f,) = self.new.rglob("*草地*.md")
            if k == SPEECH:
                self.assertIn("原句摘录", f.read_text())
        self.assertIn("旧摘要", f.read_text())
        self.assertNotIn("原句摘录", f.read_text())
        self.assertEqual(self.apply()["files_written"], 0)

    def test_current_yt_source_kept(self):
        src = NOTES.replace("访谈", "零星学习").replace("草原", "山地")
        put(
            self.old,
            src,
            self.old_data[NOTES]
            .replace("访谈", "零星学习")
            .replace("abcdefghijk", "12345678901")
            .replace("草原", "山地"),
        )
        self.assertEqual(self.apply()["files_written"], 0)
        put(self.old, src, (self.old / src).read_text().replace("链接:", "频道: 真实来源\n链接:"))
        self.assertEqual(self.apply()["added"], 1)
        (f,) = self.new.rglob("*山地*.md")
        h = front(f.read_text())[0]
        self.assertEqual((h["source"], h["播放列表"]), ("真实来源", ["零星学习"]))

    def test_excluded_and_non_md_assets(self):
        for k in ("保险箱", "废纸篓", "回收站", ".cache"):
            put(self.old, "Spark/" + k + "/不导入.md", "# 不导入\n")
        self.assertEqual(self.apply()["batch"], None)

    def test_protect_manual_removal_of_section(self):
        put(self.new, DOC, v2().split("## 整理稿")[0])
        put(self.old, SPEECH, self.old_data[SPEECH].replace("第二段", "再次更新"))
        self.assertEqual(self.apply()["open_conflicts"], 1)
        self.assertNotIn("整理稿", (self.new / DOC).read_text())

    def test_failure_undo(self):
        put(self.old, CAP, self.old_data[CAP])
        from tools.spark_delta.run import replace_checked

        def fail(root, p, prior, data, mode):
            if p == DOC:
                raise OSError("simulated")
            return replace_checked(root, p, prior, data, mode)

        with (
            patch("tools.spark_delta.run.replace_checked", side_effect=fail),
            self.assertRaises(OSError),
        ):
            self.apply()
        self.assertEqual(scan(self.new), {DOC: digest(v2())})
        self.assertEqual(self.apply()["files_written"], 2)

    def test_interrupted_after_file_writes(self):
        put(self.old, CAP, self.old_data[CAP])
        r = self.apply()
        folder = self.state / r["batch"]
        (folder / "committed").rename(folder / "pending")
        with self.assertRaises(ValueError):
            run(self.state)
        rollback(self.state, r["batch"], recover=True)
        self.assertEqual(scan(self.new), {DOC: digest(v2())})
        self.assertEqual(self.apply()["files_written"], 2)


    def test_late_images_two_rounds_and_undo(self):
        from tools.spark_delta.run import locked
        from tools.spark_delta.quality import provision

        keys = ["Spark/剪藏/1.png", "Spark/剪藏/2.jpg"]
        text = v2().replace(
            '资料体检: "可用"',
            '资料体检: "部分可读"\n未定位图片数: 2\n体检说明: ["部分图片未定位"]',
        )
        put(self.new, DOC, text)
        with locked(self.state) as (db, _, _), db:
            provision(db)
            for key in keys:
                db.execute("INSERT INTO waiting_images VALUES(?,?,?)", (key, UID, digest(text)))
        put(self.old, keys[0], "a")
        put(self.old, "Spark/剪藏/引用.md", "# 引用\n\n![另一篇也使用这张图](1.png)\n")
        put(self.old, NOTES, self.old_data[NOTES].replace("旧摘要", "新摘要"))
        self.assertEqual(self.apply()["recovered_images"], 1)
        self.assertEqual(self.apply()["files_written"], 0)
        one = (self.new / DOC).read_text()
        self.assertIn("未定位图片数: 1", one)
        put(self.old, keys[1], "b")
        put(self.new, DOC, one + "\n人工修改")
        self.assertEqual(self.apply()["pending"], 1)
        self.assertIn("人工修改", (self.new / DOC).read_text())
        put(self.new, DOC, one)
        result = self.apply()
        self.assertEqual(result["recovered_images"], 1)
        self.assertEqual((self.new / DOC).read_text().count("attachments/images/"), 2)
        self.assertNotIn("未定位", (self.new / DOC).read_text())
        rollback(self.state, result["batch"])
        self.assertEqual((self.new / DOC).read_text(), one)

    def test_quality_promotes_only_own_warnings(self):
        for name, identifier in [("高山", "abcdefghij1"), ("海水", "abcdefghij2"), ("截断", "abcdefghij3")]:
            put(self.old, NOTES.replace("草原", name),
                self.old_data[NOTES].replace("草原", name).replace("abcdefghijk", identifier))
            self.apply()
            doc = next(self.new.rglob("*" + name + ".md"))
            self.assertIn("仅有摘要", doc.read_text())
            if name == "海水":
                doc.write_text(doc.read_text().replace("仅有摘要", "人工核对"))
            put(self.old, SPEECH.replace("草原", name),
                self.old_data[SPEECH].replace("草原", name).replace("abcdefghijk", identifier)
                + ("此转录在上游采集时被截断" if name == "截断" else ""))
            self.apply()
            header = front(doc.read_text())[0]
            self.assertEqual(header["资料体检"], "可用" if name == "高山" else "部分可读")
            self.assertEqual(header["材料完整性"], "摘要与整理稿")

    def test_caption_does_not_rewrite_annotation(self):
        put(self.old, CAP, self.old_data[CAP])
        self.apply()
        f = self.new / DOC
        old = front(f.read_text())[0]["spark_transcript"]
        annotation = "[当时的原话](" + old + ")\n"
        f.write_text(f.read_text() + "\n" + annotation)
        put(self.old, CAP, self.old_data[CAP] + "\n[00:20] 更多内容\n")
        self.apply()
        self.assertNotEqual(front(f.read_text())[0]["spark_transcript"], old)
        self.assertTrue(f.read_text().endswith(annotation))


    def test_late_subtitle_does_not_insert_into_my_notes(self):
        manual = "## 我的批注\n\n[原始链接](https://example.org/manual)\n"
        put(self.new, DOC, v2() + "\n" + manual)
        put(self.old, CAP, self.old_data[CAP])
        self.apply()
        text = (self.new / DOC).read_text()
        self.assertTrue(text.endswith(manual))
        self.assertLess(text.index("[逐字字幕]"), text.index("## 我的批注"))

    def test_empty_divided_inputs_do_not_clear_warning(self):
        put(self.old, CAP, self.old_data[CAP].split("[00:01]")[0])
        put(self.old, SPEECH, self.old_data[SPEECH].split("第一段")[0])
        self.assertEqual(self.apply()["files_written"], 0)
        self.assertEqual((self.new / DOC).read_text(), v2())

    def test_initial_waitlist_is_bound_to_mapping(self):
        from tools.spark_delta.quality import seed_images
        from tools.spark_delta.run import locked

        with locked(self.state) as (db, _, _):
            seed_images(db, [(NOTES, "img.png", DOC), (SPEECH, "ignored.png", DOC)],
                        {NOTES: DOC}, {DOC: {"h": {"spark_id":UID, "未定位图片数":1}}},
                        {DOC: digest(v2())}, self.old)
            rows = db.execute("SELECT source,uid FROM waiting_images").fetchall()
            self.assertEqual(rows, [(str(Path(NOTES).parent / "img.png"),UID)])


if __name__ == "__main__":
    unittest.main()
