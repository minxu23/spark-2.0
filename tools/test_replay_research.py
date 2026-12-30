"""Offline checks for the frozen evidence reader. No vault or model required."""
import itertools
import unittest

from replay_research import order_by_evidence


class ReaderTests(unittest.TestCase):
    def setUp(self):
        self.rows = [("d1", "正文" * 500 + "完"), ("d2", "材料二"), ("d2", "另一段")]
        self.inputs = [
            f"[E{i}] 资料{i}\n{passage}\n" for i, (_, passage) in enumerate(self.rows, 1)
        ]

    def test_uses_delivered_identity_not_file_order(self):
        for rows in itertools.permutations(self.rows):
            for items in itertools.permutations(self.inputs):
                self.assertEqual(order_by_evidence(rows, items), self.rows)
                self.assertEqual(order_by_evidence(rows, ["".join(items)]), self.rows)

    def test_missing_duplicate_or_truncated_is_not_full_delivery(self):
        for rows in (self.inputs[1:], self.inputs * 2,
                     [self.inputs[0][:-3]] + self.inputs[1:],
                     [self.inputs[0].replace("E1", "E4")] + self.inputs[1:],
                     [self.inputs[0] + "材料二"] + self.inputs[1:]):
            with self.assertRaises(ValueError):
                order_by_evidence(self.rows, rows)


if __name__ == "__main__":
    unittest.main()
