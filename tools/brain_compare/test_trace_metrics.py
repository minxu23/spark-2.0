import unittest

from trace_metrics import describe, pairs, groups, elapsed


class TraceTests(unittest.TestCase):
    def test_late_reply_is_not_stalled_cli_exit(self):
        trace = [
            {"kind": "spawned", "seconds": 0},
            {"kind": "turn.started", "seconds": 1.2},
            {"kind": "stderr", "seconds": 3, "flags": ["stream disconnected", "retry"]},
            {"kind": "error", "seconds": 10, "flags": ["reconnect"]},
            {"kind": "answer.complete", "seconds": 317},
            {"kind": "turn.completed", "seconds": 318},
            {"kind": "exit", "seconds": 318.1},
        ]
        out = describe(trace)
        self.assertEqual(out["first_drop"], 3)
        self.assertEqual(out["longest_gap"], 307)
        self.assertEqual(out["gap_between"], ["error", "answer.complete"])
        self.assertEqual(out["after_receipt"], 0.1)
        self.assertEqual(out["reconnects"], 1)
        self.assertNotIn("first_token", out)

    def test_missing_receipt_timeout_and_clock_gap(self):
        trace = [{"kind":"spawned","seconds":0,"wall":0},
                 {"kind":"turn.started","seconds":1,"wall":1},
                 {"kind":"timeout","seconds":60,"wall":190}]
        out = describe(trace)
        self.assertEqual(out["clock_gap"], 130)
        self.assertIsNone(out["after_receipt"])
        self.assertIsNone(out["answer"])
        self.assertIsNone(describe([]))

    def test_identical_task_requires_same_payload_schema_and_model(self):
        base = dict(model="a", hash="h", schema="s", source="I", id="R30", duration=1084)
        peer = dict(base, source="G", id="R20", duration=30)
        self.assertEqual(pairs([base, peer])[0]["factor"], 36.13)
        for key in ["model", "hash", "schema"]:
            self.assertEqual(pairs([base,dict(peer, **{key:"x"})]), [])
        self.assertEqual(pairs([base,dict(peer, schema=None),dict(base,schema=None)]), [])

    def test_no_capture_is_not_counted_as_clean(self):
        values = groups([{"flags":None,"duration":380},
                         {"flags":["stream disconnected","retry"],"duration":320},
                         {"flags":["reconnect","overloaded"],"duration":12},
                         {"flags":[],"duration":31}])
        self.assertEqual(values["unknown"]["n"], 1)
        self.assertEqual(values["no_drop"]["max"], 31)
        self.assertEqual(values["dropped"]["n"], 2)
        self.assertEqual(values["dropped"]["slow"], 1)
        self.assertIsNone(groups([])["dropped"]["median"])

    def test_parallel_requests_do_not_double_count(self):
        a = [{"start":4,"duration":6},{"start":5,"duration":2},
             {"start":7,"duration":5},{"start":15,"duration":4}]
        self.assertEqual(elapsed(a), 12)
        self.assertEqual(elapsed([]), 0)

