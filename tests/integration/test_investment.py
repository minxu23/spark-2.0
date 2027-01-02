"""Research projects on temporary Team and Cloud workspaces: access, materials, replay, tracking and export."""
import base64
import io
import json
import secrets
import sqlite3
import tempfile
import time
import unittest
import zipfile
from contextlib import closing
from pathlib import Path
from unittest import mock

from packages.foundation import investment, restoration
from packages.foundation import investment_rules as rules
from packages.foundation import subscription_history as history
from packages.foundation.workspace import Problem, Workspace
from servers.service import Session

ZONE = "Asia/Shanghai"
BODY = "第三季度业绩公告\n\n单季毛利率为 38%，上年同期为 41%。\n\n公司称降价影响将持续。"


class Base:
    mode = "team"

    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.path, self.count = root / "space.sqlite", 0
        token = secrets.token_urlsafe(32)
        self.space = Workspace(self.path, self.mode, owner=token)
        self.owner = Session(self.space, token)
        self.lead, self.lead_id = self.join()
        self.peer, self.peer_id = self.join()

    def join(self, role="member"):
        info = self.space.call("join", self.owner("invite", role=role)["invitation"], {})
        return Session(self.space, info["token"]), info["id"]

    def request(self):
        self.count += 1
        return f"r-{self.count}"

    def reject(self, reason, session, op, **data):
        with self.assertRaises(Problem) as error:
            session("investment_" + op, **data)
        self.assertEqual(error.exception.reason, reason)
        return error.exception

    def create(self, session=None, kind="enterprise", name="封装产线"):
        return (session or self.lead)("investment_create", request=self.request(), kind=kind, data={"name": name, "timezone": ZONE})["id"]

    def write(self, session, project, *changes, **more):
        return session("investment_write", id=project, request=self.request(),
                       changes=[dict(type=kind, id=key, base=base, data=data) for kind, key, base, data in changes], **more)

    def team(self, project, *people):
        values = [dict(member=self.lead_id, name="负责人", access="lead", duties=["recorder"])]
        values += [dict(member=who, name="", access=access, duties=duties) for who, access, duties in people]
        seq = self.lead("investment_get", id=project)["project"]["seq"]
        return self.lead("investment_members", id=project, rev=seq, request=self.request(), members=values)

    def put(self, session, key, body=BODY, base=0, title="第三季度业绩公告"):
        return session("put", id=key, base=base, title=title, body=body, request=self.request())["rev"]

    def add(self, session, project, material="m1", **options):
        return session("investment_material_add", id=project, request=self.request(), material=dict(id=material, **options))

    def rows(self, sql, *args):
        with self.space.transaction() as c:
            return [tuple(row) for row in c.execute(sql, args)]


def thesis(owner, **more):
    return dict(dict(statement="毛利率稳定在 40% 以上", status="pending", owner=owner), **more)


METRIC = dict(name="毛利率", unit="%", scope="consolidated", span="single")
RULE = dict(metric="gm", op="lt", threshold="40", periods=2, period="quarter")


def quarter(n, value, **more):
    end = {1: "03-31", 2: "06-30", 3: "09-30", 4: "12-31"}[n]
    return dict(dict(metric="gm", kind="actual", confirmed=True, value=value,
                     period=dict(type="quarter", year=2026, n=n, end="2026-" + end)), **more)


class TeamProjects(Base, unittest.TestCase):
    def phone(self, session):
        device = Session(self.space, self.space.call("redeem", session("pair")["pairing"], {"label": "手机"})["token"])
        return device, next(item["id"] for item in session("devices")["items"])

    def test_a_phone_has_the_rights_of_its_person_and_only_what_its_pages_need(self):
        project = self.create(kind="security")
        mine, key = self.phone(self.lead)
        other, _ = self.phone(self.peer)
        boss, _ = self.phone(self.owner)
        for session in (other, boss):
            for op, data in (("get", {}), ("write", dict(request="x", changes=[])), ("material_read", dict(material="m"))):
                self.reject("not_found", session, op, id=project, **data)
            self.assertEqual(session("investment_today")["items"], [])
        self.put(self.lead, "a")
        self.put(self.peer, "b")
        got = self.write(mine, project, ("thesis", "t1", 0, thesis(self.lead_id)),
                         ("evidence", "e1", 0, dict(material="m1", position=dict(section="body", paragraph=1), nature="third")),
                         ("link", "l1", 0, dict(evidence="e1", target=dict(type="thesis", id="t1"), relation="supports")),
                         material=dict(id="m1", source=dict(kind="doc", id="a", rev=1)))
        self.assertEqual(got["material"], "m1")
        self.assertIn("38%", mine("investment_material_read", id=project, material="m1")["body"])
        # A review on both sides at once does not overwrite the other one.
        self.write(self.lead, project, ("thesis", "t1", 1, thesis(self.lead_id, status="partial", reason="电脑上改的")))
        self.reject("revision_conflict", mine, "write", id=project, request="late", changes=[
            dict(type="thesis", id="t1", base=1, data=thesis(self.lead_id, status="supported", reason="手机上改的"))])
        # The article of somebody else stays out, as it does for the person.
        self.reject("not_found", mine, "write", id=project, request="b", material=dict(id="m2", source=dict(kind="doc", id="b", rev=1)))
        for name, change in (("deleting", dict(type="link", id="l1", base=1, data=None)),
                             ("other type", dict(type="condition", id="c1", base=0, data={})),
                             ("no type", dict(type=["thesis"], id="c1", base=0, data={})),
                             ("resolution", dict(type="decision", id="d1", base=0, data=dict(kind="resolution", conclusion="approved", reason="理由")))):
            with self.subTest(name):
                self.reject("primary_only", mine, "write", id=project, request=name, changes=[change])
        for option in (dict(model="external"), dict(export=True), dict(viewers=[]), dict(category="news"), dict(text="正文", kind="manual", title="t")):
            self.reject("primary_only", mine, "write", id=project, request="m", material=dict(id="m3", source=dict(kind="doc", id="a", rev=1), **option))
        # A project of the phone brings the text it kept, and still decides nothing about its use.
        kept = dict(id="m4", kind="document", title="手机里的一篇", text="手机里保存的正文。", summary="")
        got = self.write(mine, project, ("evidence", "e2", 0, dict(material="m4", position=dict(section="body", paragraph=0), nature="third")), material=kept)
        self.assertEqual(got["material"], "m4")
        self.assertIn("手机里保存的正文", mine("investment_material_read", id=project, material="m4")["body"])
        for option in (dict(model="external"), dict(export=True), dict(viewers=[]), dict(file="0" * 64)):
            self.reject("primary_only", mine, "write", id=project, request="n", material=dict(kept, id="m5", **option))
        for op in investment.OPERATIONS:
            if op not in investment.PHONE:
                self.reject("primary_only", mine, op.removeprefix("investment_"), id=project)
        # Nothing is left once the pairing has ended.
        self.lead("unpair", id=key)
        for op in investment.PHONE:
            self.assertEqual(self.reject_any(mine, op, id=project), 403)

    def reject_any(self, session, op, **data):
        with self.assertRaises(Problem) as error:
            session(op, **data)
        return error.exception.code

    def test_a_phone_that_only_reads_a_project_cannot_write(self):
        project = self.create()
        self.team(project, (self.peer_id, "read", []))
        phone, _ = self.phone(self.peer)
        self.assertEqual(phone("investment_get", id=project)["project"]["access"], "read")
        self.reject("read_only", phone, "write", id=project, request="x", changes=[dict(type="task", id="k", base=0, data=dict(
            question="问题", owner=self.peer_id, blocking=False, state="open"))])
        self.team(project)
        self.reject("not_found", phone, "get", id=project)

    def test_only_participants_know_a_project_exists(self):
        project = self.create()
        guest, _ = self.join("guest")
        device = Session(self.space, self.space.call("redeem", self.lead("pair")["pairing"], {"label": "平板"})["token"])
        for session, reason in ((guest, "access_denied"), (device, None)):
            self.assertEqual(session("capabilities")["investment"], dict(version=1, projects=False, outlook=False, renewal=False, funding=False, analysis=False, review=False, excerpts=False, categories=False, competition=False, participants=False, tracking=False, phone=reason is None, upload=reason is None))
            if reason:
                self.reject(reason, session, "list")
        # A paired phone sees what its person sees, and nothing more.
        self.assertEqual(device("investment_list"), self.lead("investment_list"))
        self.assertTrue(self.peer("capabilities")["investment"]["participants"])
        for session in (self.owner, self.peer):
            self.assertEqual(session("investment_list"), dict(items=[], next=None))
            self.assertEqual(session("investment_today")["items"], [])
            for op, data in (("get", {}), ("history", dict(at=1)), ("write", dict(request="x", changes=[])),
                             ("material_read", dict(material="m")), ("context", dict(materials=["m"], destination="local")),
                             ("export", {}), ("mark", dict(seen=1)), ("members", {}),
                             ("project_save", dict(rev=1, request="x", state="archived")),
                             ("track", dict(source="s", keywords=[], enabled=True)),
                             ("material_withdraw", dict(material="m", request="x"))):
                missing = self.reject("not_found", session, op, id="absent", **data)
                hidden = self.reject("not_found", session, op, id=project, **data)
                self.assertEqual((missing.code, vars(missing)), (hidden.code, vars(hidden)))

    def test_roles(self):
        project = self.create()
        self.write(self.lead, project, ("thesis", "t1", 0, thesis(self.lead_id)))
        self.team(project, (self.peer_id, "read", []))
        self.assertEqual(self.peer("investment_get", id=project)["project"]["access"], "read")
        self.reject("read_only", self.peer, "write", id=project, request="q1", changes=[])
        self.reject("read_only", self.peer, "members", id=project)
        self.team(project, (self.peer_id, "edit", []))
        changed = dict(type="thesis", id="t1", base=1, data=thesis(self.lead_id, status="supported", reason="数据改善"))
        self.reject("not_responsible", self.peer, "write", id=project, request="q2", changes=[changed])
        resolution = dict(type="decision", id="d1", base=0, data=dict(kind="resolution", conclusion="deferred", reason="等待验收"))
        self.reject("not_recorder", self.peer, "write", id=project, request="q3", changes=[resolution])
        self.team(project, (self.peer_id, "edit", ["recorder"]))
        self.peer("investment_write", id=project, request="q4", changes=[resolution])
        self.reject("read_only", self.peer, "project_save", id=project, rev=1, request="q5", state="archived")
        # Someone removed sees nothing at the next request.
        self.team(project)
        self.reject("not_found", self.peer, "get", id=project)
        record = next(item for item in self.lead("investment_get", id=project)["records"] if item["id"] == "d1")
        self.assertEqual(record["author"], self.peer_id)

    def test_a_correction_of_a_correction_stays_with_the_recorder(self):
        project = self.create()
        self.team(project, (self.peer_id, "edit", []))
        note = lambda about, kind="correction": dict(kind=kind, about=about, reason="写错了")
        self.write(self.lead, project, ("decision", "d1", 0, dict(kind="resolution", conclusion="deferred", reason="暂缓")))
        self.write(self.lead, project, ("decision", "d2", 0, note("d1")))
        for about in ("d1", "d2"):
            self.reject("not_recorder", self.peer, "write", id=project, request=self.request(),
                        changes=[dict(type="decision", id="d3", base=0, data=note(about))])
        self.write(self.peer, project, ("decision", "d3", 0, note("d2", "outcome")))
        # Two corrections that point at each other lead nowhere.
        self.write(self.peer, project, ("decision", "x1", 0, note("x2")), ("decision", "x2", 0, note("x1")))
        self.write(self.peer, project, ("decision", "x3", 0, note("x1")))

    def test_participants(self):
        project = self.create()
        _, guest = self.join("guest")
        seq = self.lead("investment_get", id=project)["project"]["seq"]
        me = dict(member=self.lead_id, name="", access="lead", duties=[])
        other = dict(member=self.peer_id, name="", access="edit", duties=[])
        for people in ([other], [me, dict(other, access="lead")], [me, me], [me, dict(other, member=guest)],
                       [me, dict(other, member="nobody")], [me, dict(other, access="read", duties=["recorder"])]):
            self.reject("invalid_request", self.lead, "members", id=project, rev=seq, request=self.request(), members=people)
        self.reject("revision_conflict", self.lead, "members", id=project, rev=seq - 1, request=self.request(), members=[me])
        self.assertNotIn(guest, [item["member"] for item in self.lead("investment_members", id=project)["candidates"]])
        self.reject("personal_project", self.lead, "members", id=self.create(kind="security"))

    def test_a_competition_project_can_be_shared_and_has_no_trades(self):
        project = self.create(kind="competition", name="封装行业对手")
        self.assertEqual(self.lead("investment_get", id=project)["project"]["kind"], "competition")
        self.assertEqual(self.lead("investment_get", id=project)["records"], [])
        self.team(project, (self.peer_id, "edit", []))
        self.put(self.peer, "doc")
        self.add(self.peer, project, source=dict(kind="doc", id="doc", rev=1))
        self.assertEqual(self.peer("investment_get", id=project)["materials"][0]["model"], "none")
        diary = dict(kind="diary", action="respond", reason="对手降价 8%", date="2026-11-01")
        self.write(self.peer, project, ("decision", "d1", 0, diary))
        for change in (dict(diary, action="buy"), dict(kind="resolution", conclusion="deferred", reason="暂缓")):
            with self.assertRaises(Problem) as error:
                self.write(self.lead, project, ("decision", "d2", 0, change))
            self.assertEqual(error.exception.reason, "invalid_request")
        self.reject("invalid_request", self.lead, "create", request=self.request(), kind="other", data={"name": "甲", "timezone": ZONE})

    def test_an_option_stored_before_competition_projects_refused_them_still_opens(self):
        project = self.create(kind="competition", name="封装行业对手")
        kept = dict(type="option", id="o1", rev=1, at=1, author=self.lead_id, seq=2, data=dict(name="跟进降价"))
        with mock.patch.object(rules.Project, "stage", return_value=[kept]):
            self.write(self.lead, project, ("option", "o1", 0, kept["data"]))
        self.assertEqual([item["data"] for item in self.lead("investment_get", id=project)["records"]], [kept["data"]])
        with self.assertRaises(Problem):
            self.write(self.lead, project, ("option", "o2", 0, kept["data"]))
        self.write(self.lead, project, ("decision", "d1", 0, dict(kind="diary", action="respond", reason="对手降价", date="2026-11-01")))
        self.write(self.lead, project, ("option", "o1", 1, None))

    def test_numbers_and_zones_out_of_range_are_refused(self):
        project = self.create()
        for op, data in (("get", dict(since=1 << 70)), ("get", dict(after=1 << 63)), ("history", dict(at=5, after=1 << 70)),
                         ("history", dict(at=1 << 39)), ("history", dict(at=253402300799))):
            self.reject("invalid_request", self.lead, op, id=project, **data)
        for kind in ([], {}, None):
            self.reject("invalid_request", self.lead, "history", id=project, type=kind, record="r")
            self.reject("invalid_request", self.lead, "write", id=project, request="r", changes=[dict(type=kind, id="r", base=0, data={})])
        self.lead("investment_history", id=project, at=investment.MAX_MOMENT)
        for zone in ("Asia/Nowhere", "America/Argentina", "Asia/Shanghai\0"):
            self.reject("invalid_request", self.lead, "create", request=self.request(), kind="security", data=dict(name="甲", timezone=zone))

    def test_nobody_can_take_a_material_from_the_others(self):
        project = self.create()
        other, other_id = self.join()
        self.team(project, (self.peer_id, "edit", []), (other_id, "edit", []))
        self.add(self.lead, project, text="甲", title="公告", kind="manual")
        self.add(self.peer, project, "mine", text="乙", title="笔记", kind="manual", viewers=[self.peer_id])
        report = dict(title="摘要", materials=["mine"], asOf="2026-01-01")
        change = lambda base, **more: [dict(type="report", id="r", base=base, data=dict(report, **more))]
        self.reject("not_owner", self.peer, "write", id=project, request="a", changes=change(0, material="m1"))
        self.add(other, project, "theirs", text="丙", title="报告", kind="manual")
        self.write(other, project, ("report", "r", 0, dict(report, material="theirs", materials=["m1"])))
        # Naming another source later would close it in the same way. Other changes stay possible.
        self.reject("not_owner", self.peer, "write", id=project, request="b", changes=change(1, material="theirs", materials=["m1", "mine"]))
        self.write(self.peer, project, ("report", "r", 1, dict(report, title="新标题", material="theirs", materials=["m1"])))
        self.peer("investment_material_withdraw", id=project, material="mine", request="c", confirm=True)
        for key in ("m1", "theirs"):
            self.lead("investment_material_read", id=project, material=key)

    def test_a_restored_backup_keeps_later_changes_of_access(self):
        project = self.create()
        self.team(project, (self.peer_id, "edit", []))
        backup = self.path.with_suffix(".backup")
        with closing(sqlite3.connect(self.path)) as c, closing(sqlite3.connect(backup)) as copy:
            c.backup(copy)
        seq = self.lead("investment_get", id=project)["project"]["seq"]
        self.lead("investment_members", id=project, rev=seq, request="hand-over", members=[
            dict(member=self.peer_id, name="", access="lead", duties=["recorder"]), dict(member=self.lead_id, name="", access="read", duties=[])])
        restored = Workspace(backup, self.mode)
        restoration.settle(restored, self.path)
        with restored.transaction() as c:
            self.assertEqual({tuple(row) for row in c.execute("SELECT member,access FROM investment_members")},
                             {(self.peer_id, "lead"), (self.lead_id, "read")})
            self.assertEqual(c.execute("SELECT lead FROM investment_projects").fetchone()[0], self.peer_id)

    def test_materials_carry_a_category(self):
        project = self.create()
        self.assertTrue(self.lead("capabilities")["investment"]["categories"])
        self.add(self.lead, project, text="甲", title="公告", kind="manual", category="disclosure")
        self.add(self.lead, project, "m2", text="乙", title="笔记", kind="manual")
        shown = lambda: {item["id"]: item.get("category") for item in self.lead("investment_get", id=project)["materials"]}
        self.assertEqual(shown(), dict(m1="disclosure", m2=None))
        save = lambda **more: self.lead("investment_material_save", id=project, request=self.request(), model="none", export=False, **more)
        save(material="m2", category="news")
        save(material="m1")
        self.assertEqual(shown(), dict(m1="disclosure", m2="news"))
        save(material="m1", category="")
        self.assertEqual(shown(), dict(m1=None, m2="news"))
        for value in ("secret", 3, ["news"]):
            self.reject("invalid_request", self.lead, "material_save", id=project, request="x", material="m1", model="none", export=False, category=value)

    def test_a_full_disk_stops_new_content_but_not_withdrawals(self):
        project = self.create()
        self.add(self.lead, project, text="甲", title="公告", kind="manual")
        with mock.patch.object(Workspace, "has_room", return_value=False):
            self.reject("storage_full", self.lead, "write", id=project, request="a", changes=[])
            self.reject("storage_full", self.lead, "create", request="b", kind="security", data={})
            self.lead("investment_material_withdraw", id=project, material="m1", request="c", confirm=True)

    def test_old_versions_count_towards_the_size_of_a_project(self):
        project = self.create()
        self.write(self.lead, project, ("thesis", "t1", 0, thesis(self.lead_id)))
        self.add(self.lead, project, text="甲", title="公告", kind="manual")
        with mock.patch.object(investment, "MAX_HISTORY", 700):
            self.write(self.lead, project, ("thesis", "t1", 1, None))
            self.reject("project_limit", self.lead, "write", id=project, request="a",
                        changes=[dict(type="thesis", id="t1", base=2, data=thesis(self.lead_id, reason="重新提出" * 80))])
            self.lead("investment_material_withdraw", id=project, material="m1", request="b", confirm=True)

    def test_many_conditions_stay_fast(self):
        project = self.create(kind="security")
        self.write(self.lead, project, ("metric", "gm", 0, METRIC))
        with self.space.transaction() as c:
            seq = c.execute("SELECT rev FROM investment_projects WHERE id=?", (project,)).fetchone()[0]
            rows = [("observation", f"o{n}", dict(metric="gm", kind="actual", confirmed=True, value=str(n),
                     period=dict(type="month", year=1950 + n // 12, n=n % 12 + 1, end="2000-01-01"))) for n in range(2400)]
            rows += [("condition", f"c{n}", dict(text="低于下限", kind="metric", purpose="refute", owner=self.lead_id,
                      rule=dict(RULE, period="month"))) for n in range(2400)]
            c.executemany("INSERT INTO investment_records(project,type,id,rev,seq,at,author,data) VALUES(?,?,?,1,?,1,?,?)", [
                (project, kind, key, seq + n, self.lead_id, rules.compact(data)) for n, (kind, key, data) in enumerate(rows, 1)])
            c.execute("UPDATE investment_projects SET rev=? WHERE id=?", (seq + len(rows), project))
        started = time.perf_counter()
        self.write(self.lead, project, ("thesis", "t1", 0, thesis(self.lead_id)))
        self.assertLess(time.perf_counter() - started, 1.5)

    def test_lead_leaves(self):
        project, personal = self.create(), self.create(kind="security")
        self.put(self.peer, "doc")
        self.team(project, (self.peer_id, "edit", []))
        self.add(self.peer, project, source=dict(kind="doc", id="doc", rev=1))
        self.owner("revoke", id=self.lead_id, rev=1)
        self.assertTrue(self.peer("investment_get", id=project)["project"]["readonly"])
        self.reject("project_readonly", self.peer, "write", id=project, request="w", changes=[])
        self.reject("owner_only", self.peer, "orphans")
        listed = self.owner("investment_orphans")
        self.assertEqual(listed, dict(items=[dict(project=project, participants=[self.peer_id])]))
        self.assertNotIn("封装", json.dumps(listed, ensure_ascii=False))
        self.reject("not_found", self.owner, "orphans", project=personal, lead=self.peer_id)
        self.reject("unknown_member", self.owner, "orphans", project=project, lead="owner")
        self.owner("investment_orphans", project=project, lead=self.peer_id)
        self.reject("not_found", self.owner, "get", id=project)
        self.write(self.peer, project, ("thesis", "t1", 0, thesis(self.peer_id)))

    def test_material_stays_after_its_owner_leaves(self):
        project = self.create()
        self.put(self.peer, "doc")
        self.team(project, (self.peer_id, "edit", []))
        self.add(self.peer, project, source=dict(kind="doc", id="doc", rev=1))
        self.owner("revoke", id=self.peer_id, rev=1)
        view = self.lead("investment_get", id=project)
        self.assertEqual([item["member"] for item in view["members"]], [self.lead_id])
        self.assertIn("38%", self.lead("investment_material_read", id=project, material="m1")["body"])
        self.lead("investment_material_withdraw", id=project, material="m1", request="w", confirm=True)
        self.reject("material_withdrawn", self.lead, "material_read", id=project, material="m1")

    def test_shared_documents_stay_with_their_owner(self):
        project = self.create()
        rev = self.put(self.peer, "doc")
        self.peer("share", id="doc", rev=rev, scope="team")
        self.reject("not_owner", self.lead, "material_add", id=project, request="a",
                    material=dict(id="m1", source=dict(kind="doc", id="doc", rev=rev + 1)))
        self.put(self.lead, "mine")
        self.reject("revision_conflict", self.lead, "material_add", id=project, request="b",
                    material=dict(id="m1", source=dict(kind="doc", id="mine", rev=9)))
        self.lead("archive", id="mine", rev=1)
        self.reject("not_found", self.lead, "material_add", id=project, request="c",
                    material=dict(id="m1", source=dict(kind="doc", id="mine", rev=2)))

    def test_models_get_only_what_was_allowed(self):
        project = self.create()
        text = dict(kind="manual", title="摘录")
        self.add(self.lead, project, "none", text="甲", **text)
        self.add(self.lead, project, "local", text="乙", model="local", **text)
        self.add(self.lead, project, "open", text="丙", model="external", **text)
        keys = ["none", "local", "open", "absent"]

        def sent(destination):
            result = self.lead("investment_context", id=project, materials=keys, destination=destination)
            return [item["id"] for item in result["items"]], {item["id"]: item["reason"] for item in result["excluded"]}
        self.assertEqual(sent("external"), (["open"], dict(none="not_allowed", local="not_allowed", absent="missing")))
        self.assertEqual(sent("local"), (["local", "open"], dict(none="not_allowed", absent="missing")))
        # A report made from a restricted material is just as restricted.
        self.write(self.lead, project, ("report", "r1", 0, dict(title="简报", material="open", materials=["none"], asOf="2026-12-01")))
        self.assertEqual(sent("local")[0], ["local"])
        self.lead("investment_material_withdraw", id=project, material="none", request="w", confirm=True)
        self.assertEqual(sent("local")[1]["open"], "withdrawn")
        self.lead("investment_material_save", id=project, material="local", request="s", model="external", export=False)
        self.assertEqual(sent("external")[0], ["local"])

    def test_audit_keeps_the_topic_private(self):
        project = self.create(name="秘密并购")
        self.write(self.lead, project, ("thesis", "t1", 0, thesis(self.lead_id)))
        events = json.dumps(self.owner("audit"), ensure_ascii=False)
        self.assertIn("investment_write", events)
        for secret in (project, "秘密并购", "毛利率"):
            self.assertNotIn(secret, events)


class Projects(Base):
    def test_a_repeated_request_writes_once(self):
        first = self.lead("investment_create", request="c", kind="security", data=dict(name="云川", timezone=ZONE))
        self.assertEqual(self.lead("investment_create", request="c", kind="security", data=dict(name="云川", timezone=ZONE)), first)
        self.reject("request_changed", self.lead, "create", request="c", kind="security", data=dict(name="改名", timezone=ZONE))
        project, change = first["id"], [dict(type="thesis", id="t1", base=0, data=thesis(self.lead_id))]
        saved = self.lead("investment_write", id=project, request="w", changes=change)
        self.assertEqual(self.lead("investment_write", id=project, request="w", changes=change), saved)
        self.assertEqual(len(self.lead("investment_get", id=project)["records"]), 1)
        conflict = self.reject("revision_conflict", self.lead, "write", id=project, request="w2", changes=change)
        self.assertEqual((conflict.code, conflict.records), (409, ["thesis:t1"]))
        # One bad change stores nothing.
        self.reject("invalid_request", self.lead, "write", id=project, request="w3", changes=[
            dict(type="metric", id="gm", base=0, data=METRIC), dict(type="metric", id="bad", base=0, data={})])
        self.assertEqual(len(self.lead("investment_get", id=project)["records"]), 1)
        self.assertNotIn("毛利率", str(self.rows("SELECT * FROM investment_receipts")))

    def test_evidence_to_review(self):
        project = self.create(kind="security")
        self.put(self.lead, "doc", "---\nurl: https://example.com/q3\n发布日期: 2026-10-28\n---\n\n" + BODY)
        self.write(self.lead, project, ("metric", "gm", 0, METRIC), ("condition", "c1", 0, dict(
            text="连续两季低于 40%", kind="metric", purpose="review", rule=RULE, owner=self.lead_id)),
                   ("thesis", "t1", 0, thesis(self.lead_id, conditions=["c1"])), ("observation", "q2", 0, quarter(2, "39")))
        # The material and what quotes it arrive as one write.
        saved = self.write(self.lead, project, ("evidence", "e1", 0, dict(
            material="m1", position=dict(section="body", paragraph=2), nature="disclosed")),
            ("observation", "q3", 0, quarter(3, "38")), ("link", "l1", 0, dict(
                evidence="e1", target=dict(type="observation", id="q3"), relation="supports")),
            material=dict(id="m1", source=dict(kind="doc", id="doc", rev=1)))
        self.assertEqual((saved["material"], len(saved["signals"])), ("m1", 1))
        view = self.lead("investment_get", id=project)
        self.assertEqual(view["conditions"]["c1"]["outcome"], "triggered")
        item = view["materials"][0]
        self.assertEqual((item["origin"], item["published"], item["original"], item["model"], item["export"]),
                         ("https://example.com/q3", "2026-10-28", "same", "external", False))
        self.assertEqual([signal["result"] for signal in self.lead("investment_today")["items"][0]["signals"]], ["triggered"])
        self.write(self.lead, project, ("thesis", "t1", 1, thesis(self.lead_id, status="challenged", reason="连续两季低于 40%",
                                                                conditions=["c1"], signal=saved["signals"][0])))
        self.assertEqual(self.lead("investment_today")["items"][0]["signals"], [])
        self.assertEqual([row["data"]["status"] for row in self.lead(
            "investment_history", id=project, type="thesis", record="t1")["records"]], ["pending", "challenged"])
        # Changing the original leaves the frozen copy alone.
        self.put(self.lead, "doc", "全文重写", base=1)
        self.assertEqual(self.lead("investment_get", id=project)["materials"][0]["original"], "changed")
        self.assertIn("38%", self.lead("investment_material_read", id=project, material="m1")["body"])
        # Withdrawing removes the text everywhere. The figure stays, with its source named.
        effect = self.lead("investment_material_withdraw", id=project, material="m1", request="p")
        self.assertEqual(effect, dict(confirmed=False, evidence=1, observations=1, reports=0, derived=0, excerpts={"e1": "单季毛利率为 38%，上年同期为 41%。"}))
        self.lead("investment_material_withdraw", id=project, material="m1", request="w", confirm=True)
        view = self.lead("investment_get", id=project)
        self.assertEqual((view["locked"], view["conditions"]["c1"]["outcome"]), ([], "triggered"))
        self.assertEqual([(item["title"], item["readable"]) for item in view["materials"]], [(item["title"], False)])
        self.assertIn("e1", [evidence["id"] for evidence in view["records"] if evidence["type"] == "evidence" and evidence["data"]])
        self.assertEqual(self.rows("SELECT * FROM investment_texts"), [])
        self.assertEqual(view["materials"][0]["excerpts"], effect["excerpts"])
        self.assertNotIn("公司称降价影响将持续", json.dumps(view, ensure_ascii=False))
        self.reject("material_withdrawn", self.lead, "material_read", id=project, material="m1")
        sent = self.lead("investment_context", id=project, materials=["m1"], destination="local")
        self.assertEqual((sent["items"], sent["excluded"][0]["reason"]), ([], "withdrawn"))

    def test_since_returns_only_later_versions(self):
        project = self.create(kind="security")
        first = self.write(self.lead, project, ("thesis", "t1", 0, thesis(self.lead_id)), ("metric", "gm", 0, METRIC))
        self.write(self.lead, project, ("metric", "gm", 1, None))
        records = self.lead("investment_get", id=project, since=first["rev"])["records"]
        self.assertEqual([(item["type"], item["rev"], item["data"]) for item in records], [("metric", 2, None)])

    def test_pages_cover_every_version(self):
        project = self.create(kind="security")
        for batch in range(26):
            self.write(self.lead, project, *[("metric", f"m{batch}-{index}", 0, METRIC) for index in range(20)])
        first = self.lead("investment_get", id=project)
        second = self.lead("investment_get", id=project, after=first["next"])
        self.assertEqual((len(first["records"]), len(second["records"]), second["next"]), (500, 20, None))
        self.assertNotIn("materials", first)

    def test_the_past_leaves_out_later_additions(self):
        project = self.create(kind="security")
        day = 86_400
        start = int(time.time())
        with mock.patch("packages.foundation.workspace.time.time", return_value=start):
            self.write(self.lead, project, ("thesis", "t1", 0, thesis(self.lead_id)))
        with mock.patch("packages.foundation.workspace.time.time", return_value=start + 9 * day):
            self.write(self.lead, project, ("thesis", "t1", 1, thesis(self.lead_id, status="supported", reason="改善")))
            self.add(self.lead, project, "late", text="甲", kind="manual", title="旧报告", published="2020-01-01")
        past = self.lead("investment_history", id=project, at=start + day)
        self.assertEqual([item["rev"] for item in past["records"]], [1])
        self.assertEqual((past["materials"], [item["id"] for item in past["late"]]), ([], ["late"]))

    def test_a_project_names_what_it_studies(self):
        data = {"name": "固态电池", "timezone": ZONE, "topic": "技术研究"}
        project = self.lead("investment_create", request=self.request(), kind="security", data=data)["id"]
        self.assertEqual(self.lead("investment_list")["items"][0]["data"]["topic"], "技术研究")
        info = self.lead("investment_get", id=project)["project"]
        self.lead("investment_project_save", id=project, rev=info["seq"], request=self.request(), data=dict(data, topic="政策研究"))
        self.assertEqual(self.lead("investment_get", id=project)["project"]["data"]["topic"], "政策研究")
        self.assertEqual(self.reject("invalid_request", self.lead, "create", request=self.request(), kind="security",
                                     data=dict(data, topic="长" * 41)).field, "topic")

    def test_a_subject_keeps_its_records_under_a_new_name(self):
        project = self.create(kind="competition")
        seq = lambda: self.lead("investment_get", id=project)["project"]["seq"]
        data = lambda *subjects: dict(name="封装产线", timezone=ZONE, subjects=list(subjects))
        save = lambda *subjects: self.lead("investment_project_save", id=project, rev=seq(), request=self.request(), data=data(*subjects))
        alpha, beta = dict(id="s1", name="甲"), dict(id="s2", name="乙", standing="focus")
        self.assertEqual(self.reject("invalid_request", self.lead, "project_save", id=project, rev=seq(), request=self.request(),
                                     data=data(alpha, dict(beta, id="s1"))).field, "subjects.id")
        save(alpha, beta)
        self.write(self.lead, project, ("metric", "gm", 0, dict(METRIC, subject="s1")))
        self.assertEqual(self.reject("invalid_request", self.lead, "write", id=project, request=self.request(), changes=[
            dict(type="metric", id="x", base=0, data=dict(METRIC, subject="s3"))]).field, "subject")
        diary = lambda key: self.write(self.lead, project, ("decision", key, 0, dict(kind="diary", action="track", reason="先看")))
        frozen = lambda key: next(item for item in self.lead("investment_get", id=project)["records"] if item["id"] == key)["data"]["snapshot"]["subjects"]
        diary("d1")
        save(dict(alpha, name="甲集团"), beta)
        diary("d2")
        self.assertEqual((frozen("d1"), frozen("d2")), ([["s1", "甲"], ["s2", "乙"]], [["s1", "甲集团"], ["s2", "乙"]]))
        for kept in ([beta], [dict(name="甲集团"), beta]):
            refused = self.reject("subject_in_use", self.lead, "project_save", id=project, rev=seq(), request=self.request(), data=data(*kept))
            self.assertEqual(refused.records, ["metric:gm"])
        save(alpha)
        self.write(self.lead, project, ("metric", "gm", 1, METRIC))
        save(beta)

    def test_archived_projects_are_read_only(self):
        project = self.create(kind="security")
        self.add(self.lead, project, text="甲", kind="manual", title="摘录")
        seq = self.lead("investment_get", id=project)["project"]["seq"]
        saved = self.lead("investment_project_save", id=project, rev=seq, request="a", state="archived")
        self.reject("archived", self.lead, "write", id=project, request="b", changes=[dict(type="metric", id="gm", base=0, data=METRIC)])
        self.assertEqual(self.lead("investment_today")["items"], [])
        self.assertEqual(len(self.lead("investment_list", state="archived")["items"]), 1)
        self.reject("revision_conflict", self.lead, "project_save", id=project, rev=seq, request="c", state="active")
        self.lead("investment_material_withdraw", id=project, material="m1", request="d", confirm=True)
        self.lead("investment_project_save", id=project, rev=saved["seq"], request="e", state="active")

    def test_limits(self):
        project = self.create(kind="security")
        manual = dict(kind="manual", title="摘录")
        with mock.patch.object(rules, "MAX_TEXT", 8), mock.patch.object(rules, "MAX_TEXTS", 9), mock.patch.object(rules, "MAX_MATERIALS", 2):
            for text in ("甲乙丙", "甲", "乙", "丙"):
                try:
                    self.add(self.lead, project, "m" + rules.digest(text)[:6], text=text, **manual)
                except Problem as problem:
                    self.assertEqual((problem.code, problem.reason), (413, "project_limit"))
        self.assertEqual(len(self.lead("investment_get", id=project)["materials"]), 2)
        # The same version is frozen once.
        self.assertEqual(self.add(self.lead, project, "again", text="甲", **manual)["material"], "m" + rules.digest("甲")[:6])

    def test_tracked_sources(self):
        project = self.create(kind="security")
        source = self.lead("subscription_save", kind="info", name="行业新闻", url="https://feeds.example.invalid/a")["id"]
        other = self.lead("subscription_save", kind="info", name="第二来源", url="https://feeds.example.invalid/b")["id"]

        def check(key, items, at):
            with self.space.transaction() as c:
                row = c.execute("SELECT checked FROM feed_checks WHERE source=?", (key,)).fetchone()
                history.record_check(c, dict(id=key, checked=row["checked"] if row else 0), items and [
                    dict(url=f"https://example.com/{name}", title=name, guid="", published="2026-12-20T00:00:00Z") for name in items], at)

        def shown():
            item = self.lead("investment_today")["items"][0]
            return [update["title"] for update in item["updates"]], item["other"], [gap["gap"] for gap in item["gaps"]]
        now = int(time.time())
        self.reject("source_not_found", self.peer, "track", id=self.create(self.peer, "security"), source=source, keywords=[], enabled=True)
        for key in (source, other):
            self.lead("investment_track", id=project, source=key, keywords=["云川"], enabled=True)
        check(source, ["云川旧闻"], now)
        check(other, ["云川另一旧闻"], now)
        self.assertEqual(shown(), ([], 0, []))
        check(source, ["云川旧闻", "云川发布新品", "别家消息"], now + 1)
        check(other, ["云川另一旧闻", "云川发布新品"], now + 1)
        self.assertEqual(shown(), (["云川发布新品"], 1, []))
        check(source, None, now + 2)
        self.assertEqual(shown()[2], ["check_failed"])
        view = self.lead("investment_get", id=project)
        self.lead("investment_mark", id=project, seen=view["project"]["rev"])
        self.assertEqual(shown()[:2], ([], 0))
        self.assertEqual(self.lead("investment_get", id=project)["mark"]["confirmed"], 0)
        self.lead("investment_track", id=project, source=source, keywords=[], enabled=False)
        self.assertEqual(shown()[2], [])
        self.lead("subscription_unsubscribe", id=other, revision=1)
        self.assertEqual(shown()[2], ["removed"])

    def test_due_items_can_wait(self):
        project = self.create(kind="security")
        self.write(self.lead, project, ("task", "k1", 0, dict(question="核对口径", owner=self.lead_id, blocking=False, state="open", due="2026-01-01")))
        due = self.lead("investment_today")["items"][0]["due"]
        self.assertEqual([(item["label"], item["key"]) for item in due], [("核对口径", "due:task:k1:2026-01-01")])
        self.lead("investment_mark", id=project, hide=dict(key=due[0]["key"], until="2999-01-01"))
        self.assertEqual(self.lead("investment_today")["items"][0]["due"], [])

    def test_export_leaves_out_what_was_not_allowed(self):
        project = self.create(kind="security", name="云川/半导体")
        self.add(self.lead, project, "open", text="可以导出的正文", kind="manual", title="公开", export=True)
        self.add(self.lead, project, "kept", text="不能导出的正文", kind="manual", title="内部")
        self.write(self.lead, project, ("thesis", "t1", 0, thesis(self.lead_id)))
        excluded = [dict(id="kept", title="内部", reason="not_allowed")]
        self.assertEqual(self.lead("investment_export", id=project)["excluded"], excluded)
        result = self.lead("investment_export", id=project, confirm=True)
        archive = zipfile.ZipFile(io.BytesIO(base64.b64decode(result["zipBase64"])))
        texts = {name.split("/", 1)[1]: archive.read(name).decode() for name in archive.namelist()}
        self.assertNotIn("不能导出的正文", "".join(texts.values()))
        self.assertEqual(texts["原文/" + rules.digest("可以导出的正文") + ".txt"], "可以导出的正文")
        items = [item for line in texts["项目.jsonl"].splitlines() for item in json.loads(line)["items"]]
        self.assertEqual(items[0]["project"]["lead"], "local")
        self.assertEqual(items[-1]["record"]["data"]["owner"], "local")

    def test_a_deleted_report_record_frees_nothing(self):
        project = self.create(kind="security")
        for key, model, export in (("source", "none", False), ("report", "external", True), ("digest", "external", True)):
            self.add(self.lead, project, key, text="正文 " + key, kind="manual", title=key, model=model, export=export)
        made = lambda key, material, *cited: ("report", key, 0, dict(title=key, material=material, materials=list(cited), asOf="2026-12-22"))
        self.write(self.lead, project, made("r1", "report", "source"), made("r2", "digest", "report"))
        self.write(self.lead, project, ("report", "r1", 1, None), ("report", "r2", 1, None))
        sent = self.lead("investment_context", id=project, materials=["report", "digest"], destination="local")
        self.assertEqual({item["reason"] for item in sent["excluded"]}, {"not_allowed"})
        self.assertEqual(self.lead("investment_export", id=project)["materials"], 0)
        self.lead("investment_material_withdraw", id=project, material="source", request="w", confirm=True)
        for key in ("report", "digest"):
            self.reject("material_withdrawn", self.lead, "material_read", id=project, material=key)
        self.assertFalse(any(item["readable"] for item in self.lead("investment_get", id=project)["materials"]))

    def test_figures_outlive_a_withdrawn_material(self):
        project = self.create(kind="security")
        self.add(self.lead, project, "m1", text=BODY, kind="manual", title="公告", export=True)
        proof = dict(material="m1", position=dict(section="body", paragraph=1))
        self.write(self.lead, project, ("metric", "gm", 0, METRIC), ("observation", "o1", 0, quarter(3, "38.77")),
                   ("observation", "o2", 0, quarter(2, "36.55")),
                   ("condition", "c1", 0, dict(text="低于 40%", kind="metric", purpose="refute", owner=self.lead_id, rule=dict(RULE, periods=2))),
                   ("evidence", "e1", 0, dict(proof, nature="disclosed")),
                   ("link", "l1", 0, dict(evidence="e1", target=dict(type="observation", id="o1"), relation="supports")),
                   ("suggestion", "g1", 0, dict(proof, state="pending", model="fixture", proposal=dict(
                       type="observation", metric="gm", value="38.77", period=quarter(3, "0")["period"]))))
        self.write(self.lead, project, ("observation", "o1", 1, quarter(3, "38.66", correction="更正")))

        def archive():
            packed = self.lead("investment_export", id=project, confirm=True)["zipBase64"]
            with zipfile.ZipFile(io.BytesIO(base64.b64decode(packed))) as found:
                self.texts = [name for name in found.namelist() if "原文/" in name]
                return next(found.read(name).decode() for name in found.namelist() if name.endswith("项目.jsonl"))
        self.assertTrue(all(value in archive() for value in ("38.77", "38.66", "36.55")))
        self.lead("investment_material_withdraw", id=project, material="m1", request="w", confirm=True)
        text = archive()
        self.assertTrue(all(value in text for value in ("38.77", "38.66", "36.55", "公告")))
        self.assertEqual(self.texts, [])
        self.assertIn("上年同期", text)
        self.assertNotIn("公司称降价影响将持续", text)
        for change in (("link", "l1", 1, None), ("evidence", "e1", 1, None), ("observation", "o1", 2, None)):
            self.write(self.lead, project, change)
            self.assertEqual(self.lead("investment_get", id=project)["locked"], [])
            text = archive()
            self.assertIn("38.66", text)
        for line in text.splitlines():
            for item in json.loads(line)["items"]:
                if "record" in item and item["record"]["data"] and item["record"]["type"] != "signal":
                    rules.validate(item["record"]["type"], item["record"]["data"])

    def test_a_locked_report_gives_no_passages(self):
        project = self.create(kind="security")
        for key in ("m1", "m2"):
            self.add(self.lead, project, key, text=BODY + key, kind="manual", title=key)
        self.write(self.lead, project, ("report", "r1", 0, dict(title="报告", material="m2", materials=["m1"], asOf="2026-11-01")),
                   ("evidence", "e2", 0, dict(material="m2", position=dict(section="body", paragraph=1, start=0, end=3), nature="disclosed")))
        self.lead("investment_material_withdraw", id=project, material="m1", request="w1", confirm=True, excerpts=False)
        self.reject("material_withdrawn", self.lead, "material_read", id=project, material="m2")
        self.assertEqual(self.lead("investment_material_withdraw", id=project, material="m2", request="w2")["excerpts"], {})
        self.lead("investment_material_withdraw", id=project, material="m2", request="w3", confirm=True)
        self.assertNotIn("上年同期", json.dumps(self.lead("investment_get", id=project), ensure_ascii=False))

    def test_refusing_excerpts_also_clears_those_of_reports_made_from_it(self):
        for keep in (True, False):
            project = self.create(kind="security")
            for key in ("m1", "m2"):
                self.add(self.lead, project, key, text=BODY + key, kind="manual", title=key)
            self.write(self.lead, project, ("report", "r1", 0, dict(title="报告", material="m2", materials=["m1"], asOf="2026-11-01")),
                       ("evidence", "e2", 0, dict(material="m2", position=dict(section="body", paragraph=1, start=0, end=3), nature="disclosed")))
            self.lead("investment_material_withdraw", id=project, material="m2", request=f"w1{keep}", confirm=True)
            seen = self.lead("investment_get", id=project)
            self.assertIn("上年同期", json.dumps(seen, ensure_ascii=False))
            self.assertEqual(self.lead("investment_material_withdraw", id=project, material="m1", request=f"w2{keep}")["derived"], 1)
            self.lead("investment_material_withdraw", id=project, material="m1", request=f"w3{keep}", confirm=True, excerpts=keep)
            self.assertEqual("上年同期" in json.dumps(self.lead("investment_get", id=project), ensure_ascii=False), keep)
            later = self.lead("investment_get", id=project, after=seen["project"]["rev"])
            self.assertIn("m2", {item["id"] for item in later["materials"]})

    def test_excerpts_can_be_refused_and_follow_the_permissions(self):
        project = self.create(kind="security")
        for key, export in (("m1", True), ("m2", False)):
            self.add(self.lead, project, key, text=BODY + key, kind="manual", title=key, export=export)
            self.write(self.lead, project, ("evidence", "e" + key, 0, dict(material=key, position=dict(section="body", paragraph=1, start=0, end=3), nature="disclosed")))
        self.reject("invalid_request", self.lead, "material_withdraw", id=project, material="m1", request="w", confirm=True, excerpts=1)
        self.lead("investment_material_withdraw", id=project, material="m1", request="w1", confirm=True, excerpts=False)
        self.lead("investment_material_withdraw", id=project, material="m2", request="w2", confirm=True)
        kept = {item["id"]: item.get("excerpts") for item in self.lead("investment_get", id=project)["materials"]}
        self.assertEqual(kept, {"m1": None, "m2": {"em2": "单季毛利率为 38%，上年同期为 41%。"}})
        packed = self.lead("investment_export", id=project, confirm=True)["zipBase64"]
        with zipfile.ZipFile(io.BytesIO(base64.b64decode(packed))) as archive:
            self.assertFalse(any("上年同期" in archive.read(name).decode() for name in archive.namelist()))

    def test_closed_sources_never_reach_a_model(self):
        project = self.create(kind="security")
        manual = dict(kind="manual", title="港股公告", model="external")
        self.add(self.lead, project, "hk", text="甲", origin="https://www1.hkexnews.hk/a.pdf", **manual)
        self.add(self.lead, project, "report", text="乙", **manual)
        self.write(self.lead, project, ("report", "r1", 0, dict(title="简报", material="report", materials=["hk"], asOf="2026-12-22")))
        self.reject("source_closed", self.lead, "material_save", id=project, material="hk", request="s", model="local", export=False)
        sent = self.lead("investment_context", id=project, materials=["hk", "report"], destination="local")
        self.assertEqual((sent["items"], [item["reason"] for item in sent["excluded"]]), ([], ["not_allowed"] * 2))

    def test_analysis_follows_the_records(self):
        project = self.create(kind="security")
        self.assertTrue(self.lead("capabilities")["investment"]["analysis"])
        self.add(self.lead, project, "m1", text=BODY, kind="manual", title="公告", export=True)
        inputs = [dict(key="flow-0", value="-100"), dict(key="flow-1", observation="o1"), dict(key="rate", value="10")]
        valuation = dict(name="试算", method="cashflow", unit="%", inputs=inputs)
        period = quarter(3, "0")["period"]
        self.write(self.lead, project, ("metric", "gm", 0, METRIC), ("observation", "o1", 0, quarter(3, "38.77")),
                   ("evidence", "e1", 0, dict(material="m1", position=dict(section="body", paragraph=1), nature="disclosed")),
                   ("link", "l1", 0, dict(evidence="e1", target=dict(type="observation", id="o1"), relation="supports")),
                   ("calculation", "v1", 0, valuation),
                   ("preview", "p1", 0, dict(title="第三季度", period=period, items=[dict(metric="gm", high="38")])),
                   ("promise", "k1", 0, dict(topic="毛利率", statement="不低于 40%", status="open", due="2020-01-01")),
                   ("investigation", "i1", 0, dict(question="毛利率？", state="draft", limits=dict(rounds=1, minutes=5, cost="0"),
                                                   steps=[dict(key="s1", question="多少？", kind="materials", materials=["m1"], round=1, state="pending")],
                                                   model="fixture", round=1, elapsed=0, cost="0")),
                   ("finding", "n1", 0, dict(investigation="i1", step="s1", kind="fact", text="模型写的一句话", material="m1",
                                             position=dict(section="body", paragraph=1))))
        found = self.lead("investment_get", id=project)["analysis"]
        self.assertEqual((found["previews"]["p1"][0]["guidance"], found["sealed"], found["outdated"]), ("above", [], []))
        self.assertIn("毛利率", json.dumps(self.lead("investment_today")["items"], ensure_ascii=False))
        self.reject("invalid_request", self.lead, "write", id=project, request="x", changes=[
            dict(type="calculation", id="v1", base=1, data=dict(valuation, result=dict(formula=1)))])
        self.lead("investment_material_withdraw", id=project, material="m1", request="w", confirm=True)
        found = self.lead("investment_get", id=project)["analysis"]
        self.assertEqual((found["previews"]["p1"][0]["actual"]["state"], found["sealed"]), ("value", []))
        packed = self.lead("investment_export", id=project, confirm=True)["zipBase64"]
        with zipfile.ZipFile(io.BytesIO(base64.b64decode(packed))) as archive:
            text = next(archive.read(name).decode() for name in archive.namelist() if name.endswith("项目.jsonl"))
        self.assertTrue("38.77" in text and "-64.75" in text)
        # What a model wrote about the text goes with the text.
        self.assertNotIn("模型写的一句话", text)
        self.assertIn("材料已撤回", text)

    def test_large_projects_stay_fast(self):
        project = self.create(kind="security")
        self.write(self.lead, project, ("metric", "gm", 0, METRIC))
        with self.space.transaction() as c:
            seq = c.execute("SELECT max(seq) FROM investment_records WHERE project=?", (project,)).fetchone()[0]
            for index in range(4900):
                year, n = 1950 + index // 24, index % 12 + 1
                data = dict(metric="gm", kind="forecast" if index // 12 % 2 else "actual", confirmed=True, value=str(index),
                            period=dict(type="month", year=year, n=n, end=f"{year}-{n:02d}-28"))
                c.execute("INSERT INTO investment_records(project,type,id,rev,seq,at,author,data) VALUES(?,?,?,1,?,1,?,?)",
                          (project, "observation", f"o{index}", seq + index + 1, self.lead_id, rules.compact(data)))
            c.execute("UPDATE investment_projects SET rev=? WHERE id=?", (seq + 4900, project))
        started = time.perf_counter()
        self.assertEqual(len(self.lead("investment_get", id=project, after=seq + 4900)["analysis"]["plan"]), 2448)
        self.assertLess(time.perf_counter() - started, 3)

    def test_existing_databases_gain_the_tables(self):
        project = self.create(kind="security")
        again = Workspace(self.path, self.mode)
        self.assertEqual(again.call("investment_get", self.lead.token, {"id": project})["project"]["id"], project)


class Reviews(Base, unittest.TestCase):
    """Stage 19C: what each participant learns about sealed opinions and restricted materials, over every path."""

    def setUp(self):
        super().setUp()
        self.third, self.third_id = self.join()
        self.project = self.create()
        self.team(self.project, (self.peer_id, "edit", ["reviewer"]), (self.third_id, "read", ["reviewer"]))

    def view(self, session, **more):
        return session("investment_get", id=self.project, **more)

    def round(self, key="r1", materials=(), **more):
        zone = rules.day(int(time.time()), ZONE)
        return ("round", key, 0, dict(dict(question="是否投产？", materials=list(materials), due=zone, timezone=ZONE, reviewers=[
            dict(member=self.peer_id, role="finance"), dict(member=self.third_id, role="risk")]), **more))

    @staticmethod
    def opinion(key, role, text, base=0, **more):
        return ("opinion", key, base, dict(dict(round="r1", state="submitted", role=role, stance="oppose", points=[dict(kind="reason", text=text)]), **more))

    def everything(self, session):
        """All that a person can get about the project, as text."""
        found = [self.view(session), session("investment_history", id=self.project, at=int(time.time()) + 9),
                 session("investment_today"), session("investment_lessons"), session("investment_export", id=self.project)]
        for kind in ("opinion", "evidence", "observation", "finding", "suggestion", "report", "calculation", "memo", "link", "signal"):
            for key in {item["id"] for item in self.view(self.lead)["records"] if item["type"] == kind} | {"p1", "p2"}:
                found.append(session("investment_history", id=self.project, type=kind, record=key))
        packed = session("investment_export", id=self.project, confirm=True)["zipBase64"]
        with zipfile.ZipFile(io.BytesIO(base64.b64decode(packed))) as archive:
            found += [archive.read(name).decode() for name in archive.namelist()]
        return json.dumps(found, ensure_ascii=False)

    def test_first_opinions_stay_sealed(self):
        self.write(self.lead, self.project, self.round())
        start = {name: self.view(session) for name, session in (("lead", self.lead), ("third", self.third))}
        self.write(self.peer, self.project, self.opinion("p1", "finance", "草稿里的话", state="draft"))
        self.write(self.peer, self.project, self.opinion("p1", "finance", "财务的反对理由", base=1))
        for session in (self.lead, self.third):
            text = self.everything(session)
            self.assertNotIn("财务的反对理由", text)
            self.assertNotIn("草稿里的话", text)
            self.assertNotIn('"p1"', text)
            view = self.view(session)
            self.assertEqual(view["reviews"], {"r1": dict(state="sealed", submitted=1, total=2)})
        self.assertIn("财务的反对理由", self.everything(self.peer))
        # A memo submitted meanwhile doesn't tell either.
        saved = self.write(self.lead, self.project, ("memo", "w1", 0, dict(title="甲", request="乙")))
        self.assertNotIn("p1", json.dumps(self.view(self.lead, since=saved["rev"] - 1)["records"]))
        self.assertEqual(self.view(self.lead)["memos"]["w1"]["waiting"], ["r1"])
        # The last reviewer has read access only, and that is enough for an opinion.
        self.assertEqual([item["type"] for item in self.third("investment_today")["items"][0]["due"]], ["round"])
        self.assertEqual(self.peer("investment_today")["items"][0]["due"], [])
        self.write(self.third, self.project, self.opinion("p2", "risk", "风险的反对理由"))
        for name, session in (("lead", self.lead), ("third", self.third)):
            view = self.view(session, since=start[name]["project"]["rev"] + 99, view=start[name]["view"])
            self.assertTrue(view["reset"])
            text = json.dumps(view, ensure_ascii=False)
            self.assertIn("财务的反对理由", text)
            self.assertNotIn("草稿里的话", self.everything(session))
            self.assertEqual(view["reviews"]["r1"]["tally"]["people"], 2)
            again = self.view(session, since=view["project"]["rev"], view=view["view"])
            self.assertEqual((again["records"], again.get("reset")), ([], None))

    def test_who_was_interviewed_stays_hidden_with_the_material(self):
        self.add(self.lead, self.project, text="客户说考虑过但没有买", kind="manual", title="访谈", viewers=[self.peer_id])
        proof = dict(material="m1", position=dict(section="body", paragraph=0), nature="party", informant="prospect")
        self.write(self.lead, self.project, ("evidence", "e1", 0, proof))
        self.assertIn("prospect", self.everything(self.peer))
        self.assertNotIn("prospect", self.everything(self.third))

    def test_exporting_a_memo_does_not_tell_of_a_sealed_opinion(self):
        self.add(self.peer, self.project, text="甲", title="公告", kind="manual")
        self.write(self.lead, self.project, self.round(materials=["m1"]), ("memo", "w1", 0, dict(title="甲", request="乙")))
        self.write(self.peer, self.project, self.opinion("g1", "finance", "模型的话", model="fixture", materials=["m1"]))
        self.assertEqual(self.lead("investment_memo_export", id=self.project, memo="w1")["hidden"], [])
        self.assertEqual(self.peer("investment_memo_export", id=self.project, memo="w1")["hidden"], ["g1"])

    def test_the_deadline_opens_a_round(self):
        self.write(self.lead, self.project, self.round())
        self.write(self.peer, self.project, self.opinion("p1", "finance", "财务的反对理由"))
        before = self.view(self.lead)
        with mock.patch("packages.foundation.workspace.time.time", return_value=time.time() + 2 * 86400):
            view = self.view(self.lead, since=before["project"]["rev"], view=before["view"])
            self.reject("round_closed", self.third, "write", id=self.project, request="late",
                        changes=[dict(type=kind, id=key, base=base, data=data) for kind, key, base, data in [self.opinion("p2", "risk", "晚了")]])
        self.assertTrue(view["reset"])
        self.assertIn("p1", [item["id"] for item in view["records"]])

    def test_read_access_covers_only_own_opinions(self):
        self.write(self.lead, self.project, self.round(reviewers=[dict(member=self.peer_id, role="finance")]), ("option", "b1", 0, dict(name="分期")))
        change = lambda *item: dict(type=item[0], id=item[1], base=item[2], data=item[3])
        for changes in ([change(*self.opinion("p1", "risk", "甲"))], [change("option", "b1", 1, dict(name="改"))], [change("option", "b1", 1, None)], [], "x"):
            self.reject("read_only", self.third, "write", id=self.project, request=self.request(), changes=changes)
        self.reject("read_only", self.third, "write", id=self.project, request=self.request(), material=dict(id="m", kind="manual", title="甲", text="乙"))

    def test_deleting_what_a_sealed_opinion_cites_says_nothing(self):
        self.add(self.lead, self.project, text=BODY, kind="manual", title="公告")
        self.write(self.lead, self.project, ("evidence", "e1", 0, dict(material="m1", position=dict(section="body", paragraph=0), nature="disclosed")), self.round())
        self.write(self.peer, self.project, self.opinion("p1", "finance", "甲", points=[dict(kind="reason", text="甲", evidence=["e1"])]))
        self.write(self.lead, self.project, ("evidence", "e1", 1, None))

    def test_restricted_materials_leave_no_trace(self):
        self.add(self.lead, self.project, "open", text="公开的行业报告正文", kind="manual", title="行业报告", export=True)
        self.add(self.lead, self.project, "hid", text="保密正文第一段", kind="manual", title="保密标题", viewers=[self.peer_id], export=True, model="external")
        self.add(self.lead, self.project, "made", text="由保密材料写成的报告", kind="manual", title="衍生标题", export=True)
        place = dict(section="body", paragraph=0)
        proof = dict(material="hid", position=place)
        period = quarter(3, "0")["period"]
        self.write(self.lead, self.project,
                   ("metric", "gm", 0, METRIC), ("observation", "o1", 0, quarter(3, "38.77", note="保密注释")), ("observation", "o2", 0, quarter(2, "36.55")),
                   ("condition", "c1", 0, dict(text="低于 40%", kind="metric", purpose="refute", owner=self.lead_id, rule=dict(RULE, periods=2))),
                   ("evidence", "e1", 0, dict(proof, nature="party", note="保密注释", subject="保密客户", verdict="valid")),
                   ("link", "l1", 0, dict(evidence="e1", target=dict(type="observation", id="o1"), relation="supports", note="保密注释")),
                   ("condition", "c2", 0, dict(text="一家意向客户", kind="count", purpose="prerequisite", owner=self.lead_id, blocking=True, rule=dict(needed=1))),
                   ("link", "l2", 0, dict(evidence="e1", target=dict(type="condition", id="c2"), relation="supports")),
                   ("suggestion", "g1", 0, dict(proof, state="pending", model="示例", proposal=dict(type="thesis", statement="保密判断"))),
                   ("report", "x1", 0, dict(title="保密报告名", material="made", materials=["hid"], asOf="2026-12-22")),
                   ("calculation", "v1", 0, dict(name="试算", method="cashflow", unit="%", inputs=[
                       dict(key="flow-0", value="-100"), dict(key="flow-1", observation="o1"), dict(key="rate", value="10")])),
                   ("investigation", "i1", 0, dict(question="甲？", state="draft", limits=dict(rounds=1, minutes=5, cost="0"), model="示例", round=1, elapsed=0, cost="0",
                                                   steps=[dict(key="s1", question="乙？", kind="materials", materials=["hid"], round=1, state="pending", note="保密注释")])),
                   ("finding", "n1", 0, dict(investigation="i1", step="s1", kind="fact", text="保密发现", **proof)),
                   self.round(materials=["open", "hid"]),
                   ("opinion", "p8", 0, dict(round="r1", state="submitted", role="risk", stance="oppose", model="示例", materials=["hid"], points=[dict(kind="reason", text="保密意见")])))
        self.write(self.lead, self.project, ("condition", "c2", 1, dict(text="一家意向客户", kind="count", purpose="prerequisite", owner=self.lead_id, blocking=True,
                                                                    rule=dict(needed=1), met=True, metReason="已核对")), ("memo", "w1", 0, dict(title="甲", request="乙")))
        self.write(self.peer, self.project, self.opinion("p1", "finance", "甲"))
        self.write(self.third, self.project, self.opinion("p2", "risk", "乙"))
        secret = rules.digest("保密正文第一段")
        text = self.everything(self.third)
        for word in ("保密", "衍生标题", "38.77", "-64.75", secret, rules.digest("由保密材料写成的报告")):
            self.assertNotIn(word, text, text[max(0, text.find(word) - 300):][:400])
        self.assertIn("存在你无权查看的材料", text)
        for word in ("保密标题", "38.77", "保密客户", "衍生标题"):
            self.assertIn(word, self.everything(self.peer))
        view = self.view(self.third)
        self.assertTrue(view["restricted"])
        self.assertEqual([item["id"] for item in view["materials"]], ["open"])
        # What the project has settled stays settled for everyone.
        self.assertTrue(view["conditions"]["c2"]["fulfilled"])
        self.assertEqual(view["blocking"], [])
        for key in ("hid", "made"):
            self.reject("not_found", self.third, "material_read", id=self.project, material=key)
            self.reject("not_found", self.third, "material_withdraw", id=self.project, material=key, request="w")
        sent = self.third("investment_context", id=self.project, materials=["hid", "nothing"], destination="local")
        self.assertEqual({item["reason"] for item in sent["excluded"]}, {"missing"})

    def test_a_partial_view_cannot_overwrite_the_whole(self):
        self.add(self.lead, self.project, "hid", text="保密正文", kind="manual", title="保密标题", viewers=[self.lead_id])
        proof = dict(material="hid", position=dict(section="body", paragraph=0), nature="party")
        self.write(self.lead, self.project, ("metric", "gm", 0, METRIC), ("observation", "o1", 0, quarter(3, "38.77")), ("evidence", "e1", 0, proof),
                   ("link", "l1", 0, dict(evidence="e1", target=dict(type="observation", id="o1"), relation="supports")))
        seen = next(item for item in self.view(self.peer)["records"] if item["id"] == "o1")
        change = dict(type="observation", id="o1", base=1, data=dict(seen["data"], correction="改"))
        self.reject("material_restricted", self.peer, "write", id=self.project, request="a", changes=[change])
        self.reject("missing_reference", self.peer, "write", id=self.project, request="b", changes=[dict(type="evidence", id="e2", base=0, data=proof)])
        # A calculation is stored whole, but its result doesn't give the figure away.
        self.write(self.peer, self.project, ("calculation", "v1", 0, dict(name="试算", method="cashflow", unit="%", inputs=[
            dict(key="flow-0", value="0"), dict(key="flow-1", observation="o1"), dict(key="rate", value="0")])))
        self.assertNotIn("38.77", self.everything(self.peer))
        self.assertIn("38.77", self.everything(self.lead))
        # Allowing it later brings back what was left out.
        before = self.view(self.peer)
        self.lead("investment_material_save", id=self.project, material="hid", request="c", model="none", export=False, viewers=[self.peer_id])
        after = self.view(self.peer, since=before["project"]["rev"], view=before["view"])
        self.assertTrue(after["reset"])
        self.assertIn("38.77", json.dumps(after))
        self.reject("not_owner", self.peer, "material_save", id=self.project, material="hid", request="d", model="none", export=False, viewers=[])

    def hidden_figure(self, *more):
        """A figure of the third quarter that only the lead may see."""
        self.add(self.lead, self.project, "hid", text="保密正文", kind="manual", title="保密标题", viewers=[self.lead_id], export=True)
        self.proof = dict(material="hid", position=dict(section="body", paragraph=0), nature="party")
        self.write(self.lead, self.project, ("metric", "gm", 0, METRIC), ("observation", "o1", 0, quarter(3, "38.77")), ("evidence", "e1", 0, self.proof),
                   ("link", "l1", 0, dict(evidence="e1", target=dict(type="observation", id="o1"), relation="supports")), *more)
        self.add(self.peer, self.project, "own", text="自己的文字", kind="manual", title="自己的", export=True)
        self.mine = dict(self.proof, material="own")

    def test_a_source_of_ones_own_does_not_show_a_hidden_figure(self):
        self.hidden_figure()
        link = lambda key, evidence: ("link", key, 0, dict(evidence=evidence, target=dict(type="observation", id="o1"), relation="supports"))
        self.write(self.peer, self.project, ("evidence", "e2", 0, self.mine), link("l2", "e2"))
        for session in (self.peer, self.third):
            self.assertNotIn("38.77", self.everything(session))
            self.assertEqual(self.view(session)["locked"], ["o1"])
        self.assertIn("38.77", self.everything(self.lead))
        for change in (("evidence", "e1", 1, self.mine), ("evidence", "e1", 1, None), ("link", "l1", 1, None),
                       ("link", "l1", 1, dict(evidence="e2", target=dict(type="observation", id="o1"), relation="supports")), link("l3", "e1")):
            self.reject("material_restricted", self.peer, "write", id=self.project, request=self.request(),
                        changes=[dict(zip(("type", "id", "base", "data"), change))])
        # Someone who sees what is hidden can say that the figure is public as well.
        self.write(self.lead, self.project, ("evidence", "e4", 0, self.mine), link("l4", "e4"))
        self.assertIn("38.77", self.everything(self.peer))

    def test_withdrawing_does_not_show_a_restricted_figure(self):
        self.hidden_figure()
        self.lead("investment_material_withdraw", id=self.project, material="hid", request=self.request(), confirm=True)
        self.assertIn("38.77", self.everything(self.lead))
        for session in (self.peer, self.third):
            shown = self.everything(session)
            self.assertFalse("38.77" in shown or "保密正文" in shown)
            self.assertEqual(self.view(session)["locked"], ["o1"])

    def test_a_figure_that_was_public_before_stays_so(self):
        self.write(self.peer, self.project, ("metric", "gm", 0, METRIC), ("observation", "o1", 0, quarter(3, "38.77")))
        self.add(self.peer, self.project, "own", text="自己的文字", kind="manual", title="自己的")
        place = dict(position=dict(section="body", paragraph=0), nature="party")
        link = lambda key, evidence: ("link", key, 0, dict(evidence=evidence, target=dict(type="observation", id="o1"), relation="supports"))
        self.write(self.peer, self.project, ("evidence", "e1", 0, dict(place, material="own")), link("l1", "e1"))
        self.add(self.lead, self.project, "hid", text="保密正文", kind="manual", title="保密标题", viewers=[self.lead_id])
        self.write(self.lead, self.project, ("evidence", "e2", 0, dict(place, material="hid")), link("l2", "e2"))
        self.assertIn("38.77", self.everything(self.peer))
        # A new figure of someone who sees more isn't covered by the old link.
        self.write(self.lead, self.project, ("observation", "o1", 1, quarter(3, "41.23", correction="按保密材料更正")))
        self.assertNotIn("41.23", self.everything(self.peer))

    def test_thresholds_do_not_tell_a_hidden_figure(self):
        self.hidden_figure(("condition", "c0", 0, dict(text="低于 40%", kind="metric", purpose="refute", owner=self.lead_id, rule=dict(RULE, periods=1))))
        self.assertEqual(self.lead("investment_today")["items"][0]["signals"][0]["result"], "triggered")
        self.assertEqual(self.peer("investment_today")["items"][0]["signals"], [])
        answers = set()
        for index, threshold in enumerate(("30", "38", "39", "50")):
            before = self.view(self.peer)["project"]["rev"]
            saved = self.write(self.peer, self.project, ("condition", f"t{index}", 0, dict(
                text="试", kind="metric", purpose="refute", owner=self.peer_id, rule=dict(RULE, periods=1, threshold=threshold))))
            view = self.view(self.peer)
            answers.add(json.dumps([len(saved["records"]), saved["signals"], saved["rev"] - before, view["conditions"][f"t{index}"],
                                    [item for item in view["records"] if item["type"] == "signal"]]))
        self.assertEqual(len(answers), 1, answers)
        self.assertNotIn("meets", self.everything(self.peer))
        # Changing the threshold of the lead's condition makes it one of the person who changed it.
        self.write(self.peer, self.project, ("condition", "c0", 1, dict(text="低于 40%", kind="metric", purpose="refute", owner=self.lead_id, rule=dict(RULE, periods=1, threshold="38"))))
        self.assertEqual(self.view(self.lead)["conditions"]["c0"]["window"][0]["state"], "restricted")

    def test_an_unrelated_restriction_changes_nothing_else(self):
        self.add(self.lead, self.project, "open", text="公开正文", kind="manual", title="公开")
        proof = dict(material="open", position=dict(section="body", paragraph=0), nature="party", note="人写的备注")
        self.write(self.lead, self.project, ("metric", "gm", 0, METRIC), ("observation", "o1", 0, quarter(3, "38.77", note="人写的说明")), ("evidence", "e1", 0, proof),
                   ("link", "l1", 0, dict(evidence="e1", target=dict(type="observation", id="o1"), relation="supports")))
        self.lead("investment_material_withdraw", id=self.project, material="open", request=self.request(), confirm=True)
        before = self.view(self.peer)["records"]
        self.add(self.lead, self.project, "hid", text="保密正文", kind="manual", title="保密标题", viewers=[self.lead_id])
        self.assertEqual(self.view(self.peer)["records"], before)
        self.write(self.peer, self.project, ("observation", "o1", 1, quarter(3, "38.8", correction="更正")))

    def test_promises_from_restricted_materials_are_hidden(self):
        self.hidden_figure(("promise", "a1", 0, dict(topic="保密主题", statement="保密承诺", status="open", due="2026-01-01")),
                           ("link", "l9", 0, dict(evidence="e1", target=dict(type="promise", id="a1"), relation="supports")))
        self.assertNotIn("保密", self.everything(self.peer))
        self.assertIn("保密承诺", self.everything(self.lead))

    def test_a_person_who_left_does_not_block_a_material(self):
        self.add(self.lead, self.project, "hid", text="保密正文", kind="manual", title="保密标题", viewers=[self.peer_id])
        self.team(self.project, (self.third_id, "read", ["reviewer"]))
        self.lead("investment_material_save", id=self.project, material="hid", request="c", model="local", export=True, viewers=[self.peer_id])
        self.assertEqual(self.view(self.third)["materials"], [])

    def test_the_audit_log_keeps_a_sealed_round_closed(self):
        self.write(self.lead, self.project, self.round())
        self.write(self.peer, self.project, self.opinion("p1", "finance", "甲", state="draft"))
        self.write(self.peer, self.project, self.opinion("p1", "finance", "甲", base=1),
                   ("task", "k9", 0, dict(question="核对口径", owner=self.peer_id, blocking=False, state="open")))
        actors = lambda: [item["actor"] for item in self.owner("audit")["events"] if item["action"] == "investment_opinion"]
        self.assertEqual(actors(), ["", ""])
        self.assertNotIn(self.peer_id, [item["actor"] for item in self.owner("audit")["events"] if item["action"] == "investment_write"])
        self.write(self.third, self.project, self.opinion("p2", "risk", "乙"))
        self.assertEqual(actors(), [self.third_id, self.peer_id, self.peer_id])

    def test_models_say_no_more_than_their_materials_in_an_export(self):
        self.add(self.lead, self.project, "kept", text="不许导出的正文", kind="manual", title="甲")
        self.write(self.lead, self.project, self.round(materials=["kept"]), ("opinion", "g1", 0, dict(
            round="r1", state="submitted", role="risk", stance="oppose", model="示例", materials=["kept"], points=[dict(kind="reason", text="模型的转述")])),
            ("memo", "w1", 0, dict(title="甲", request="乙")))
        self.write(self.peer, self.project, self.opinion("p1", "finance", "甲"))
        self.write(self.third, self.project, self.opinion("p2", "risk", "乙"))
        packed = self.lead("investment_export", id=self.project, confirm=True)["zipBase64"]
        with zipfile.ZipFile(io.BytesIO(base64.b64decode(packed))) as archive:
            text = "".join(archive.read(name).decode() for name in archive.namelist())
        self.assertNotIn("模型的转述", text)
        self.assertIn("依据的材料不允许导出", text)
        self.assertEqual(self.third("investment_memo_export", id=self.project, memo="w1")["hidden"], ["g1"])
        self.reject("not_found", self.third, "memo_export", id=self.project, memo="w9")
        self.assertIn("investment_memo_export", [item["action"] for item in self.owner("audit")["events"]])

    def test_a_memo_does_not_mention_a_restricted_material(self):
        self.write(self.lead, self.project, ("memo", "w1", 0, dict(title="甲", request="乙")))
        self.add(self.lead, self.project, "hid", text="保密正文", kind="manual", title="保密标题", viewers=[self.lead_id])
        self.write(self.lead, self.project, ("memo", "w2", 0, dict(title="甲", request="乙")))
        self.assertEqual(self.view(self.lead)["memos"]["w2"]["changes"]["added"], ["hid"])
        self.assertEqual(self.view(self.peer)["memos"]["w2"]["changes"]["added"], [])

    def test_who_may_be_allowed(self):
        manual = dict(text="甲", kind="manual", title="乙")
        for viewers in (["nobody"], "x", [1], [self.peer_id, self.peer_id]):
            with self.assertRaises(Problem):
                self.add(self.lead, self.project, viewers=viewers, **manual)
        personal = self.create(kind="security")
        with self.assertRaises(Problem):
            self.add(self.lead, personal, viewers=[self.lead_id], **manual)
        # The same text for fewer people is a material of its own, and nobody learns that it was there already.
        self.add(self.lead, self.project, "hid", viewers=[self.lead_id], **manual)
        self.assertEqual(self.add(self.peer, self.project, "mine", **manual)["material"], "mine")

    def test_lessons_come_from_every_project(self):
        diary = self.create(kind="security", name="云川")
        self.write(self.lead, diary, ("decision", "d1", 0, dict(kind="diary", action="buy", reason="新品放量")))
        self.write(self.lead, diary, ("decision", "d2", 0, dict(kind="outcome", about="d1", reason="降价拖累", cause="external", lesson="先看价格")))
        items = self.lead("investment_lessons")["items"]
        self.assertEqual([(item["name"], [(entry["about"], entry["record"]["data"]["lesson"]) for entry in item["found"]]) for item in items],
                         [("云川", [("新品放量", "先看价格")])])
        self.assertNotIn("snapshot", json.dumps(items))
        self.write(self.lead, diary, ("decision", "d3", 0, dict(kind="correction", about="d2", reason="其实是判断有误")))
        found = self.lead("investment_lessons")["items"][0]["found"]
        self.assertEqual([(entry["record"]["id"], [item["reason"] for item in entry["corrections"]]) for entry in found], [("d2", ["其实是判断有误"])])
        self.assertEqual(self.peer("investment_lessons")["items"], [])

    def test_a_project_that_was_turned_down_is_looked_back_on(self):
        project = self.create()
        self.team(project, (self.peer_id, "read", []))
        self.write(self.lead, project, ("memo", "w1", 0, dict(title="第一版", request="批准投入")))
        self.write(self.lead, project, ("decision", "d1", 0, dict(kind="resolution", conclusion="rejected", reason="客户太少", memo="w1",
                                                                   owner=self.peer_id, nextReview="2020-01-01")))
        self.write(self.lead, project, ("decision", "d2", 0, dict(kind="correction", about="d1", reason="客户只有一家")))
        seq = self.lead("investment_get", id=project)["project"]["seq"]
        self.lead("investment_project_save", id=project, rev=seq, request=self.request(), state="archived")
        # Nothing else reminds of an archived project. Whoever takes part sees the same.
        for session in (self.lead, self.peer):
            item = session("investment_lessons")["items"][0]
            self.assertEqual((item["found"], item["state"]), ([], "archived"))
            passed = item["passed"]
            self.assertEqual((passed["record"]["id"], passed["memo"], passed["outcome"], passed["next"], passed["due"]), ("d1", "第一版", None, "2020-01-01", True))
            self.assertEqual([entry["reason"] for entry in passed["corrections"]], ["客户只有一家"])
            self.assertNotIn("snapshot", json.dumps(passed))
        seq = self.lead("investment_get", id=project)["project"]["seq"]
        self.lead("investment_project_save", id=project, rev=seq, request=self.request(), state="active")
        self.write(self.lead, project, ("decision", "d3", 0, dict(kind="outcome", about="d1", reason="仍然只有一家", stands="yes", process="sound")))
        item = self.lead("investment_lessons")["items"][0]
        self.assertEqual((item["passed"]["outcome"]["data"]["stands"], item["passed"]["next"], item["passed"]["due"], len(item["found"])), ("yes", "", False, 1))
        self.assertEqual(self.lead("investment_get", id=project)["due"], [])
        self.write(self.lead, project, ("decision", "d4", 0, dict(kind="resolution", conclusion="approved", reason="来了三家", renews="d1", afresh="会投入")))
        self.assertNotIn("passed", self.lead("investment_lessons")["items"][0])

    def test_money_of_proposals_is_added_up_for_participants_only(self):
        stage = lambda **more: dict(dict(name="第一期", amount="100.50", currency="CNY", status="planned"), **more)
        own, shared = self.create(name="甲"), self.create(name="乙")
        self.team(shared, (self.peer_id, "read", []))
        self.write(self.lead, own, ("tranche", "i1", 0, stage()), ("tranche", "i2", 0, stage(status="paid", paidOn="2020-01-01")))
        self.write(self.lead, shared, ("tranche", "i1", 0, stage(amount="7", currency="USD", due="2020-01-01")))
        row = lambda currency, **more: dict(dict(currency=currency, planned="0", reserved="0", committed="0", paid="0"), **more)
        found = {item["name"]: item["funding"] for item in self.lead("investment_funding")["items"]}
        self.assertEqual(found, {"甲": [row("CNY", planned="100.5", paid="100.5")], "乙": [row("USD", planned="7")]})
        self.assertEqual([item["name"] for item in self.peer("investment_funding")["items"]], ["乙"])
        self.assertEqual(self.third("investment_funding")["items"], [])
        self.assertEqual(self.peer("investment_get", id=shared)["funding"], [row("USD", planned="7")])
        due = next(item for item in self.lead("investment_today")["items"] if item["id"] == shared)["due"]
        self.assertEqual([(item["type"], item["label"]) for item in due], [("tranche", "第一期")])
        # What was planned in an archived project no longer is.
        for project in (own, shared):
            seq = self.lead("investment_get", id=project)["project"]["seq"]
            self.lead("investment_project_save", id=project, rev=seq, request=self.request(), state="archived")
        self.assertEqual([(item["state"], item["funding"]) for item in self.lead("investment_funding")["items"]], [("archived", [row("CNY", paid="100.5")])])

    def test_databases_of_19a_gain_the_column(self):
        with self.space.transaction() as c:
            for name in ("viewers", "excerpts"):
                c.execute(f"ALTER TABLE investment_materials DROP COLUMN {name}")
        self.space = Workspace(self.path, self.mode)
        lead = Session(self.space, self.lead.token)
        self.add(lead, self.project, text="甲", kind="manual", title="乙")
        self.assertNotIn("viewers", lead("investment_get", id=self.project)["materials"][0])


class TeamStorage(Projects, unittest.TestCase):
    mode = "team"


class CloudStorage(Projects, unittest.TestCase):
    mode = "cloud"

    def test_cloud_projects_have_one_participant(self):
        project = self.create()
        self.assertFalse(self.lead("capabilities")["investment"]["participants"])
        self.reject("access_denied", self.lead, "members", id=project)
        self.reject("owner_only", self.owner, "orphans")
        self.assertEqual(self.owner("investment_list")["items"], [])
        self.lead("account_delete_request", primaryToken=self.lead.token, confirm=True)
        self.reject("account_pending", self.lead, "get", id=project)


if __name__ == "__main__":
    unittest.main()
