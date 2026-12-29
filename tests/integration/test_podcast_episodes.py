"""Episodes of ordinary podcasts: the sound or the published transcript that a feed names."""
from pathlib import Path
from unittest.mock import patch

from packages.episodes import __main__ as worker
from packages.episodes import speech
from packages.episodes.captions import Failure
from packages.foundation import automation, public_sources, subscription_flow, subscription_history, tasks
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
        self.space.listening = False
        self.assertEqual([item.get("audio") for item in self.items().values()].count(True), 0)
        self.space.own_models = False
        self.assertNotIn("audio", self.items()["spoken"])

    def check(self, rows, token=None):
        inbox = self.call(token or self.alice, "subscription_inbox")
        with patch.object(subscription_flow.fetch, "discover", return_value=rows):
            self.call(token or self.alice, "subscription_check", ids=[source["id"] for source in inbox["sources"]])

    def test_a_show_with_one_page_keeps_its_episodes_apart(self):
        page = dict(url="https://show.example/")
        shared = [dict(row(name, audio=f"https://cdn.example/{name}.mp3", identity=f"https://cdn.example/{name}.mp3"), **page) for name in ("x", "y")]
        self.check(shared)
        self.assertEqual({name: item["url"] for name, item in self.items().items() if name in "xy"}, dict(x=page["url"], y=page["url"]))
        _, done, _ = self.start(["x"], False, podcasts=True)
        self.assertEqual((len(done["documents"]), done["failed"]), (1, []))
        self.assertEqual(self.items()["y"]["state"], "backlog")

    def listed(self):
        # By id, because duplicates share their title.
        return len(self.call(self.alice, "subscription_inbox")["items"])

    def test_one_episode_left_on_a_shared_page_is_not_added_again(self):
        page, audio = "https://show.example/", "https://cdn.example/{}.mp3".format
        # As the fetcher reads it: the sound names the episode only while several of them share the page.
        both = [dict(row(name, audio=audio(name), identity=audio(name)), url=page) for name in ("x", "y")]
        alone = dict(row("y", audio=audio("y")), url=page)
        renamed = dict(alone, audio=audio("y2"), title="Y again")
        self.check(both)
        before, count = {name: item["id"] for name, item in self.items().items()}, self.listed()
        for rows in ([alone], [alone], [renamed]):
            self.check(rows)
            self.assertEqual({name: item["id"] for name, item in self.items().items() if name != "Y again"},
                             {name: key for name, key in before.items() if name != "y"} if rows[0] is renamed else before)
        self.assertEqual(self.listed(), count)

    def test_old_duplicates_of_one_page_do_not_grow(self):
        page = "https://show.example/"
        old = dict(row("a"), url=page)
        with self.space.transaction() as c:
            source = c.execute("SELECT id FROM subscription_sources").fetchone()[0]
            for key in ("url:one", "url:two"):
                c.execute("INSERT INTO feed_items VALUES(?,?,?,?,?,?,?,?)", (source, key, "a", "a", page, old["published"], "", "new"))
        count = self.listed()
        for _ in range(3):
            self.check([old])
        self.assertEqual(self.listed(), count)

    def test_old_duplicates_stay_two_while_the_sound_moves(self):
        page = "https://show.example/"
        old = dict(row("a"), url=page, guid="a")
        with self.space.transaction() as c:
            source = c.execute("SELECT id FROM subscription_sources").fetchone()[0]
            for key in ("url:one", "url:two"):
                c.execute("INSERT INTO feed_items VALUES(?,?,?,?,?,?,?,?)", (source, key, "a", "a", page, old["published"], "", "new"))
        count = self.listed()
        for number in range(3):
            self.check([dict(old, audio=f"https://cdn.example/a{number}.mp3")])
        self.assertEqual(self.listed(), count)

    def test_media_that_a_feed_withdraws_or_shares_with_another(self):
        self.check([row("spoken"), *ROWS[1:]])
        self.assertNotIn("audio", self.items()["spoken"])
        with self.space.transaction() as c:
            source, key = c.execute("SELECT source,id FROM feed_audio").fetchone()
            c.execute("UPDATE feed_audio SET audio=''")
            c.execute("INSERT INTO subscription_sources(id,owner,name,kind,url,group_name) SELECT '0',owner,name,kind,'u','' FROM subscription_sources")
            c.execute("INSERT INTO feed_audio VALUES('0',?,'https://cdn.example/other.mp3','','',7,'')", (key,))
            owner = c.execute("SELECT owner FROM subscription_sources").fetchone()[0]
            found = subscription_history.media(c, owner, key)
        self.assertEqual((found["audio"], found["captions"], found["duration"]), ("https://cdn.example/other.mp3", "https://cdn.example/written.vtt", 7))

    def test_an_episode_from_the_public_directory_keeps_its_sound(self):
        with self.space.transaction() as c:
            member = c.execute("SELECT owner FROM subscription_sources").fetchone()[0]
            columns = {row[1] for row in c.execute("PRAGMA table_info(public_sources)")}
            values = {name: value for name, value in dict(id="p", name="Show", kind="podcast", url=FEED, active=1).items() if name in columns}
            required = [row[1] for row in c.execute("PRAGMA table_info(public_sources)") if row[3] and row[4] is None and row[1] not in values]
            values.update({name: 0 for name in required})
            c.execute(f"INSERT INTO public_sources({','.join(values)}) VALUES({','.join('?' * len(values))})", tuple(values.values()))
            page, sound = "https://show.example/", "https://cdn.example/z.mp3"
            subscription_history.ingest(c, dict(id="p", checked=0), [dict(row("z", audio=sound, identity=sound), url=page)], 1800000000)
            key = c.execute("SELECT id FROM feed_items WHERE source='p'").fetchone()[0]
            self.assertEqual(public_sources.collect(c, member, dict(source="p", id=key)), {"item": key})
        found = self.items()["z"]
        self.assertEqual((found["id"], found["url"], found["audio"]), (key, page, True))

    def test_a_failed_episode_can_be_chosen_again(self):
        self.start(["written"], False, podcasts=True)
        self.work(Worker(collect=dict(error="no_captions")))
        self.assertEqual((self.items()["written"]["state"], self.items()["written"]["job"]), ("failed", ""))
        _, done, _ = self.start(["written"], True, podcasts=True)
        self.assertEqual(len(done["jobs"]), 1)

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
        self.assertEqual(executor.seen[0]["podcast"], dict(audio="https://cdn.example/spoken.mp3", captions="", form="", duration=0))
        job = self.call(self.alice, "status", id=done["jobs"][0]["id"])
        self.assertEqual((job["state"], job["video"], job["title"], job["source"]), ("done", "", "spoken", "local_asr"))
        item = self.items()["spoken"]
        self.assertEqual((item["state"], item["job"]), ("collected", job["id"]))
        material = self.call(self.alice, "reader", kind="job", id=job["id"])
        self.assertNotIn("video", material)
        self.assertEqual((material["episode"], material["page"]), (item["id"], "https://show.example/spoken"))
        self.assertEqual(self.call(self.alice, "jobs")["items"][0]["title"], "spoken")

    def test_a_task_without_a_plan_has_its_title(self):
        chosen = self.items()["spoken"]["id"]
        job = self.call(self.alice, "submit", video="", episode=chosen, allowAudio=True, request="direct")
        self.assertEqual(job["title"], "spoken")
        link = self.call(self.alice, "submit", video="abcdefghijk", allowAudio=True, request="link")["id"]
        self.assertNotIn("title", self.call(self.alice, "status", id=link))
        self.work(Worker(collect=dict(collected(), title="Blue ship"), transcribe=dict(collected("local_asr"), title="", asrVerified="1")))
        self.assertEqual([self.call(self.alice, "status", id=key)["title"] for key in (job["id"], link)], ["spoken", "Blue ship"])

    def test_a_pasted_link_gives_way_to_the_title(self):
        inbox = self.call(self.alice, "subscription_clip", urls=["https://www.youtube.com/watch?v=abcdefghijk"])
        name = next(item["title"] for item in inbox["items"] if item["video"])
        self.assertTrue(name.startswith("https://"))
        _, done, _ = self.start([name], True, podcasts=True)
        self.work(Worker(collect=dict(collected(), title="Blue ship")))
        self.assertEqual(self.call(self.alice, "status", id=done["jobs"][0]["id"])["title"], "Blue ship")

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

    def test_retry_after_audio_failure_reads_newly_published_transcript(self):
        job = self.call(self.alice, "submit", episode=self.items()["spoken"]["id"],
                        allowAudio=True, request="audio-first")["id"]
        self.work(Worker(transcribe=dict(error="audio_unavailable")))
        self.assertEqual(self.call(self.alice, "status", id=job)["state"], "failed")
        self.check([dict(ROWS[0], captions="https://cdn.example/new.vtt", form="vtt")])
        self.call(self.alice, "retry", id=job)
        executor = Worker(collect=collected("podcast"), transcribe=dict(error="audio_unavailable"))
        self.work(executor)
        self.assertEqual([t["stage"] for t in executor.seen], ["collect"])
        self.assertEqual(self.call(self.alice, "status", id=job)["source"], "podcast")

    def test_reuse_checks_the_current_feed_media_before_skipping_collection(self):
        episode = self.items()["spoken"]["id"]

        def submit(request):
            return self.call(self.alice, "submit", episode=episode, allowAudio=True, request=request)["id"]

        verified = dict(collected("local_asr", raw=WORDS.encode(), form="txt"), asrVerified="1")
        first = submit("original")
        self.work(Worker(transcribe=verified))
        self.assertEqual(self.call(self.alice, "status", id=first)["state"], "done")
        same = submit("same")
        # The same URL may now serve different bytes without a duration change.
        fresh = Worker(transcribe=verified)
        self.work(fresh)
        self.assertEqual([t["stage"] for t in fresh.seen], ["transcribe"])
        self.assertEqual(self.call(self.alice, "status", id=same)["source"], "local_asr")

        for request, updated, stage in [
            ("added", dict(ROWS[0], captions="https://cdn.example/new.vtt", form="vtt"), "collect"),
            ("replaced", dict(ROWS[0], audio="https://cdn.example/revised.mp3"), "transcribe"),
        ]:
            with self.subTest(request):
                self.check([updated])
                new = submit(request)
                executor = Worker(collect=collected("podcast"), transcribe=verified)
                self.work(executor)
                self.assertEqual([t["stage"] for t in executor.seen], [stage])
                self.assertEqual(self.call(self.alice, "status", id=new)["state"], "done")

    def test_automatic_audio_backlog_cannot_displace_a_transcript_or_trigger_asr(self):
        self.check([row(f"audio-{n}", audio=f"https://cdn.example/{n}.mp3") for n in range(60)] + [ROWS[1]])
        with self.space.transaction() as c:
            source, owner = c.execute("SELECT id,owner FROM subscription_sources").fetchone()
            c.execute("UPDATE feed_items SET initial='new'")
            rule = dict(owner=owner, source=source, enabled_at=1)
            self.assertEqual(automation.enqueue(self.space, c, rule, 1800000000, set()), ("queued", 1))
        executor = Worker(collect=dict(error="no_captions"))
        self.work(executor)
        self.assertEqual([(t["stage"], t["allowAudio"]) for t in executor.seen], [("collect", False)])
        self.assertEqual(self.items()["written"]["state"], "failed")
        with self.space.transaction() as c:
            self.assertEqual(c.execute("SELECT count(*) FROM job_audio").fetchone()[0], 0)

    def test_automatic_episodes_are_read_but_not_listened_to(self):
        with self.space.transaction() as c:
            source, owner = c.execute("SELECT id,owner FROM subscription_sources").fetchone()
            c.execute("UPDATE feed_items SET initial='new'")
            rule = dict(owner=owner, source=source, enabled_at=1)
            self.assertEqual(automation.enqueue(self.space, c, rule, 1800000000, set()), ("queued", 1))
        self.assertEqual(self.items()["written"]["state"], "processing")


class Reading(Server):
    def test_transcript_and_sound(self):
        downloads = []
        def save(url, path, most, seconds):
            downloads.append(url)
            Path(path).write_bytes(CAPTION if url.endswith("vtt") else b"sound")
        podcast = dict(audio="https://cdn.example/a.mp3", captions="https://cdn.example/a.vtt", form="vtt", duration=9)
        heard = ([WORDS], [1], 9)
        with patch.object(worker.subscription_fetch, "save", side_effect=save), patch.object(worker, "progress"), \
                patch.object(speech, "installed", return_value=True), patch.object(speech, "recognize", return_value=heard):
            found = worker.collect(dict(podcast=podcast, video="", allowAudio=True))
            self.assertEqual((found["source"], found["transcript"]), ("podcast", WORDS))
            self.assertEqual(downloads, [podcast["captions"]])
            self.assertEqual(worker.transcribe(dict(podcast=podcast, video="", allowAudio=True))["source"], "local_asr")
        for broken in (OSError(), Failure("stage_failed")):
            with patch.object(worker.subscription_fetch, "save", side_effect=broken), patch.object(worker, "progress"), \
                    patch.object(speech, "installed", return_value=True):
                for stage, reason in ((worker.collect, "no_captions"), (worker.transcribe, "audio_unavailable")):
                    with self.assertRaises(Failure) as caught:
                        stage(dict(podcast=podcast, video="", allowAudio=True))
                    self.assertEqual(caught.exception.reason, reason)
        for long, broken, reason in ((9, OSError(), "unavailable"), (9, ValueError(), "no_captions"), (3600, None, "captions_incomplete")):
            with patch.object(worker.subscription_fetch, "save", side_effect=broken or save), patch.object(worker, "progress"):
                with self.assertRaises(Failure) as caught:
                    worker.collect(dict(podcast=dict(podcast, duration=long), video="", allowAudio=False))
                self.assertEqual(caught.exception.reason, reason)
