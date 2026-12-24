"""Episodes of ordinary podcasts: the sound or the published transcript that a feed names."""
from pathlib import Path
from unittest.mock import patch

from packages.episodes import __main__ as worker
from packages.episodes import speech
from packages.episodes.captions import Failure
from packages.foundation import automation, subscription_flow, tasks
from packages.foundation.workspace import Problem
from test_cloud_episodes import CAPTION, WORDS, Server, Worker, collected

FEED = "https://show.example/feed.xml"


def row(name, **media):
    return dict(title=name, url="https://show.example/" + name, published="2026-01-01T00:00:00+00:00", guid=name, summary="", **media)


ROWS = [row("spoken", audio="https://cdn.example/spoken.mp3"),
        row("written", audio="https://cdn.example/written.mp3", captions="https://cdn.example/written.vtt", form="vtt"),
        row("page")]


class Podcasts(Server):
    def setUp(self):
        super().setUp()
        self.follow(self.alice)

    def follow(self, token, kind="podcast"):
        saved = self.call(token, "subscription_save", name="Show", group="", kind=kind, url=FEED)
        with patch.object(subscription_flow.fetch, "discover", return_value=ROWS):
            self.call(token, "subscription_check", ids=[saved["id"]])

    def items(self, token=None):
        return {item["title"]: item for item in self.call(token or self.alice, "subscription_inbox")["items"]}

    def start(self, names, audio, **more):
        inbox = self.call(self.alice, "subscription_inbox")
        ids = {item["title"]: item["id"] for item in inbox["items"]}
        plan = self.call(self.alice, "subscription_plan", version=inbox["version"], selected=[ids[name] for name in names],
                         ignore=[], restore=[], allowAudio=audio, **more)
        self.call(self.alice, "subscription_confirm", plan=plan["plan"])
        with patch.object(subscription_flow.fetch, "article", return_value=("", "Show notes. " * 50)) as pages:
            done = self.call(self.alice, "subscription_start", plan=plan["plan"])
        return plan["expectedCalls"], done, pages.call_count

    def work(self, executor):
        while tasks.step(self.space, executor):
            pass

    def test_the_inbox_says_what_can_become_a_task(self):
        found = {name: (item.get("audio"), item.get("captions")) for name, item in self.items().items()}
        self.assertEqual(found, dict(spoken=(True, False), written=(True, True), page=(None, None)))
        self.space.own_models = False
        self.assertNotIn("audio", self.items()["spoken"])

    def test_an_article_with_sound_stays_an_article(self):
        self.follow(self.bob, "info")
        self.assertNotIn("audio", self.items(self.bob)["spoken"])

    def test_permission_to_listen_decides(self):
        calls, done, pages = self.start(["spoken", "written", "page"], False, podcasts=True)
        self.assertEqual((calls, len(done["jobs"]), len(done["documents"]), pages), (1, 1, 2, 2))

    def test_an_older_client_gets_the_pages(self):
        calls, done, _ = self.start(["spoken", "written"], True)
        self.assertEqual((calls, done["jobs"], len(done["documents"])), (0, [], 2))

    def test_sound_goes_straight_to_recognition(self):
        self.call(self.add_relay(), "relay_claim")
        calls, done, pages = self.start(["spoken"], True, podcasts=True)
        self.assertEqual((calls, pages), (1, 0))
        executor = Worker(transcribe=dict(collected("local_asr", raw=WORDS.encode(), form="txt"), asrVerified="1"))
        self.work(executor)
        self.assertEqual(executor.seen[0]["podcast"], dict(audio="https://cdn.example/spoken.mp3", captions="", form=""))
        job = self.call(self.alice, "status", id=done["jobs"][0]["id"])
        self.assertEqual((job["state"], job["video"], job["title"], job["source"]), ("done", "", "spoken", "local_asr"))
        item = self.items()["spoken"]
        self.assertEqual((item["state"], item["job"]), ("collected", job["id"]))
        material = self.call(self.alice, "reader", kind="job", id=job["id"])
        self.assertNotIn("video", material)
        self.assertEqual(self.call(self.alice, "jobs")["items"][0]["title"], "spoken")

    def add_relay(self):
        return self.call(self.alice, "relay_add", label="Mac")["key"]

    def test_a_published_transcript_comes_first_and_sound_second(self):
        _, done, _ = self.start(["written"], True, podcasts=True)
        executor = Worker(collect=dict(error="no_captions"),
                          transcribe=dict(collected("local_asr", raw=WORDS.encode(), form="txt"), asrVerified="1"))
        self.work(executor)
        self.assertEqual([task["stage"] for task in executor.seen], ["collect", "transcribe"])
        self.assertEqual(self.call(self.alice, "status", id=done["jobs"][0]["id"])["state"], "done")

    def test_a_transcript_must_not_pass_for_youtube(self):
        _, done, _ = self.start(["written"], False, podcasts=True)
        self.work(Worker(collect=collected("youtube")))
        key = done["jobs"][0]["id"]
        self.assertEqual(self.call(self.alice, "status", id=key)["error"], "stage_failed")
        self.call(self.alice, "retry", id=key)
        self.work(Worker(collect=collected("podcast")))
        self.assertEqual(self.call(self.alice, "status", id=key)["source"], "podcast")

    def test_only_the_own_subscriptions_can_be_named(self):
        self.refused("item_not_found", self.bob, "submit", episode=self.items()["spoken"]["id"], allowAudio=True, request="r")
        for wrong in (dict(episode="https://10.0.0.1/a.mp3"), dict(episode=self.items()["spoken"]["id"], video="abcdefghijk")):
            with self.assertRaises(Problem):
                self.call(self.alice, "submit", allowAudio=True, request="r", **wrong)
        self.assertEqual(self.call(self.bob, "jobs")["items"], [])

    def test_automatic_episodes_are_read_but_not_listened_to(self):
        with self.space.transaction() as c:
            source, owner = c.execute("SELECT id,owner FROM subscription_sources").fetchone()
            c.execute("UPDATE feed_items SET initial='new'")
            rule = dict(owner=owner, source=source, enabled_at=1)
            self.assertEqual(automation.enqueue(self.space, c, rule, 1800000000, set()), ("queued", 1))
        self.assertEqual(self.items()["written"]["state"], "processing")


class Reading(Server):
    def test_transcript_and_sound(self):
        def save(url, path, most, seconds):
            Path(path).write_bytes(CAPTION if url.endswith("vtt") else b"sound")
        podcast = dict(audio="https://cdn.example/a.mp3", captions="https://cdn.example/a.vtt", form="vtt")
        heard = ([WORDS], [1], 9)
        with patch.object(worker.subscription_fetch, "save", side_effect=save), patch.object(worker, "progress"), \
                patch.object(speech, "installed", return_value=True), patch.object(speech, "recognize", return_value=heard):
            found = worker.collect(dict(podcast=podcast, video=""))
            self.assertEqual((found["source"], found["transcript"]), ("podcast", WORDS))
            self.assertEqual(worker.transcribe(dict(podcast=podcast, video=""))["source"], "local_asr")
        for broken in (OSError(), Failure("stage_failed")):
            with patch.object(worker.subscription_fetch, "save", side_effect=broken), patch.object(worker, "progress"), \
                    patch.object(speech, "installed", return_value=True):
                for stage, reason in ((worker.collect, "no_captions"), (worker.transcribe, "audio_unavailable")):
                    with self.assertRaises(Failure) as caught:
                        stage(dict(podcast=podcast, video=""))
                    self.assertEqual(caught.exception.reason, reason)
