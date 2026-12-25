"""A subscription that is a meeting: its talks, their tracks, and what new talks do."""
from unittest.mock import patch
import unittest

from packages.foundation import automation, subscription_flow
from tests.integration.test_subscription_flow import NOW, SubscriptionFlowCases as Base, entry

FIRST, SECOND, THIRD = "aaaaaaaaaaa", "bbbbbbbbbbb", "ccccccccccc"


def talk(video, track, number, title="议题"):
    return dict(title=title, url=f"https://www.youtube.com/watch?v={video}", published="", guid="", summary="", track=track, number=number)


class Meetings(unittest.TestCase):
    mode = "cloud"
    setUp, join, pair, source, discover_feed, check, plan, confirm, start, assert_problem = (
        getattr(Base, name) for name in ("setUp", "join", "pair", "source", "discover_feed", "check", "plan", "confirm", "start", "assert_problem"))

    def meeting(self, name="合成峰会", talks=(), **fields):
        self.pages = getattr(self, "pages", None) or self.enterContext(patch.object(subscription_flow.fetch, "meeting"))
        self.pages.side_effect = self.discover_feed
        source = self.member("subscription_save", **{**dict(name=name, kind="podcast", group="", meeting=True,
                                                            url=f"https://agenda.example.invalid/{len(self.feeds)}"), **fields})
        self.feeds[source["url"]] = list(talks)
        return source

    def collect(self, snapshot, *videos):
        plan = self.plan(snapshot, selected=["yt:" + video for video in videos])
        self.confirm(plan)
        jobs = self.start(plan)["jobs"]
        with self.space.transaction() as db:
            db.execute("UPDATE jobs SET state='done',transcript='正文' WHERE state<>'done'")
        return [job["id"] for job in jobs]

    def rows(self):
        return {row["id"]: row for row in self.member("shelf", query="", after="")["items"]}

    def test_talks_stand_in_their_track(self):
        source = self.meeting(talks=[talk(FIRST, "电网", 1), talk(SECOND, "", 2)])
        self.assertIs(source["meeting"], True)
        self.assertEqual(source["kind"], "podcast")
        first, second = self.collect(self.check(source), FIRST, SECOND)
        rows = self.rows()
        self.assertEqual([rows[first][name] for name in ("category", "source", "track", "number")], ["会议", "合成峰会", "电网", 1])
        self.assertEqual((rows[second]["track"], rows[second]["number"]), ("", 2))
        # The agenda was changed. Talks that are here already follow it.
        self.feeds[source["url"]] = [talk(SECOND, "排水", 1), talk(FIRST, "高温", 2)]
        self.check(source)
        rows = self.rows()
        self.assertEqual((rows[first]["track"], rows[second]["track"]), ("高温", "排水"))
        self.member("subscription_unsubscribe", id=source["id"], revision=source["revision"])
        self.assertEqual(self.rows()[first]["track"], "高温")

    def test_a_talk_of_two_meetings_keeps_the_track_of_its_own(self):
        source = self.meeting(talks=[talk(FIRST, "电网", 1)])
        job, = self.collect(self.check(source), FIRST)
        self.member("subscription_unsubscribe", id=source["id"], revision=source["revision"])
        self.check(self.meeting("另一场", [talk(FIRST, "别的分会", 9)]))
        self.assertEqual((self.rows()[job]["source"], self.rows()[job]["track"]), ("合成峰会", "电网"))

    def test_only_what_the_agenda_adds_later_is_collected_by_itself(self):
        source = self.meeting(talks=[talk(FIRST, "电网", 1)])
        self.member("subscription_schedule", ids=[source["id"]], revisions=[0], interval=60, autoCollect=True)
        self.assertTrue(automation.tick(self.space, clock=lambda: NOW + 1))
        self.assertEqual(self.member("subscription_inbox")["items"][0]["state"], "unknown")
        self.feeds[source["url"]].append(talk(SECOND, "排水", 2))
        self.assertTrue(automation.tick(self.space, clock=lambda: NOW + 7200))
        states = {item["video"]: item["state"] for item in self.member("subscription_inbox")["items"]}
        self.assertEqual(states, {FIRST: "unknown", SECOND: "processing"})
        # The day on which a talk was found stays.
        found = {item["video"]: item["published"] for item in self.member("subscription_inbox")["items"]}
        self.assertTrue(automation.tick(self.space, clock=lambda: NOW + 14400))
        self.assertEqual(found, {item["video"]: item["published"] for item in self.member("subscription_inbox")["items"]})

    def test_a_podcast_becomes_a_meeting_and_back(self):
        show = self.source("show", "podcast")
        self.assertIs(show["meeting"], False)
        self.feeds[show["url"]] = [entry(f"https://www.youtube.com/watch?v={FIRST}")]
        job, = self.collect(self.check(show), FIRST)
        self.assertEqual(self.rows()[job]["category"], "播客")
        self.assertNotIn("track", self.rows()[job])
        edit = lambda source, **more: self.member("subscription_save", id=source["id"], revision=source["revision"], name=source["name"], group="", **more)
        show = edit(show, meeting=True)
        self.assertIs(show["meeting"], True)
        self.assertEqual(self.rows()[job]["category"], "会议")
        # A client that does not know meetings changes nothing about them.
        show = edit(show)
        self.assertIs(show["meeting"], True)
        self.assertIs(edit(show, meeting=False)["meeting"], False)
        self.assertEqual(self.rows()[job]["category"], "播客")

    def test_refused(self):
        self.assert_problem(400, "invalid_request", self.meeting, kind="info")
        self.assert_problem(400, "invalid_request", self.meeting, meeting=1)
        news = self.source("news")
        self.assert_problem(400, "invalid_request", self.member, "subscription_save", id=news["id"], revision=news["revision"], name="news", group="", meeting=True)

    def test_tracks_are_private(self):
        source = self.meeting(talks=[talk(FIRST, "电网", 1)])
        self.collect(self.check(source), FIRST)
        other = self.join("member")
        self.member, mine = other, self.member
        theirs = self.meeting("另一场", [talk(FIRST, "别的分会", 9)])
        job, = self.collect(self.check(theirs), FIRST)
        self.assertEqual(self.rows()[job]["track"], "别的分会")
        self.assertEqual([row["track"] for row in mine("shelf", query="", after="")["items"]], ["电网"])
        self.assertIs(mine("capabilities")["subscriptionMeetings"], True)


if __name__ == "__main__":
    unittest.main()
