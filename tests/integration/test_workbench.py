"""Private schedules and transactional batch controls, with a deterministic service clock."""
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path
from unittest.mock import patch

from packages.foundation import automation
from packages.foundation.workspace import Problem, Workspace
from servers.service import Session


class WorkbenchCases:
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.path = root / 'private.sqlite'
        self.clock = 1800000000
        self.enterContext(patch('packages.foundation.subscription_flow.time.time', side_effect=lambda:self.clock))
        self.space = Workspace(self.path, self.mode, 'x'*32, enabled=True, quota=8)
        self.admin = Session(self.space,'x'*32)
        self.member = self.join('member')
        self.feed = self.source('podcast')
        self.table = self.enterContext(patch.object(automation.fetch,'discover',return_value=[]))

    def source(self,kind):
        return self.member("subscription_save", name="Test", url="https://news.example/"+kind, kind=kind)

    def join(self,role):
        code = self.admin("invite", role=role)["invitation"]
        return Session(self.space,self.space.call("join",code,{})["token"])

    def schedule(self,rev=0,minutes=60,auto=True,user=None):
        return (user or self.member)("subscription_schedule",ids=[self.feed["id"]],revisions=[rev],
                                    interval=minutes,autoCollect=auto)["sources"][0]

    def entry(self,key,offset=-1):
        return dict(url="https://youtu.be/"+key,title=key,
                    published=datetime.fromtimestamp(self.clock+offset,timezone.utc).isoformat())

    def tick(self):
        return automation.tick(self.space,lambda:self.clock)

    def jobs(self):
        return self.member("jobs")["items"]

    def batch(self,action,items):
        return self.member("job_batch",action=action,items=[
            dict(id=i["id"],revision=i["revision"]) for i in items])["items"]

    def test_future_only_persistent_and_ignores_previous(self):
        self.schedule()
        self.table.return_value=[self.entry("abcdefghijk")]
        self.assertTrue(self.tick())
        self.assertFalse(self.tick())
        self.assertFalse(self.jobs())
        self.space = Workspace(self.path,self.mode,enabled=True)
        self.clock+=3601
        self.table.return_value=[self.entry("abcdefghijk"),self.entry("Zabcdefghij"),self.entry("Yabcdefghij",40)]
        self.tick()
        self.assertEqual([j['video'] for j in self.jobs()],["Zabcdefghij"])
        self.assertFalse(self.jobs()[0]['allowAudio'])
        self.clock+=3601
        self.tick()
        self.assertEqual(len(self.jobs()),1)
        self.assertEqual(self.schedule(1,0,False)["nextCheck"],0)
        self.clock+=86400
        self.assertFalse(self.tick())

    def test_new_between_activation_and_first_check(self):
        self.schedule()
        self.clock += 60
        self.table.return_value = [self.entry("abcdefghijk", -60), self.entry("Zabcdefghij")]
        self.tick()
        self.assertEqual([job["video"] for job in self.jobs()], ["Zabcdefghij"])
        self.clock += 3601
        self.tick()
        self.assertEqual(len(self.jobs()), 1)

    def test_item_listed_after_its_publication_time_is_still_collected(self):
        self.schedule()
        self.clock += 7200
        self.tick()
        # Published before the last check, but first listed by the feed after it.
        self.clock += 3601
        late, earlier = self.entry("Zabcdefghij", -3700), self.entry("Yabcdefghij", -20000)
        self.table.return_value = [late, earlier]
        self.tick()
        self.assertEqual([job["video"] for job in self.jobs()], ["Zabcdefghij"])
        self.clock += 3601
        self.tick()
        self.assertEqual(len(self.jobs()), 1)

    def test_changed_interval_keeps_collecting_from_the_first_activation(self):
        self.schedule()
        self.tick()
        # Published before the interval changes and first seen after it.
        self.clock += 1800
        self.table.return_value = [self.entry("abcdefghijk", -600)]
        self.schedule(1, 1440)
        self.tick()
        self.assertEqual([job["video"] for job in self.jobs()], ["abcdefghijk"])
        # Turning it off and on again starts anew.
        self.schedule(2, 1440, False)
        self.clock += 1800
        self.table.return_value = [self.entry("Zabcdefghij", -600)]
        self.schedule(3, 1440)
        self.tick()
        self.assertEqual(len(self.jobs()), 1)

    def test_default_manual_and_discovery_only(self):
        self.assertFalse(self.tick())
        self.schedule(auto=False)
        self.tick()
        self.clock+=3601
        self.table.return_value=[self.entry("abcdefghijk")]
        self.tick()
        self.assertEqual(self.jobs(),[])
        box=self.member("subscription_inbox")
        self.assertEqual(box['items'][0]['state'],'new')
        self.assertEqual(box['sources'][0]['lastRun'],'checked')

    def test_revoked_during_fetch(self):
        self.schedule()
        identity = self.member("capabilities")["member"]
        def revoke(url):
            self.admin("revoke",id=identity)
            return [self.entry("abcdefghijk")]
        self.table.side_effect=revoke
        self.tick()
        self.assertFalse(self.tick())
        with self.space.transaction() as c:
            for table in ('feed_items','jobs','feed_checks'):
                self.assertEqual(c.execute('select count(*) from '+table).fetchone()[0],0)

    def test_disabled_during_fetch(self):
        self.schedule()
        def disable(url):
            self.schedule(1,0,False)
            return [self.entry("abcdefghijk")]
        self.table.side_effect=disable
        self.tick()
        self.assertFalse(self.member("subscription_inbox")["items"])

    def test_error_retains_items_and_respects_quota(self):
        self.schedule()
        self.table.return_value=[self.entry('abcdefghijk')]
        self.tick()
        self.clock+=3601
        self.table.side_effect=TimeoutError()
        self.tick()
        box=self.member('subscription_inbox')
        self.assertEqual(box['sources'][0]['lastRun'],'failed')
        self.assertEqual(len(box['items']),1)
        self.clock+=3601
        self.space.quota=1
        self.table.side_effect=None
        self.table.return_value=[self.entry('Zabcdefghij'),self.entry('Xabcdefghij')]
        self.tick()
        source=self.member('subscription_inbox')['sources'][0]
        self.assertEqual((source['lastRun'],source['lastQueued']),('quota',1))
        self.assertEqual(len(self.jobs()),1)

    def test_policy_scope_and_stale_edits(self):
        for user in (self.join('guest'),self.admin):
            with self.assertRaises(Problem):self.schedule(user=user)
        for minutes in (True,1,-1,0,360.0):
            with self.assertRaises(Problem):self.schedule(minutes=minutes)
        self.schedule()
        with self.assertRaisesRegex(Problem,'revision_conflict'):self.schedule()
        self.feed=self.source('info')
        with self.assertRaises(Problem):self.schedule()

    def test_atomic_batch_and_stale_replay(self):
        for i in range(3):
            self.member('submit',request=str(i),video='abcdefghij'+str(i))
        initial=self.jobs()
        self.batch('pause',initial[:1])
        with self.assertRaisesRegex(Problem,'job_changed'):self.batch('pause',initial[::-1])
        self.assertEqual([j['state'] for j in self.jobs()],['paused','queued','queued'])
        self.batch('resume',self.jobs()[:1])
        with self.assertRaisesRegex(Problem,'job_changed'):self.batch('pause',initial)
        stopped=self.batch('cancel',self.jobs())
        self.space.quota=5
        with self.assertRaisesRegex(Problem,'quota_exhausted'):self.batch('retry',stopped)
        self.assertEqual(self.jobs(),stopped)
        self.space.quota=6
        self.assertEqual({j['state'] for j in self.batch('retry',stopped)},{'queued'})
        self.assertEqual(self.member('capabilities')['remaining'],0)

    def test_rejects_duplicate_and_private_jobs(self):
        job=self.member('submit',video='abcdefghijk',request='m')
        other=self.admin('submit',video='abcdefghijk',request='o')
        for group in ([job,other],[job,job],[]):
            with self.assertRaises(Problem):self.batch('cancel',group)
        self.assertEqual(self.jobs()[0]['state'],'queued')


class Team(WorkbenchCases, unittest.TestCase):
    mode='team'


class Cloud(WorkbenchCases, unittest.TestCase):
    mode='cloud'
