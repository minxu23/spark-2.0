"""Opt-in smoke test. Public videos only. No cloud inference, user library or audio."""
import os
import tempfile
import time
import unittest

from servers.service import service, worker


@unittest.skipUnless(os.getenv("SPARK_PUBLIC_CAPTION_IDS") and os.getenv("SPARK_WORKER_TEST")
                     and os.getenv("SPARK_EPISODE_MODEL"), "requires public fixtures and a local model")
class PublicEpisodes(unittest.TestCase):
    def test_capture(self):
        with tempfile.TemporaryDirectory() as root, service(
                root, "team", initialize=True, execute=worker(os.environ["SPARK_WORKER_TEST"])) as account:
            for video in os.environ["SPARK_PUBLIC_CAPTION_IDS"].split(","):
                with self.subTest(video=video):
                    key = account("submit", video=video, request=video)["id"]
                    deadline = time.monotonic() + 900
                    while time.monotonic() < deadline:
                        result = account("status", id=key)
                        if result["state"] in ("failed","done","cancelled"):
                            break
                        time.sleep(0.5)
                    print("PROBE", video, result["state"], result.get("source"),
                          len(result.get("transcript") or ""), len(result.get("summary") or ""), flush=True)
                    self.assertEqual(result["state"], "done", result.get("error"))
                    self.assertEqual(result["source"], "youtube")
                    self.assertTrue(result["summary"] and result["transcript"])
