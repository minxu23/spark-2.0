from pathlib import Path
import json
import tempfile
import unittest

from draft_schedule import ordered_pool,replay,receipt_sequence


class DraftTimingTests(unittest.TestCase):
    def setUp(self):
        phases=["精读原文"]*3+["独立寻找反证","裁决未决异议"]+["分章撰写"]*3+["生成摘要"]
        self.rows=[dict(seconds=x,phase=y) for x,y in zip([5,6,9,50,10,20,10,5,8],phases)]

    def test_single_lane_reconstructs_all_work(self):
        v=replay(self.rows,1)
        for key in ("serial","readers_only","parallel_pick","parallel_chapters","combined"):
            self.assertEqual(v[key],123)

    def test_out_of_order_results_cannot_advance_summary(self):
        v=replay(self.rows)
        self.assertEqual(v["notes_combined"],15)
        self.assertEqual(v["outline_combined"],66)
        self.assertEqual(v["authoring_combined"],86)
        self.assertEqual(v["combined"],94)
        self.assertEqual(v["readers_only"],114)
        self.assertEqual(ordered_pool([20,10,5],2),20)

    def test_rejects_unsupported_layout_or_duration(self):
        for bad in (self.rows[:-1],self.rows[:3]+self.rows[4:],self.rows[:2]+self.rows[4:],
                    [{**self.rows[0],"seconds":float("nan")}]+self.rows[1:]):
            with self.assertRaises(ValueError):
                replay(bad)

    def test_missing_receipt_is_not_filled_in(self):
        with tempfile.TemporaryDirectory() as d:
            for i,row in enumerate(self.rows,1):
                if i!=3:(Path(d)/f"R{i}.usage").write_text(json.dumps(row))
            with self.assertRaises(ValueError):
                receipt_sequence(d)
