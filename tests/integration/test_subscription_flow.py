from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path
import secrets
import tempfile
from threading import Event
from time import sleep
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, call, patch

from packages.foundation import subscription_flow
from packages.foundation.workspace import Problem, Workspace
from servers.service import Session


VIDEO = "aBcDeFg1234"
WATCH = f"https://www.youtube.com/watch?v={VIDEO}"
ARTICLE = "https://articles.example.invalid/story"
LEGACY_BODY = f'---\nurl: "{ARTICLE}"\n---\n\n旧文章正文。'
NOW = 1_800_000_000


def entry(url, *, guid="", title="条目", published=NOW - 60):
    date = datetime.fromtimestamp(published, timezone.utc).isoformat() if published else ""
    return dict(url=url, guid=guid, title=title, published=date)


class SubscriptionFlowCases:
    legacy_body = LEGACY_BODY
    legacy_url = ARTICLE

    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        token = secrets.token_urlsafe(32)
        self.space = Workspace(root / "service.sqlite", self.mode, owner=token, enabled=True)
        self.owner = Session(self.space, token)
        self.member = self.join("member")
        self.clock = SimpleNamespace(time=lambda: NOW)
        self.enterContext(patch.object(subscription_flow, "time", self.clock))
        self.feeds = {}
        self.discover = self.enterContext(patch.object(
            subscription_flow.fetch, "discover", side_effect=self.discover_feed,
        ))
        self.article = self.enterContext(patch.object(
            subscription_flow.fetch, "article", side_effect=AssertionError("Unexpected article fetch"),
        ))

    def join(self, role):
        invitation = self.owner("invite", role=role)["invitation"]
        return Session(self.space, self.space.call("join", invitation, {})["token"])

    def pair(self, session):
        device = self.space.call("redeem", session("pair")["pairing"], {"label": "Offline test"})
        return Session(self.space, device["token"])

    def source(self, name, kind="info", session=None):
        return (session or self.member)(
            "subscription_save", name=name, kind=kind, group=kind,
            url=f"https://feeds.example.invalid/{name}",
        )

    def discover_feed(self, url):
        result = self.feeds[url]
        if isinstance(result, Exception):
            raise result
        return result

    def check(self, *sources, session=None):
        return (session or self.member)("subscription_check", ids=[source["id"] for source in sources])

    def plan(self, snapshot, *, selected=(), ignore=(), restore=(), session=None):
        return (session or self.member)(
            "subscription_plan", version=snapshot["version"], selected=list(selected),
            ignore=list(ignore), restore=list(restore), allowAudio=False,
        )

    def confirm(self, plan):
        self.assertEqual(self.member("subscription_confirm", plan=plan["plan"]), {"plan": plan["plan"]})

    def start(self, plan):
        return self.member("subscription_start", plan=plan["plan"])

    def assert_problem(self, code, reason, call, *args, **kwargs):
        with self.assertRaises(Problem) as failure:
            call(*args, **kwargs)
        self.assertEqual((failure.exception.code, failure.exception.reason), (code, reason))

    def test_video_belongs_to_podcast_before_news(self):
        news = self.source("aaa")
        show = self.source("zzz", "podcast")
        self.feeds[news["url"]] = [entry(WATCH, published=NOW-1)]
        self.feeds[show["url"]] = [entry(f"https://youtu.be/{VIDEO}")]
        for pair in ((news, show), (show, news)):
            items = self.check(*pair)["items"]
            self.assertEqual([item["source"] for item in items], [show["id"]])

        alternate = self.source("bbb", "podcast")
        self.feeds[alternate["url"]] = [entry(WATCH)]
        self.assertEqual(self.check(alternate)["items"][0]["source"], alternate["id"])
        self.feeds[show["url"]] = [entry(WATCH, published=NOW-30)]
        self.assertEqual(self.check(show)["items"][0]["source"], show["id"])

    def test_history_deduplicates_video_and_guid_and_matches_existing_document(self):
        self.member("put", id="legacy", request="legacy-import", base=0,
                    title="旧文章", body=self.legacy_body)
        channel = self.source("channel", "podcast")
        playlist = self.source("playlist", "podcast")
        info = self.source("articles")
        self.feeds.update({
            channel["url"]: [entry(WATCH)],
            playlist["url"]: [entry(f"https://youtu.be/{VIDEO}"),
                              entry(f"{WATCH}&list=PLSample", guid="playlist-entry")],
            info["url"]: [entry(self.legacy_url), entry(ARTICLE + "/old", guid="stable"),
                          entry(ARTICLE + "/undated", published=None)],
        })
        first = self.check(channel, playlist, info)
        first_by_url = {item["url"]: item for item in first["items"]}
        old = first_by_url[ARTICLE + "/old"]
        self.assertEqual(old["state"], "backlog")
        self.assertEqual(first_by_url[ARTICLE + "/undated"]["state"], "unknown")
        self.assertEqual(first_by_url[self.legacy_url]["document"], "legacy")
        self.assertEqual(first_by_url[self.legacy_url]["state"], "collected")
        self.assertEqual([(item["id"], item["state"]) for item in first["items"] if item["video"]],
                         [(f"yt:{VIDEO}", "backlog")])

        moved_url = ARTICLE + "/moved"
        new_url = ARTICLE + "/new"
        self.clock.time = lambda: NOW + 120
        self.feeds[channel["url"]] = [entry(WATCH, title="改名后的节目")]
        self.feeds[info["url"]] = [
            entry(self.legacy_url, title="改名后的文章"),
            entry(moved_url, guid="stable", title="地址变更"),
            entry(new_url, published=NOW + 30),
        ]
        second = self.check(channel, info)
        by_id = {item["id"]: item for item in second["items"]}
        self.assertEqual(len(second["items"]), 5)
        self.assertEqual(by_id[old["id"]]["url"], moved_url)
        self.assertEqual(by_id[old["id"]]["state"], "backlog")
        self.assertEqual(by_id[f"yt:{VIDEO}"]["state"], "backlog")
        self.assertEqual([item["url"] for item in second["items"] if item["state"] == "new"], [new_url])
        self.assertEqual([item["document"] for item in second["items"] if item["state"] == "collected"],
                         ["legacy"])
        self.article.assert_not_called()

    def test_slow_refresh_cannot_overwrite_a_same_second_result(self):
        source = self.source("race")
        self.feeds[source["url"]] = [entry(ARTICLE)]
        self.check(source)
        def raced(url):
            with patch.object(subscription_flow.fetch, "discover", return_value=[entry(ARTICLE,title="最新")]):
                self.check(source, session=Session(self.space, self.member.token))
            return [entry(ARTICLE,title="较早")]
        with patch.object(subscription_flow.fetch, "discover", side_effect=raced):
            self.assert_problem(409, "sources_changed", self.check, source)
        self.assertEqual(self.member("subscription_inbox")["items"][0]["title"],"最新")

    def test_late_listing_is_new_and_old_listing_is_backlog(self):
        source = self.source("late")
        self.feeds[source["url"]] = [entry(ARTICLE)]
        self.check(source)
        self.clock.time = lambda: NOW + 3600
        self.feeds[source["url"]] = [entry(ARTICLE), entry(ARTICLE + "/late", published=NOW - 300),
                                     entry(ARTICLE + "/old", published=NOW - 30 * 86400)]
        states = {item["url"]: item["state"] for item in self.check(source)["items"]}
        self.assertEqual(states, {ARTICLE: "backlog", ARTICLE + "/late": "new", ARTICLE + "/old": "backlog"})

    def slow_check(self, fast, slow):
        """Leave one discovery running after its request returns."""
        release = Event()
        self.addCleanup(release.set)

        def discover(url):
            if url == slow["url"]:
                release.wait(20)
            return self.discover_feed(url)

        self.enterContext(patch.object(subscription_flow, "CHECK_WAIT", .5))
        self.discover.side_effect = discover
        return self.check(fast, slow), release

    def wait_for_background(self):
        for _ in range(500):
            if not self.member("subscription_inbox")["checking"]:
                return
            sleep(.01)
        self.fail("Background check did not finish")

    def test_slow_source_finishes_after_the_request_returns(self):
        fast, slow = self.source("fast"), self.source("slow")
        self.feeds[fast["url"]] = [entry(ARTICLE)]
        self.feeds[slow["url"]] = [entry(ARTICLE + "/slow")]
        box, release = self.slow_check(fast, slow)
        self.assertEqual(box["checking"], [slow["id"]])
        self.assertEqual([item["url"] for item in box["items"]], [ARTICLE])
        # A second click reports progress without requesting the same feed again.
        self.assertEqual(self.check(slow)["checking"], [slow["id"]])
        self.assertEqual(self.discover.call_args_list.count(call(slow["url"])), 1)
        release.set()
        self.wait_for_background()
        box = self.member("subscription_inbox")
        self.assertCountEqual([item["url"] for item in box["items"]], [ARTICLE, ARTICLE + "/slow"])
        self.assertEqual({source["checked"] for source in box["sources"]}, {NOW})

    def test_background_result_is_dropped_after_unsubscribing(self):
        fast, slow = self.source("fast"), self.source("slow")
        self.feeds[fast["url"]] = []
        self.feeds[slow["url"]] = [entry(ARTICLE)]
        _, release = self.slow_check(fast, slow)
        self.member("subscription_unsubscribe", id=slow["id"], revision=slow["revision"])
        release.set()
        for _ in range(500):
            if slow["id"] not in subscription_flow.history.CHECKING:
                break
            sleep(.01)
        self.assertNotIn(slow["id"], subscription_flow.history.CHECKING)
        with self.space.transaction() as db:
            self.assertIsNone(db.execute("SELECT id FROM feed_items WHERE source=?", (slow["id"],)).fetchone())

    def test_partial_discovery_failure_keeps_old_items_and_successful_sources(self):
        good, failing = self.source("good"), self.source("failing")
        self.feeds[failing["url"]] = [entry(ARTICLE)]
        before = self.check(failing)
        self.clock.time = lambda: NOW + 120
        self.feeds[failing["url"]] = OSError("simulated discovery failure")
        self.feeds[good["url"]] = [entry(ARTICLE + "/other")]
        after = self.check(good, failing)
        sources = {source["id"]: source for source in after["sources"]}
        self.assertEqual((sources[failing["id"]]["checked"], sources[failing["id"]]["error"]),
                         (NOW, "check_failed"))
        self.assertEqual((sources[good["id"]]["checked"], sources[good["id"]]["error"]),
                         (NOW + 120, ""))
        self.assertIn(before["items"][0], after["items"])
        self.assertCountEqual([item["url"] for item in after["items"]], [ARTICLE, ARTICLE + "/other"])
        self.assertNotEqual(before["version"], after["version"])
        self.article.assert_not_called()

    def test_changed_model_terms_block_save_and_execution(self):
        source = self.source("fee", "podcast")
        self.feeds[source["url"]] = [entry(WATCH)]
        plan = self.plan(self.check(source), selected=[f"yt:{VIDEO}"])
        self.assertEqual(plan["expectedCalls"], 1)
        self.assertIs(plan["paidModel"], False)
        self.assertEqual((plan["modelCost"], plan["audioUploadBytes"], plan["result"]), (0, 0, "private"))
        for operation in ("subscription_confirm", "subscription_start"):
            for change in (dict(paidModel=True), dict(modelCost=1), dict(audioUploadBytes=1), dict(result="shared")):
                terms = dict(self.member("capabilities")["episodeTerms"], **change)
                with patch("packages.foundation.tasks.episode_terms", return_value=terms):
                    self.assert_problem(409, "episode_terms_changed", self.member, operation, plan=plan["plan"])
                    self.assertEqual(self.member("jobs")["items"], [])
            if operation == "subscription_confirm":
                self.confirm(plan)
        self.assertEqual(len(self.start(plan)["jobs"]), 1)

    def test_confirmation_gates_queue_and_repeat_start_returns_same_receipt(self):
        source = self.source("video", "podcast")
        self.discover.assert_not_called()
        self.feeds[source["url"]] = [entry(WATCH)]
        snapshot = self.check(source)
        plan = self.plan(snapshot, selected=[f"yt:{VIDEO}"])
        self.assertEqual((plan["service"], plan["count"], plan["expectedCalls"], plan["allowAudio"]),
                         (self.mode, 1, 1, False))
        self.assertEqual(plan["groups"], [{"source": source["id"], "count": 1}])
        self.assert_problem(409, "confirmation_required", self.start, plan)
        self.assertEqual(self.member("jobs")["items"], [])
        self.assertEqual(self.member("search")["items"], [])
        self.confirm(plan)
        self.assertEqual(self.member("jobs")["items"], [])
        receipt = self.start(plan)
        self.assertEqual(len(receipt["jobs"]), 1)
        job = receipt["jobs"][0]
        self.assertEqual(receipt, dict(jobs=[dict(id=job["id"], state="queued")], documents=[], failed=[]))
        self.confirm(plan)
        self.assertEqual(self.start(plan), receipt)
        jobs = self.member("jobs")["items"]
        self.assertEqual([(item["id"], item["video"], item["allowAudio"]) for item in jobs],
                         [(job["id"], VIDEO, False)])
        item = self.member("subscription_inbox")["items"][0]
        self.assertEqual((item["state"], item["job"]), ("processing", job["id"]))
        self.article.assert_not_called()

    def test_version_guards_plan_confirm_and_start_and_ignore_restore(self):
        source = self.source("versions")
        self.feeds[source["url"]] = [entry(ARTICLE)]
        before = self.check(source)
        key = before["items"][0]["id"]
        stale = self.plan(before, selected=[key])
        fresh = self.check(source)
        self.assertNotEqual(before["version"], fresh["version"])
        # A check of any source changes the list, but not the entry that was chosen.
        self.confirm(stale)
        confirmed = self.plan(before, selected=[key])
        self.confirm(confirmed)
        ignore = self.plan(fresh, ignore=[key])
        self.assertEqual(self.member("subscription_inbox")["items"][0]["state"], "backlog")
        self.confirm(ignore)
        ignored = self.member("subscription_inbox")
        self.assertEqual(ignored["items"][0]["state"], "ignored")
        self.assert_problem(409, "inbox_changed", self.start, confirmed)
        restore = self.plan(ignored, restore=[key])
        self.assertEqual(self.member("subscription_inbox"), ignored)
        self.confirm(restore)
        self.assertEqual(self.member("subscription_inbox")["items"][0]["state"], "backlog")
        self.assertEqual(self.member("jobs")["items"], [])
        self.article.assert_not_called()

    def test_other_entries_and_checks_leave_a_plan_alone(self):
        source, busy = self.source("quiet"), self.source("busy")
        other = ARTICLE + "/other"
        self.feeds[source["url"]] = [entry(ARTICLE), entry(other)]
        self.feeds[busy["url"]] = []
        keys = {item["url"]: item["id"] for item in self.check(source)["items"]}
        snapshot = self.check(busy)
        plan = self.plan(snapshot, selected=[keys[ARTICLE]])
        self.confirm(self.plan(snapshot, ignore=[keys[other]]))
        self.feeds[busy["url"]] = [entry(ARTICLE + "/new")]
        self.check(busy)
        self.confirm(plan)
        self.check(source)
        self.article.side_effect = lambda url: ("T", "Text of the article.")
        self.assertEqual(len(self.start(plan)["documents"]), 1)
        # The entry itself has been collected by now.
        self.assert_problem(409, "item_changed", self.plan, snapshot, selected=[keys[ARTICLE]])
        self.member("subscription_unsubscribe", id=source["id"], revision=source["revision"])
        self.assert_problem(409, "inbox_changed", self.plan, snapshot, ignore=[keys[other]])

    def test_partial_article_failure_is_retried_with_fresh_plan(self):
        source = self.source("article")
        failing = ARTICLE + "/retry"
        self.feeds[source["url"]] = [entry(ARTICLE), entry(failing)]
        snapshot = self.check(source)
        keys = {item["url"]: item["id"] for item in snapshot["items"]}
        plan = self.plan(snapshot, selected=keys.values())
        self.confirm(plan)
        self.article.assert_not_called()
        self.assertEqual(self.member("search")["items"], [])

        def article(url):
            if url == failing:
                raise OSError("simulated article failure")
            return "页面标题", "抓取正文"

        self.article.side_effect = article
        receipt = self.start(plan)
        self.assertEqual(receipt["jobs"], [])
        self.assertEqual(receipt["failed"], [keys[failing]])
        self.assertEqual(len(receipt["documents"]), 1)
        self.assertEqual(self.start(plan), receipt)
        self.assertEqual(self.article.call_count, 2)
        after = self.member("subscription_inbox")
        self.assertEqual({item["url"]: item["state"] for item in after["items"]},
                         {ARTICLE: "collected", failing: "failed"})
        self.assert_problem(409, "item_changed", self.plan, after, selected=[keys[ARTICLE]])

        retry = self.plan(after, selected=[keys[failing]])
        self.confirm(retry)
        self.article.reset_mock()
        self.article.side_effect = None
        self.article.return_value = "", "重试正文"
        retried = self.start(retry)
        self.assertEqual((retried["jobs"], retried["failed"], len(retried["documents"])), ([], [], 1))
        self.assertEqual(self.start(retry), retried)
        self.article.assert_called_once_with(failing)
        document = self.member("read", id=retried["documents"][0])
        self.assertEqual(document["body"], f"链接: {failing}\n\n重试正文")
        self.assertCountEqual([item["id"] for item in self.member("search")["items"]],
                              receipt["documents"] + retried["documents"])

    def test_permission_and_cross_account_history_and_receipt(self):
        source = self.source("private")
        owner_source = self.source("private", session=self.owner)
        self.feeds[source["url"]] = [entry(ARTICLE)]
        member_inbox = self.check(source)
        self.assertEqual(self.owner("subscription_inbox")["items"], [])
        self.assert_problem(404, "source_not_found", self.check, source, session=self.owner)
        owner_inbox = self.check(owner_source, session=self.owner)
        selected = [member_inbox["items"][0]["id"]]
        plan = self.plan(member_inbox, selected=selected)
        for denied in (self.join("guest"), self.pair(self.owner), self.pair(self.member),
                       Session(self.space, secrets.token_urlsafe(32))):
            for op, data in (
                ("subscription_inbox", {}), ("subscription_check", {"ids": [source["id"]]}),
                ("subscription_plan", {"version": member_inbox["version"], "selected": selected,
                                       "ignore": [], "restore": [], "allowAudio": False}),
                ("subscription_confirm", {"plan": plan["plan"]}),
                ("subscription_start", {"plan": plan["plan"]}),
            ):
                self.assert_problem(403, "access_denied", denied, op, **data)
        self.assertEqual(self.discover.call_count, 2)
        self.article.assert_not_called()
        self.assert_problem(404, "plan_not_found", self.owner, "subscription_confirm", plan=plan["plan"])
        self.confirm(plan)
        self.article.side_effect = None
        self.article.return_value = "", "私人正文"
        receipt = self.start(plan)
        self.assertEqual(len(receipt["documents"]), 1)
        self.assert_problem(404, "plan_not_found", self.owner, "subscription_start", plan=plan["plan"])
        self.assert_problem(404, "not_found", self.owner, "read", id=receipt["documents"][0])
        self.assertEqual(self.owner("subscription_inbox"), owner_inbox)

    def assert_episode_failure_can_retry_and_reopen(self, reason, stage, **partial_result):
        source = self.source("episode", "podcast")
        key = f"yt:{VIDEO}"
        self.feeds[source["url"]] = [entry(WATCH)]
        plan = self.plan(self.check(source), selected=[key])
        self.confirm(plan)
        receipt = self.start(plan)
        job = receipt["jobs"][0]["id"]

        caption = {"transcript": "离线字幕", "highlights": "摘录", "source": "youtube"}
        summary = {"summary": "离线整理稿"}
        collect = call(dict(version=1, stage="collect", video=VIDEO, allowAudio=False, transcript=None))
        summarize = call(dict(version=1, stage="summarize", video=VIDEO, allowAudio=False,
                              transcript=caption["transcript"]))
        if stage == "summarize":
            failed_calls, retry_calls = [collect, summarize], [summarize]
            responses = [caption, {"error": reason}, summary]
        else:
            failed_calls, retry_calls = [collect], [collect, summarize]
            responses = [{"error": reason, **partial_result}, caption, summary]
        worker = Mock(spec=["__call__"], side_effect=responses)
        for _ in failed_calls:
            self.assertTrue(self.space.step(worker))
        self.assertEqual(worker.call_args_list, failed_calls)
        failed = self.member("status", id=job)
        self.assertEqual((failed["id"], failed["state"], failed["stage"], failed["error"]),
                         (job, "failed", stage, reason))
        self.assertEqual(failed.get("transcript"), caption["transcript"] if stage == "summarize" else None)

        # Refresh the same video under a new URL and reopen the service database.
        self.feeds[source["url"]] = [entry(f"https://youtu.be/{VIDEO}", title="节目新标题")]
        refreshed = self.check(source)
        self.assertEqual([(item["id"], item["state"], item["job"]) for item in refreshed["items"]],
                         [(key, "failed", job)])
        self.assert_problem(409, "item_changed", self.plan, refreshed, selected=[key])
        self.assertEqual(self.start(plan), receipt)
        self.space = Workspace(self.space.path, self.mode, enabled=True)
        self.member = Session(self.space, self.member.token)
        self.assertEqual(self.member("status", id=job), failed)
        self.assertEqual(self.member("subscription_inbox")["items"], refreshed["items"])
        self.assertFalse(self.space.step(worker))
        self.assertEqual(worker.call_args_list, failed_calls)

        retried = self.member("retry", id=job)
        self.assertEqual((retried["id"], retried["state"], retried["stage"]), (job, "queued", stage))
        self.assertNotIn("error", retried)
        for _ in retry_calls:
            self.assertTrue(self.space.step(worker))
        self.assertEqual(worker.call_args_list, failed_calls + retry_calls)

        collected = self.check(source)
        self.assertEqual([(item["id"], item["title"], item["state"], item["job"])
                          for item in collected["items"]], [(key, "节目新标题", "collected", job)])
        self.assert_problem(409, "item_changed", self.plan, collected, selected=[key])
        jobs = self.member("jobs")["items"]
        self.assertEqual([(item["id"], item["title"], item["allowAudio"]) for item in jobs],
                         [(job, "条目", False)])
        reopened = Session(Workspace(self.space.path, self.mode, enabled=True), self.member.token)
        result = reopened("status", id=job)
        self.assertEqual((result["id"], result["state"], result["title"]), (job, "done", "条目"))
        for field, value in (caption | summary).items():
            self.assertEqual(result[field], value)
        self.assertNotIn("error", result)
        self.article.assert_not_called()

    def test_caption_pending_can_retry_and_reopen(self):
        self.assert_episode_failure_can_retry_and_reopen("captions_pending", "collect")

    def test_incomplete_captions_can_retry_and_reopen(self):
        self.assert_episode_failure_can_retry_and_reopen(
            "captions_incomplete", "collect", source="youtube", transcript="部分字幕", highlights="部分摘录",
        )

    def test_youtube_access_failure_can_retry_and_reopen(self):
        self.assert_episode_failure_can_retry_and_reopen("youtube_access", "collect")

    def test_network_failure_can_retry_and_reopen(self):
        self.assert_episode_failure_can_retry_and_reopen("unavailable", "collect")

    def test_youtube_rate_limit_can_retry_and_reopen(self):
        self.assert_episode_failure_can_retry_and_reopen("youtube_limited", "collect")

    def test_failed_episode_can_retry_and_stays_collected_on_refresh(self):
        self.assert_episode_failure_can_retry_and_reopen("no_captions", "collect")

    def test_model_failure_retries_summary_with_saved_caption(self):
        self.assert_episode_failure_can_retry_and_reopen("model_unavailable", "summarize")

    def test_single_clip_does_not_create_a_subscription(self):
        snapshot = self.member("subscription_clip", urls=[ARTICLE, WATCH, f"https://youtu.be/{VIDEO}"])
        self.assertEqual(len(snapshot["items"]), 2)
        # The two addresses of one video are one entry, named in the order they were given.
        ids = {item["url"]: item["id"] for item in snapshot["items"]}
        self.assertEqual(snapshot["clipped"], [ids[ARTICLE], "yt:" + VIDEO])
        self.assertFalse(self.member("subscription_sources")["sources"])
        self.assertFalse(self.owner("subscription_inbox")["items"])
        self.check(*snapshot["sources"])
        self.discover.assert_not_called()
        self.article.assert_not_called()
        plan = self.plan(snapshot, selected=[i["id"] for i in snapshot["items"]])
        self.confirm(plan)
        self.article.side_effect = lambda url: ("", "测试文稿")
        result = self.start(plan)
        self.assertEqual((len(result["documents"]),len(result["jobs"])), (1,1))

    def test_address_entered_by_hand_gets_the_title_of_its_page(self):
        box = self.member("subscription_clip", urls=[ARTICLE])
        item = next(item for item in box["items"] if item["url"] == ARTICLE)
        self.assertEqual(item["title"], ARTICLE)
        plan = self.plan(box, selected=[item["id"]])
        self.confirm(plan)
        self.article.side_effect = None
        self.article.return_value = "真正的标题", "正文"
        document = self.start(plan)["documents"][0]
        self.assertEqual(self.member("read", id=document)["title"], "真正的标题")
        self.assertIn("真正的标题", [item["title"] for item in self.member("subscription_inbox")["items"]])

    def test_revoked_between_two_articles(self):
        member_id = self.member("capabilities")["member"]
        source = self.source("bundle")
        self.feeds[source["url"]] = [entry(ARTICLE), entry(ARTICLE+"/2")]
        box = self.check(source)
        plan = self.plan(box, selected=[item["id"] for item in box["items"]])
        self.confirm(plan)
        def revoke(url):
            self.owner("revoke", id=member_id)
            return "", "first"
        self.article.side_effect = revoke
        self.assert_problem(403, "access_denied", self.start, plan)
        self.article.assert_called_once()

    def test_revocation_during_discovery_and_publication(self):
        for operation in ("subscription_check", "subscription_start"):
            with self.subTest(operation=operation):
                self.member = self.join("member")
                member_id = self.member("capabilities")["member"]
                source = self.source("revocation")
                self.feeds[source["url"]] = [entry(ARTICLE), entry(WATCH)]
                if operation == "subscription_check":
                    data = {"ids": [source["id"]]}
                    fetch = self.discover
                    response = [entry(ARTICLE)]
                else:
                    snapshot = self.check(source)
                    plan = self.plan(snapshot, selected=[item["id"] for item in snapshot["items"]])
                    self.confirm(plan)
                    data = {"plan": plan["plan"]}
                    fetch = self.article
                    response = "", "不得写入的正文"

                entered = Event()
                release = Event()

                def blocked(url):
                    entered.set()
                    if not release.wait(20):
                        raise TimeoutError("Fetch was not released")
                    return response

                with patch.object(fetch, "side_effect", blocked), ThreadPoolExecutor(max_workers=1) as pool:
                    pending = pool.submit(self.member, operation, **data)
                    try:
                        self.assertTrue(entered.wait(5), "Request never reached the fetch")
                        self.assertEqual(self.owner("revoke", id=member_id), {"revoked": True})
                    finally:
                        release.set()
                    self.assert_problem(403, "access_denied", pending.result, timeout=5)

                self.assert_problem(403, "access_denied", self.member, "subscription_inbox")
                with self.space.transaction() as db:
                    self.assertIsNone(db.execute("SELECT id FROM docs WHERE owner=?", (member_id,)).fetchone())
                    self.assertIsNone(db.execute("SELECT id FROM jobs WHERE owner=?", (member_id,)).fetchone())
                    self.assertIsNone(db.execute("SELECT id FROM feed_history WHERE owner=?", (member_id,)).fetchone())
                    if operation == "subscription_check":
                        self.assertIsNone(db.execute("SELECT source FROM feed_checks WHERE source=?",
                                                     (source["id"],)).fetchone())
                        self.assertIsNone(db.execute("SELECT id FROM feed_items WHERE source=?",
                                                     (source["id"],)).fetchone())
                    else:
                        receipt = db.execute("SELECT receipt FROM feed_plans WHERE id=?", (data["plan"],)).fetchone()
                        self.assertIsNone(receipt["receipt"])


class TeamSubscriptionFlow(SubscriptionFlowCases, unittest.TestCase):
    mode = "team"


class CloudSubscriptionFlow(SubscriptionFlowCases, unittest.TestCase):
    mode = "cloud"
