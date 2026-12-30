import unittest
from retrieval_metrics import audit, paired
from schemas import form


class EvidenceMetricsTests(unittest.TestCase):
    def test_missing_is_unknown_and_reposts_vote_once(self):
        record = audit({"a":["o1"], "b":["o1"], "c":["o2"], "d":[]},
                       {"ranked":["a","b","d","x","c"],"selected":["a","b","c"],"read":["a"],"cited":[]},4)
        ranked = record["stages"]["ranked"]
        self.assertEqual((ranked["unknown"],ranked["negative"],ranked["recall"]),(1,1,.5))
        self.assertEqual(record["lost"],dict(ranked=["o2"],selected=[],read=[],cited=["o1"]))

    def test_reject_jumps_duplicates_and_non_opaque_ids(self):
        for trace in [{"ranked":["a"],"selected":["b"]},{"ranked":["a"],"read":[]},
                      {"ranked":["a","a"]},{"ranked":["a/b"]}]:
            with self.assertRaises(ValueError):
                audit({},trace,10)

    def test_parallel_translations_are_one_unit(self):
        def entry(key,topic,old,new):
            return dict(topic=topic,query=key,baseline={"ranked":old},candidate={"ranked":new},
                        judgments={"r":["g"]})
        queries = [entry("cn","topic",[],["r"]),entry("en","topic",[],["r"])]
        self.assertIsNone(paired(queries,10)["paired_interval"])
        queries.append(entry("other","control",["r"],[]))
        r = paired(queries,10)
        self.assertEqual((r["topics"],r["delta"]),(2,0))
        self.assertEqual(r["queries"]["other"]["lost"],["g"])
        self.assertIsNone(audit({},{"ranked":["x"]},10)["stages"]["ranked"]["recall"])

    def test_new_protocols_do_not_change_old_schemas(self):
        self.assertNotIn("targets", form("交叉审阅","")["required"])
        self.assertIn("targets", form("交叉审阅",'"targets"')["required"])
        shape = form("核验原文和推论",'"part" "basis" sets 字段')
        self.assertIn("sets",shape["items"]["required"])
        flat = form("核验原文和推论",'"part" "basis" "witnesses"')["properties"]["checks"]["items"]
        self.assertNotIn("basis",flat["required"])
        self.assertEqual(flat["properties"]["witnesses"]["items"]["required"],["group","source","basis"])
        self.assertNotIn("sets",form("核验原文和推论",'"part" "basis"')["items"]["required"])
