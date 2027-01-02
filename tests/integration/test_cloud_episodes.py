"""Episodes on a Linux server: the worker, its lanes, and the model that each member chose."""
import base64
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

from packages.episodes import captions, edition, models, notes, speech
from packages.episodes.captions import Failure
from packages.foundation import budget, member_models, tasks
from packages.foundation.workspace import Problem, Workspace, fingerprint
from servers.service import ProcessWorker

SWIFT = Path(__file__).parents[2] / "clients/apple/macOS/Sources/SparkMac/PodcastEdition.swift"
OWNER = "owner-token-" + "x" * 32
KEY = "sk-member-secret-0001"
CHOICE = dict(provider="openrouter", model="some/model", base="", automatic=False, key=KEY)
WORDS = "First we ship the product. Then we listen."
CAPTION = f"WEBVTT\n\n00:00:01.000 --> 00:00:09.000\n{WORDS}\n".encode()


def collected(source="youtube", words=WORDS, raw=CAPTION, form="vtt"):
    return dict(source=source, transcript=words, highlights="ship", duration=9, starts=[1],
                rawTranscriptBase64=base64.b64encode(raw).decode(), rawTranscriptFormat=form,
                rawTranscriptSHA256=hashlib.sha256(raw).hexdigest())


class Worker:
    """Stands in for the process. Answers are functions of the task, and every task is remembered."""

    def __init__(self, **stages):
        self.stages, self.seen = stages, []

    def run(self, task, cancelled, note=lambda line: None):
        self.seen.append(task)
        answer = self.stages[task["stage"]]
        return answer(task, note) if callable(answer) else answer


class Server(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.space = Workspace(self.root / "w.sqlite", "cloud", owner=OWNER, quota=20, enabled=True)
        self.space.own_models = True
        self.alice, self.bob = self.join(), self.join()

    def join(self):
        return self.space.call("join", self.space.call("invite", OWNER, {"role": "member"})["invitation"], {})["token"]

    def call(self, token, op, **data):
        return self.space.call(op, token, data)

    def choose(self, token, **changes):
        return self.call(token, "model_save", **{**CHOICE, **changes})

    def submit(self, token, video="abcdefghijk", audio=True, request="r"):
        terms = self.call(token, "capabilities")["episodeTerms"]
        return self.call(token, "submit", video=video, allowAudio=audio, request=request,
                         **({"model": terms["model"]} if terms["paidModel"] else {}))["id"]

    def call_member(self, c):
        return c.execute("SELECT member FROM member_models").fetchone()[0]

    def refused(self, code, token, op, **data):
        with self.assertRaises(Problem) as caught:
            self.call(token, op, **data)
        self.assertEqual(str(caught.exception), code)

    def translated(self, task, note=None):
        return dict(summary="**先发布。**", transcript=task["transcript"] + "\n\n> 先发布，再倾听。")


class Models(Server):
    def test_key_is_never_shown_stored_in_the_database_or_shared(self):
        shown = self.choose(self.alice)
        self.assertEqual(shown, dict(provider="openrouter", model="some/model", base="", automatic=False, saved=True))
        self.assertNotIn(KEY, json.dumps([self.call(self.alice, op) for op in ("model_settings", "capabilities", "account_export")]))
        for path in self.root.glob("w.sqlite*"):
            self.assertNotIn(KEY.encode(), path.read_bytes())
        key, = (self.root / "model-keys").iterdir()
        self.assertEqual((json.loads(key.read_text())["key"], key.stat().st_mode & 0o777), (KEY, 0o600))
        self.assertFalse(self.call(self.bob, "model_settings")["saved"])

    def test_nothing_is_chosen_for_the_member(self):
        self.assertEqual(self.call(self.alice, "model_settings")["model"], "")
        terms = self.call(self.alice, "preview", video="abcdefghijk", allowAudio=True)
        self.assertIs(terms["paidModel"], False)
        self.choose(self.alice)
        terms = self.call(self.alice, "preview", video="abcdefghijk", allowAudio=True)
        self.assertEqual((terms["paidModel"], terms["payer"], terms["model"], terms["modelCost"]), (True, "member", "some/model", 0))

    def test_a_key_stays_with_the_service_it_was_entered_for(self):
        self.choose(self.alice)
        change = {name: value for name, value in CHOICE.items() if name != "key"}
        self.call(self.alice, "model_save", **{**change, "model": "other/model"})
        self.refused("key_required", self.alice, "model_save", **{**change, "provider": "anthropic"})
        self.refused("key_required", self.alice, "model_save", **{**change, "provider": "compatible", "base": "https://example.com/v1"})

    def test_addresses_inside_the_server_are_refused(self):
        for base in ("http://example.com/v1", "https://127.0.0.1/v1", "https://169.254.169.254/latest", "https://localhost/v1",
                     "https://a:b@example.com/v1", "https://example.com/v1?x=1"):
            with self.subTest(base):
                self.refused("invalid_address", self.alice, "model_save", **{**CHOICE, "provider": "compatible", "base": base})
        with patch("socket.getaddrinfo", return_value=[(2, 1, 6, "", ("10.0.0.5", 443))]):
            with self.assertRaises(Failure) as caught:
                models.complete(dict(CHOICE, provider="compatible", base="https://inside.example.com/v1"), "x", 10, sleep=lambda _: None)
        self.assertEqual(caught.exception.reason, "model_refused")

    def test_a_key_that_was_saved_without_its_row_is_not_used(self):
        self.choose(self.alice)
        member = self.call(self.alice, "capabilities")["member"]
        member_models._store(self.space, member, provider="anthropic", base="", key="sk-for-another")
        self.assertFalse(self.call(self.alice, "model_settings")["saved"])
        with self.space.transaction() as c:
            self.assertIsNone(member_models.chosen(self.space, c, member))

    def test_leaving_removes_the_key(self):
        self.choose(self.alice)
        self.call(self.alice, "account_delete_request", primaryToken=self.alice, confirm=True)
        self.assertEqual(list((self.root / "model-keys").iterdir()), [])

    def test_guests_devices_and_removed_members(self):
        guest = self.space.call("join", self.space.call("invite", OWNER, {"role": "guest"})["invitation"], {})["token"]
        self.refused("read_only", guest, "model_settings")
        paired = self.call(self.call(self.alice, "pair")["pairing"], "redeem", label="phone")["token"]
        with self.assertRaises(Problem):
            self.choose(paired)
        self.choose(self.alice)
        self.space.call("revoke", OWNER, {"id": self.call(self.alice, "capabilities")["member"]})
        self.assertEqual(list((self.root / "model-keys").iterdir()), [])


class Tasks(Server):
    def test_from_captions_to_a_translated_edition(self):
        self.choose(self.alice)
        key = self.submit(self.alice)
        worker = Worker(collect=collected(), summarize=self.translated)
        while self.space.step(worker):
            pass
        done = self.call(self.alice, "status", id=key)
        self.assertEqual((done["state"], done["summary"]), ("done", "**先发布。**"))
        self.assertEqual(done["transcript"], WORDS + "\n\n> 先发布，再倾听。")
        self.assertEqual([task["stage"] for task in worker.seen], ["collect", "summarize"])
        self.assertNotIn("model", worker.seen[0])
        self.assertEqual((worker.seen[1]["model"]["key"], worker.seen[1]["starts"], worker.seen[1]["duration"]), (KEY, [1], 9))

    def test_captions_in_the_wrong_language_are_fetched_again(self):
        self.choose(self.alice)
        key = self.submit(self.alice, audio=False)
        worker = Worker(collect=dict(collected(), transcript="مرحبا"), summarize=lambda task, note=None: dict(summary="旧", transcript=task["transcript"]))
        while self.space.step(worker):
            pass
        before = self.call(self.alice, "status", id=key)
        self.assertTrue(before["canRecollect"])
        self.refused("unknown_job", self.bob, "recollect", id=key)
        self.refused("terms_changed", self.alice, "recollect", id=key, model="another/model")
        old = {name: before[name] for name in ("transcript", "summary", "highlights", "source", "rawTranscriptSHA256")}
        self.assertEqual(self.call(self.alice, "status", id=key)["state"], "done")

        def kept():
            now = self.call(self.alice, "status", id=key)
            self.assertEqual((now["state"], {name: now[name] for name in old}), ("done", old))
            with self.space.transaction() as c:
                self.assertEqual(c.execute("SELECT (SELECT count(*) FROM job_former),(SELECT count(*) FROM job_media)").fetchone()[:], (0, 1))

        # The old manuscript comes back when the member changes their mind, and when there are no captions.
        remaining = self.call(self.alice, "capabilities")["remaining"]
        self.assertEqual(self.call(self.alice, "recollect", id=key, model="some/model")["state"], "queued")
        self.assertEqual(self.call(self.alice, "capabilities")["remaining"], remaining - 1)
        self.refused("not_recollectable", self.alice, "recollect", id=key)
        self.assertEqual({name: value for name, value in self.call(self.alice, "cancel", id=key).items() if name in old}, old)
        kept()
        self.call(self.alice, "recollect", id=key, model="some/model")
        while self.space.step(Worker(collect={"error": "no_captions"})):
            pass
        kept()

        self.call(self.alice, "recollect", id=key, model="some/model")
        worker = Worker(collect=collected(), summarize=self.translated)
        while self.space.step(worker):
            pass
        done = self.call(self.alice, "status", id=key)
        self.assertEqual((done["state"], done["summary"], done["transcript"]), ("done", "**先发布。**", WORDS + "\n\n> 先发布，再倾听。"))
        with self.space.transaction() as c:
            self.assertFalse(c.execute("SELECT 1 FROM job_former").fetchone())

    def test_without_a_model_the_manuscript_is_kept_and_can_be_finished_later(self):
        key = self.submit(self.alice)
        worker = Worker(collect=collected(), summarize=self.translated)
        while self.space.step(worker):
            pass
        item = self.call(self.alice, "status", id=key)
        self.assertEqual((item["state"], item["transcript"], len(worker.seen)), ("done", WORDS, 1))
        self.assertFalse(item["canSummarize"])
        self.choose(self.alice)
        item = self.call(self.alice, "status", id=key)
        self.assertTrue(item["canSummarize"] and self.call(self.alice, "jobs")["items"][0]["canSummarize"])
        self.assertNotIn("retry", item["execution"]["actions"])
        self.refused("terms_changed", self.alice, "retry", id=key)
        self.refused("terms_changed", self.alice, "retry", id=key, model="another/model")
        self.call(self.alice, "retry", id=key, model="some/model")
        self.assertEqual(self.call(self.alice, "cancel", id=key)["transcript"], WORDS)
        self.call(self.alice, "retry", id=key, model="some/model")
        while self.space.step(worker):
            pass
        self.assertTrue(self.call(self.alice, "status", id=key)["summary"])
        self.assertEqual(worker.seen[-1]["stage"], "summarize")
        self.refused("not_retryable", self.alice, "retry", id=key, model="some/model")

    def test_another_model_needs_a_new_agreement(self):
        self.choose(self.alice)
        key = self.submit(self.alice)
        self.choose(self.alice, model="dearer/model")
        worker = Worker(collect=collected(), summarize=self.translated)
        while self.space.step(worker):
            pass
        self.assertEqual([task["stage"] for task in worker.seen], ["collect"])
        self.assertEqual(self.call(self.alice, "status", id=key)["state"], "done")

    def test_automatic_episodes_need_their_own_permission(self):
        for automatic, stages in ((False, ["collect"]), (True, ["collect", "summarize"])):
            with self.subTest(automatic):
                self.choose(self.alice, automatic=automatic)
                worker = Worker(collect=collected(), summarize=self.translated)
                with self.space.transaction() as c:
                    model = tasks.automatic_model(self.space, c, self.call_member(c))
                    self.space.job(c, "submit", self.call_member(c), dict(video="abcdefghijk", allowAudio=False,
                                   request=f"auto-{automatic}", model=model), int(time.time()))
                while self.space.step(worker):
                    pass
                self.assertEqual([task["stage"] for task in worker.seen], stages)

    def test_failed_summary_keeps_manuscript_and_paid_steps(self):
        self.choose(self.alice)
        key = self.submit(self.alice)

        def broke(task, note):
            note({"step": "a" * 64, "value": "paid"})
            return dict(error="model_credit")
        worker = Worker(collect=collected(), summarize=broke)
        while self.space.step(worker):
            pass
        item = self.call(self.alice, "status", id=key)
        self.assertEqual((item["state"], item["transcript"], item["execution"]["waitReason"]), ("done", WORDS, "model_credit"))
        self.call(self.alice, "retry", id=key, model="some/model")
        worker.stages["summarize"] = self.translated
        while self.space.step(worker):
            pass
        self.assertEqual(worker.seen[-1]["steps"], {"a" * 64: "paid"})
        with self.space.transaction() as c:
            self.assertEqual(c.execute("SELECT count(*) FROM job_steps").fetchone()[0], 0)

    def test_what_may_be_sent_is_kept_with_the_task_and_only_a_retry_starts_anew(self):
        self.choose(self.alice)
        key = self.submit(self.alice)
        with self.space.transaction() as c:
            budget.keep(c, key, 5)

        def stopped(task, note):
            note({"sent": 1})
            note({"sent": 1})
            raise tasks.Stopped

        def broke(task, note):
            note({"sent": 1})
            return dict(error="call_limit")
        worker = Worker(collect=collected(), summarize=stopped)
        self.space.step(worker, "collect")
        self.space.step(worker, "summarize")
        # What went out before a restart stays counted.
        self.space.recover()
        worker.stages["summarize"] = broke
        self.space.step(worker, "summarize")
        self.assertEqual([task["calls"] for task in worker.seen[1:]], [5, 3])
        item = self.call(self.alice, "status", id=key)
        self.assertEqual((item["state"], item["execution"]["waitReason"]), ("done", "call_limit"))
        most = budget.counted(WORDS)[1]
        listed = self.call(self.alice, "jobs")["items"][0]
        self.assertEqual((item["mostCalls"], listed["mostCalls"]), (most, most))
        # A failed summary can be asked for again together with other tasks, and starts with what was shown.
        self.call(self.alice, "job_batch", action="retry", items=[{"id": key, "revision": listed["revision"]}], model="some/model")
        worker.stages["summarize"] = self.translated
        self.space.step(worker, "summarize")
        self.assertEqual(worker.seen[-1]["calls"], most)

    def test_no_request_goes_out_beyond_what_is_left(self):
        from packages.episodes import __main__ as process
        said, out = [], []

        def post(url, headers, body, wait=0):
            out.append(1)
            raise models.Unanswered("timeout")
        choice = dict(CHOICE)
        with patch.object(process, "say", lambda **line: said.append(line)), patch.object(models, "_post", post), \
                patch.object(models, "address", lambda choice: "https://fixture.invalid"):
            ask = process.counting(dict(model=choice, calls=2))
            for reason in ("model_slow", "model_slow", "call_limit"):
                with self.assertRaises(Failure) as caught:
                    ask("x", 10)
                self.assertEqual(caught.exception.reason, reason)
        # A request that was not answered is not sent again, and each one was told before it went.
        self.assertEqual((len(out), said), (2, [{"sent": 1}, {"sent": 1}]))

    def test_a_refused_batch_is_not_sent_again(self):
        blocks, asked, kept = ["One two three.", "Four five six."], [], {}

        def ask(prompt, limit):
            asked.append(prompt)
            raise Failure("model_answer")
        for _ in range(2):
            with self.assertRaises(Failure):
                edition._translate(edition.Answers(ask, "m", dict(kept), kept.__setitem__), blocks, "")
        # The pair once, then only its first half, three times in each run.
        self.assertEqual(len(asked), 1 + 3 + 3)

    def test_a_retry_that_names_no_model_pays_for_none(self):
        self.choose(self.alice)
        key = self.submit(self.alice)
        with self.space.transaction() as c:
            c.execute("UPDATE jobs SET state='failed' WHERE id=?", (key,))
        self.call(self.alice, "retry", id=key)
        with self.space.transaction() as c:
            self.assertIsNone(tasks.agreed(self.space, c, self.call_member(c), key))
            c.execute("UPDATE jobs SET state='failed' WHERE id=?", (key,))
        self.call(self.alice, "retry", id=key, model="some/model")
        with self.space.transaction() as c:
            self.assertEqual(tasks.agreed(self.space, c, self.call_member(c), key)["model"], "some/model")

    def test_a_worker_cannot_change_the_manuscript(self):
        self.choose(self.alice)
        for number, text in enumerate(("Something else.", WORDS + "\n\nadded", "> 只有译文")):
            key = self.submit(self.alice, request=str(number))
            worker = Worker(collect=collected(), summarize=lambda task, note: dict(summary="小结", transcript=text))
            while self.space.step(worker):
                pass
            item = self.call(self.alice, "status", id=key)
            self.assertEqual((item["transcript"], item["execution"]["waitReason"]), (WORDS, "stage_failed"))

    def test_recognition_waits_in_its_own_lane_and_only_when_allowed(self):
        worker = Worker(collect=dict(error="no_captions"), transcribe=collected("local_asr", raw=WORDS.encode(), form="txt"))
        silent = self.submit(self.alice, audio=False, request="1")
        spoken = self.submit(self.alice, request="2")
        while self.space.step(worker, "collect"):
            pass
        self.assertEqual(self.call(self.alice, "status", id=silent)["error"], "no_captions")
        self.assertEqual(self.call(self.alice, "status", id=spoken)["state"], "queued")
        self.assertFalse(self.space.step(worker, "summarize"))
        self.assertTrue(self.space.step(worker, "transcribe"))
        self.space.step(worker, "summarize")
        self.assertEqual(self.call(self.alice, "status", id=spoken)["state"], "done")

    def test_members_take_turns(self):
        first = [self.submit(self.alice, request=str(number)) for number in range(4)]
        last = self.submit(self.bob)
        with self.space.transaction() as c:
            c.executemany("UPDATE jobs SET created=? WHERE id=?", [(place, key) for place, key in enumerate([*first, last])])
        order = []
        for _ in range(5):
            claimed = []
            self.space.step(Worker(collect=dict(error="unavailable")), "collect", claimed)
            order += claimed
        self.assertEqual(order.index(last), 1)
        self.assertEqual({*order}, {*first, last})

    def test_restart_continues_without_paying_twice(self):
        self.choose(self.alice)
        key = self.submit(self.alice)

        def stop(task, note):
            note({"step": "b" * 64, "value": "paid"})
            raise tasks.Stopped
        worker = Worker(collect=collected(), summarize=stop)
        self.space.step(worker)
        self.space.step(worker)
        self.assertEqual(self.call(self.alice, "status", id=key)["state"], "running")
        self.space.recover()
        self.assertEqual(self.call(self.alice, "status", id=key)["state"], "queued")
        worker.stages["summarize"] = self.translated
        self.space.step(worker)
        self.assertEqual(worker.seen[-1]["steps"], {"b" * 64: "paid"})

    def test_marks_follow_their_paragraph(self):
        from packages.foundation.reading import content_key, normalized
        old, new = "One.\n\nTwo.", "One.\n\n> 一。\n\nTwo.\n\n> 二。"
        place = dict(section="body", paragraph=1)
        with self.space.transaction() as c:
            c.execute("INSERT INTO reading_state VALUES('m','job','j',?,3,?)",
                      (content_key(normalized(old), ""), json.dumps(dict(place, marks=[dict(place)]))))
            tasks._move_marks(c, "m", "j", old, dict(transcript=new, summary="小结"))
            row = c.execute("SELECT state FROM reading_state WHERE content=?",
                            (content_key(normalized(new), normalized("小结")),)).fetchone()
        state = json.loads(row[0])
        self.assertEqual((state["paragraph"], state["marks"][0]["paragraph"]), (2, 2))
        self.assertEqual(tasks.original_text(new), old)


class Process(unittest.TestCase):
    def worker(self, code):
        return ProcessWorker([sys.executable, "-c", code], dict(os.environ), own_models=True)

    def test_steps_then_result(self):
        seen = []
        worker = self.worker("import json,sys; t=json.load(sys.stdin); print(json.dumps({'progress':'一'})); "
                             "print(json.dumps({'result':{'size':len(t['transcript'])}}))")
        self.assertEqual(worker.run(dict(stage="summarize", transcript="x" * 3_000_000), lambda: False, seen.append), {"size": 3_000_000})
        self.assertEqual(seen, [{"progress": "一"}])

    def test_a_stop_keeps_steps_and_leaves_no_files(self):
        seen, before = [], set(Path(tempfile.gettempdir()).glob("spark-episode-*"))
        worker = self.worker("import json,os,time; open(os.environ['TMPDIR']+'/audio','w'); "
                             "print(json.dumps({'step':'a','value':'paid'}), flush=True); time.sleep(60)")
        threading.Timer(1, worker.stopping.set).start()
        with self.assertRaises(tasks.Stopped):
            worker.run(dict(stage="summarize"), lambda: False, seen.append)
        self.assertEqual(seen, [{"step": "a", "value": "paid"}])
        self.assertEqual(set(Path(tempfile.gettempdir()).glob("spark-episode-*")), before)

    def test_cancel_and_stop_end_the_process(self):
        worker = self.worker("import time; time.sleep(60)")
        begun = time.monotonic()
        with self.assertRaises(Problem):
            worker.run(dict(stage="collect"), lambda: time.monotonic() > begun + 0.5)
        threading.Timer(0.5, worker.stopping.set).start()
        with self.assertRaises(tasks.Stopped):
            worker.run(dict(stage="collect"), lambda: False)
        self.assertLess(time.monotonic() - begun, 20)


class Edition(unittest.TestCase):
    def test_wording_is_that_of_the_mac(self):
        # \( ) marks the places where the Mac fills in a value.
        source = SWIFT.read_text()
        for text in (edition.TRANSLATE, edition.CONDENSE, *edition.OVERVIEW.split("\n")[2].split("COUNT")):
            with self.subTest(text[:20]):
                self.assertIn(text.strip(), source)
        for part in edition.CHAPTER.split('"points":["要点"]')[1].split("}。", 1)[1].split("只返回")[:1]:
            self.assertIn(part, source)

    def answer(self, prompt, limit):
        if prompt.startswith("逐句完整翻译"):
            part = json.loads(prompt.split("以下是待处理材料。\n", 1)[1])
            return json.dumps({key: "译文" * len(value) for key, value in part.items()}, ensure_ascii=False)
        if prompt.startswith("用中文整理"):
            return '```json\n{"title":"第一章","points":["要点一","要点二"]}\n```'
        return json.dumps(dict(tldr="一句结论", guests=[], topics=["产品"], points=["要点"], views=["观点"], predictions=[]), ensure_ascii=False)

    def test_page_and_saved_steps(self):
        blocks, saved, asked = ["We ship the product.", "Then we listen."], {}, []

        def ask(prompt, limit):
            asked.append(prompt)
            return self.answer(prompt, limit)
        first = edition.write(blocks, ask, "m", keep=saved.__setitem__, link=lambda number: "[0:01](x)")
        self.assertIn("**一句结论**", first[0])
        self.assertIn("#### [0:01](x) 第一章", first[0])
        self.assertEqual(tasks.original_text(first[1]), "\n\n".join(blocks))
        paid = len(asked)
        self.assertEqual(edition.write(blocks, ask, "m", saved=saved, link=lambda number: "[0:01](x)"), first)
        self.assertEqual(len(asked), paid)

    def test_wrong_answers_are_not_accepted(self):
        with self.assertRaises(Failure) as caught:
            edition.write(["We ship the product."], lambda prompt, limit: "sorry", "m")
        self.assertEqual(caught.exception.reason, "model_answer")

    def test_statuses(self):
        for status, reason in ((401, "model_key"), (402, "model_credit"), (404, "model_refused"), (429, "model_limited"), (503, "model_down")):
            with self.subTest(status), self.assertRaises(Failure) as caught:
                models.complete(CHOICE, "x", 10, post=lambda *_: (status, {}, b""), sleep=lambda _: None)
            self.assertEqual(caught.exception.reason, reason)


    def test_newer_models_of_openai(self):
        def post(url, headers, body):
            if "max_completion_tokens" in json.loads(body):
                return 200, {}, json.dumps({"choices": [{"message": {"content": "好"}}]}).encode()
            return 400, {}, b"Use 'max_completion_tokens' instead."
        choice = dict(CHOICE, provider="compatible", base="https://1.1.1.1/v1")
        self.assertEqual(models.complete(choice, "x", 10, post=post, sleep=lambda _: None), "好")

    def test_languages_for_the_fast_recognizer(self):
        for text, fast in (("So the thing that we have to do is ship it and then listen to the people", True),
                           ("Selamat datang di podcast kami hari ini kita akan bicara tentang apa yang terjadi", False),
                           ("Bu bölümde çok önemli bir konu var ve ben bunu anlatmak için geldim", False),
                           ("Heute sprechen wir über die Frage ob das nicht auch einfacher geht und ist", True),
                           ("今天我们聊一聊产品", False)):
            with self.subTest(text):
                self.assertIs(bool(speech.european(text)), fast)

    def test_letters_of_another_language_are_read_again(self):
        english = "So the thing that we have to do is ship it and then listen to the people"
        heard = {1: english, 2: "Аз і аргу і май блогпост.", 3: "The angle is π here.", 4: "Авич експленс."}
        made = []
        again = {2: "As I argue in my blog post.", 4: "它解释了"}

        def model(name):
            made.append(name)
            return name

        def segments(path, start=None, seconds=None):
            for at in heard:
                yield at * 10, at * 10 + 9, [at]
            yield 50, None, None

        def read(recognizer, samples):
            at = int(samples[0])
            if recognizer == speech.PARAKEET:
                return heard[at]
            return english if len(made) == 1 else again[at]

        with patch.object(speech, "installed", return_value=True), patch.object(speech, "_duration", return_value=50), \
                patch.object(speech, "_recognizer", model), patch.object(speech, "_segments", segments), patch.object(speech, "_read", read):
            lines, starts, _ = speech.recognize("episode.mp3")
        self.assertEqual(lines, [english, "As I argue in my blog post.", "The angle is π here.", "Авич експленс."])
        self.assertEqual((starts, made), ([10, 20, 30, 40], [speech.QWEN, speech.PARAKEET, speech.QWEN]))


class Captions(unittest.TestCase):
    def info(self, **changes):
        return {**dict(subtitles={}, automatic_captions={}, formats=[dict(url="https://media.invalid/a", acodec="opus")], live_status="not_live", availability="public", language="en"), **changes}

    def test_relist_keeps_timing_but_requires_fresh_evidence(self):
        first = self.info(upload_date="20260108", duration=600)
        for second, reason in ((self.info(), "captions_pending"), (self.info(duration=180), "no_captions"),
                               (self.info(formats="invalid"), "stage_failed"), (Failure("youtube_limited"), "youtube_limited")):
            responses = [json.dumps(first), second if isinstance(second, Failure) else json.dumps(second)]
            waits = []
            with self.subTest(reason), patch.object(captions, "tool", side_effect=responses), self.assertRaises(Failure) as caught:
                captions.listing("abcdefghijk", waits.append, lambda: 1767830400)
            self.assertEqual((caught.exception.reason, waits), (reason, [10]))
        found = self.info(subtitles={"en": [{"ext": "vtt"}]})
        with patch.object(captions, "tool", side_effect=[json.dumps(first), json.dumps(found)]):
            info, track = captions.listing("abcdefghijk", lambda _: None)
        self.assertEqual((info["duration"], track), (600, ("en", True, "vtt")))

    def test_malformed_formats_never_authorize_audio(self):
        valid = self.info()["formats"][0]
        for item in (1, {}, dict(valid, url="broken"), dict(valid, acodec="none"), dict(valid, acodec=None)):
            bad = json.dumps(self.info(formats=[item]))
            for responses in ([bad], [json.dumps(self.info()), bad]):
                with self.subTest(item=item, count=len(responses)), patch.object(captions, "tool", side_effect=responses), self.assertRaises(Failure) as caught:
                    captions.listing("abcdefghijk", lambda _: None)
                self.assertEqual(caught.exception.reason, "stage_failed")
        with self.assertRaises(Failure) as caught:
            captions.select(self.info(formats=[1, valid]))
        self.assertEqual(caught.exception.reason, "no_captions")

    def test_strict_missing_tail_boundaries(self):
        for end, duration, gap in [(180, 300, False), (179, 300, True), (800, 1000, False),
                                   (799, 1000, True), (850, 1000, False), (1, 0, False)]:
            with self.subTest(end, duration=duration):
                self.assertEqual(captions.incomplete(end, duration), gap)

    def test_tracks(self):
        track = [{"ext": "vtt"}]
        self.assertEqual(captions.select(self.info(subtitles={"en": track}, automatic_captions={"en-orig": track})), ("en", True, "vtt"))
        self.assertEqual(captions.select(self.info(automatic_captions={"en-orig": track, "zh-Hans": track}))[0], "en-orig")
        for changes, reason in (({}, "no_captions"), (dict(availability=None), "stage_failed"), (dict(formats=[]), "stage_failed"),
                                (dict(availability="needs_auth"), "youtube_access"), (dict(subtitles=None), "stage_failed")):
            with self.subTest(changes), self.assertRaises(Failure) as caught:
                captions.select(self.info(**changes))
            self.assertEqual(caught.exception.reason, reason)

    def test_chinese_script_families(self):
        track = [{"ext": "vtt"}]
        for language, other, original in [("zh-Hans", "zh-TW", "zh-CN-orig"), ("zh-HK", "zh-CN", "zh-Hant-orig")]:
            info = self.info(language=language, subtitles={other: track}, automatic_captions={original: track})
            self.assertEqual(captions.select(info), (original, False, "vtt"))

    def test_original_voice_among_dubs(self):
        track = [{"ext": "vtt"}]
        for dub in ("ar", "bn"):
            # As YouTube answered for v12aSIZIXUs on 2026-12-25: the listing has the language of the dub in its default format.
            formats = [dict(format_id="18", language=dub, language_preference=-1),
                       dict(format_id="140-20", language="en-US", language_preference=10, format_note="English (US) original (default), medium")]
            tracks = {code: track for code in (dub + "-orig", dub, "en", "en-orig", "zh-Hans")}
            with self.subTest(dub):
                self.assertEqual(captions.select(self.info(language=dub, formats=formats, automatic_captions=tracks)), ("en-orig", False, "vtt"))
        self.assertEqual(captions.select(self.info(language="ar", formats=formats, subtitles={"en": track, "zh-Hans": track}))[0], "en")
        # A translation of the uploader comes after what was said, and is better than none.
        chinese = dict(language="en", subtitles={"zh-Hans": track})
        # Without a mark, several recognitions leave the language of the listing in doubt, so written subtitles count.
        doubtful = {code: track for code in ("ar-orig", "en-orig", "en")}
        self.assertEqual(captions.select(self.info(language="ar", subtitles={"en": track}, automatic_captions=doubtful))[:2], ("en", True))
        self.assertEqual(captions.select(self.info(**chinese, automatic_captions={"en-orig": track, "en": track}))[:2], ("en-orig", False))
        self.assertEqual(captions.select(self.info(**chinese))[:2], ("zh-Hans", True))
        # A video with one voice carries no such mark.
        only = [dict(format_id="18", language="ja", language_preference=-1)]
        self.assertEqual(captions.select(self.info(language="ja", formats=only, automatic_captions={"ja-orig": track, "en": track}))[0], "ja-orig")

    def test_unmarked_voice_without_recognition(self):
        # As YouTube answers for a Chinese talk of several hours: no language, nothing recognized, two written tracks.
        track = [{"ext": "vtt"}]
        for code in ("zh-CN", "zh-Hans", "zh-TW"):
            with self.subTest(code):
                self.assertEqual(captions.select(self.info(language=None, subtitles={"en-GB": track, code: track}))[0], code)
        self.assertEqual(captions.select(self.info(language=None, subtitles={"en-GB": track}))[0], "en-GB")
        both = {"en-GB": track, "zh-CN": track}
        self.assertEqual(captions.select(self.info(language=None, subtitles=both, automatic_captions=both))[0], "zh-CN")
        self.assertEqual(captions.select(self.info(language=None, subtitles=both, automatic_captions={"en": track, "zh-Hans": track}))[0], "en-GB")
        self.assertEqual(captions.select(self.info(language="en", subtitles={"en": track, "zh-CN": track}))[0], "en")

    def test_refusals(self):
        self.assertEqual(captions.classify("ERROR: HTTP Error 429: Too Many Requests"), ("youtube_limited", True))
        self.assertEqual(captions.classify("Sign in to confirm you’re not a bot"), ("youtube_access", True))
        self.assertEqual(captions.classify("Private video"), ("youtube_access", False))
        self.assertEqual(captions.classify("abc429def"), ("stage_failed", False))

    def test_words_times_and_missing_end(self):
        lines, starts, last = captions.parse(CAPTION + b"\n00:00:09.000 --> 00:00:12.000\n<v Ann>Yes.</v>\n", "vtt")
        self.assertEqual((lines, starts, last), ([WORDS, "&gt;&gt; Ann: Yes."], [1, 9], 12))
        self.assertTrue(captions.incomplete(100, 1000))
        self.assertFalse(captions.incomplete(950, 1000))
        blocks, _ = notes.paragraphs("你好。今天聊产品。>> 好的。")
        self.assertEqual(blocks, ["你好。今天聊产品。", "好的。"])


if __name__ == "__main__":
    unittest.main()
