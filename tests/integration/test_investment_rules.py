"""The samples in contracts/schemas/investment also run against the Swift implementation in SparkCore."""
import json
import unittest
from pathlib import Path

from packages.foundation import investment_analysis as analysis
from packages.foundation import investment_review as review
from packages.foundation import investment_rules as rules
from packages.foundation.workspace import Problem

FOLDER = Path(__file__).resolve().parents[2] / "contracts/schemas/investment"


def load(name):
    return json.loads((FOLDER / f"{name}.json").read_text("utf-8"))


def project(kind="security", external=False, secrets=(), named=()):
    return rules.Project(kind, "m1", zone="Asia/Shanghai", seq=1, external=external, secrets=secrets, named={key: key for key in named})


def write(target, changes, now, texts=None, author="m1"):
    changes = [dict(type=item["type"], id=item["id"], base=item.get("base", 0), data=item["data"]) for item in changes]
    before = rules.compact({"history": [value for value in target.history.values()], "seq": target.seq})
    try:
        records = target.stage(changes, author, {"m1", "m2", "m3"}, now, lambda material: (texts or {}).get(material["digest"]))
    finally:
        assert before == rules.compact({"history": [value for value in target.history.values()], "seq": target.seq})
    for record in records:
        target.add(record)
    return records


class InvestmentRules(unittest.TestCase):
    def test_samples(self):
        for sample in load("samples")["samples"]:
            with self.subTest(sample["name"]):
                try:
                    rules.validate(sample["type"], sample["data"])
                    self.assertTrue(sample["ok"])
                except rules.Refused as problem:
                    self.assertFalse(sample["ok"], problem.field)
                    self.assertEqual(problem.field, sample["field"])

    def test_conditions(self):
        for sample in load("conditions")["cases"]:
            with self.subTest(sample["name"]):
                target = project()
                write(target, [dict(type="metric", id="gm", data=sample["metric"]),
                               dict(type="condition", id="c1", data=sample["condition"])]
                      + [dict(type="observation", id=f"o{index}", data=row) for index, row in enumerate(sample["observations"])], 10)
                outcome, window, _ = target.evaluate(target.record("condition", "c1"))
                self.assertEqual(outcome, sample["outcome"])
                self.assertEqual({cell["period"]: cell["state"] for cell in window}, sample["window"])

    def test_passages(self):
        for sample in load("scenarios")["passages"]:
            text = "".join(part["text"] * part.get("times", 1) for part in sample["text"])
            found = rules.passage(rules.freeze(text), sample["position"])
            with self.subTest(sample["name"]):
                self.assertEqual(None if found is None else [len(found), found[:4], found[-4:]], sample["passage"])

    def test_scenarios(self):
        for scenario in load("scenarios")["scenarios"]:
            target, texts, now = project(scenario["kind"], scenario.get("external", False), scenario.get("secrets", ()), scenario.get("named", ())), {}, 100
            for item in scenario.get("materials", []):
                text = rules.freeze(item["text"])
                texts[rules.digest(text)] = text
                target.materials[item["id"]] = dict(id=item["id"], digest=rules.digest(text), resource=item["id"],
                                                    origin=item.get("origin", ""), withdrawn=0, model="local")
                target.seq += 1
            for number, step in enumerate(scenario["steps"], 1):
                now = step.get("now", now + 1)
                with self.subTest(scenario["name"], step=number):
                    opened, author = target.open_signals(), step.get("author", "m1")
                    if "excerpts" in step:
                        self.assertEqual(target.excerpts(step["withdraw"], texts[target.materials[step["withdraw"]]["digest"]]), step["excerpts"])
                    if "withdraw" in step:
                        target.materials[step["withdraw"]] = dict(target.materials[step["withdraw"]], withdrawn=now)
                        target.seq += 1
                        target.refresh_signals(now)
                    else:
                        changes = json.loads(json.dumps(step["changes"]))
                        for item in changes:
                            if (item["data"] or {}).get("signal") == "$signal":
                                item["data"]["signal"] = opened[0]["id"]
                        if "error" in step:
                            with self.assertRaises(Problem) as refused:
                                write(target, changes, now, texts, author)
                            self.assertEqual(refused.exception.reason, step["error"])
                        else:
                            first = target.seq + 1
                            records = write(target, changes, now, texts, author)
                            self.assertEqual([item["seq"] for item in records], list(range(first, first + len(records))))
                    if "signals" in step:
                        self.assertEqual([{key: item["data"][key] for key in ("condition", "result", "standing", "corrected")}
                                          for item in target.current("signal")], step["signals"])
                    for key, count in step.get("counts", {}).items():
                        self.assertEqual(len(target.subjects(target.record("condition", key))), count)
                    if "blocking" in step:
                        self.assertEqual([f"{item['type']}:{item['id']}" for item in target.blocking()], step["blocking"])
                    if "reminders" in step:
                        self.assertEqual([item["data"]["condition"] for item in target.open_signals()], step["reminders"])
                    for key, expected in step.get("readable", {}).items():
                        self.assertEqual(target.readable(key), expected, key)
                    for key, expected in step.get("locked", {}).items():
                        self.assertEqual(target.locked(target.versions("observation", key)[-1]), expected, key)
                    for key, counts in step.get("sources", {}).items():
                        evidence = [item for _, item in target.evidence(*key.split(":"))]
                        self.assertEqual([len(evidence), len(target.sources(evidence))], counts)
                    for key, rev in step.get("snapshot", {}).items():
                        snapshot = target.current("decision")[-1]["data"]["snapshot"]["records"]
                        self.assertIn([*key.split(":"), rev], snapshot)
                    self.check_analysis(target, step, now)

    def check_analysis(self, target, step, now):
        for key, rows in step.get("compare", {}).items():
            self.assertEqual(target.compare(target.record("preview", key)), rows)
        if "plan" in step:
            self.assertEqual(target.plan(), step["plan"])
        if "reviews" in step:
            self.assertEqual(review.reviews(target, now), step["reviews"])
        for key, parts in step.get("memo", {}).items():
            self.assertEqual(review.compiled(target, target.record("memo", key)), parts)
        for viewer, opinions in step.get("views", {}).items():
            self.assertEqual([f"{item['id']}@{item['rev']}" for item in target.viewed(viewer, now).current("opinion")], opinions, viewer)
        if "muted" in step:
            self.assertEqual([item["id"] for item in target.current("opinion") if target.muted(item)], step["muted"])
        for key, result in step.get("results", {}).items():
            self.assertEqual(target.record("calculation", key)["data"]["result"], result)
        if "hidden" in step:
            self.assertEqual([item["id"] for item in target.current("finding") if target.hidden(item)], step["hidden"])
        if "due" in step:
            self.assertEqual([item["key"] for item in target.due(step["due"]["day"], "m1")], step["due"]["keys"])
        if "passed" in step:
            found = target.passed()
            self.assertEqual(found and dict(decision=found["decision"]["id"], outcome=(found["outcome"] or {"id": ""})["id"], next=found["next"]), step["passed"])
        if "funding" in step:
            self.assertEqual(target.funding(), step["funding"])
        for name in ("sealed", "outdated"):
            if name in step:
                found = [item["id"] for item in target.current("calculation") if getattr(target, name)(item)]
                self.assertEqual(found, step[name])

    def test_calculations(self):
        for sample in load("calculations")["cases"]:
            with self.subTest(sample["name"]):
                rules.validate("calculation", sample["data"])
                self.assertEqual(analysis.compute(sample["data"], None), sample["result"])

    def test_sources(self):
        sources = load("sources")["sources"]
        closed = [host for item in sources if not item["model"] for host in item["hosts"]]
        self.assertEqual(sorted(closed), sorted(rules.CLOSED_HOSTS))
        for link, expected in (("https://www1.hkexnews.hk/a.pdf", True), ("http://HKEX.com.hk:443/x", True), ("https://nothkex.com.hk/", False),
                               ("https://example.com/?u=hkexnews.hk", False), ("", False),
                               ("www1.hkexnews.hk/a.pdf", True), ("https://x@www.hkexnews.hk./a", True), ("https:\\\\hkexnews.hk", True),
                               ("//hkexnews.hk/a", True), ("https://hkexnews.hk.example.com/", False), ("example.com/a@hkexnews.hk", False)):
            self.assertEqual(rules.closed(link), expected, link)

    def test_links(self):
        for raw, expected in load("links")["links"]:
            self.assertEqual(rules.canonical_link(raw), expected)


if __name__ == "__main__":
    unittest.main()
