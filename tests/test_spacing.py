import subprocess
import sys
import unittest
from pathlib import Path


class SpacingTest(unittest.TestCase):
    def test_no_space_between_digits_and_chinese(self):
        tool = Path(__file__).resolve().parents[1] / "tools" / "check_spacing.py"
        done = subprocess.run([sys.executable, str(tool)], capture_output=True, text=True)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
