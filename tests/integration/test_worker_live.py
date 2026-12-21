"""Opt-in smoke test. Public videos only. No cloud inference, user library or audio."""
import base64
import hashlib
import os
import re
import tempfile
import time
import unittest

from servers.service import service, worker


@unittest.skipUnless(os.getenv("SPARK_PUBLIC_CAPTION_IDS") and os.getenv("SPARK_WORKER_TEST")
                     and os.getenv("SPARK_EPISODE_MODEL"), "requires public fixtures and a local model")
class PublicEpisodes(unittest.TestCase):
    def assert_live_result(self, result):
        self.assertTrue(result.get("source") == "youtube", "expected YouTube captions")
        transcript = result.get("transcript")
        summary = result.get("summary")
        self.assertTrue(isinstance(transcript, str) and transcript.strip(), "empty transcript")
        self.assertTrue(isinstance(summary, str) and summary.strip(), "empty summary")
        # Ignore case and whitespace when detecting a copy of the complete manuscript.
        normalized_transcript = " ".join(transcript.casefold().split())
        normalized_summary = " ".join(summary.casefold().split())
        self.assertFalse(normalized_transcript in normalized_summary, "summary repeats the complete transcript")

        fmt = result.get("rawTranscriptFormat")
        self.assertTrue(fmt in ("vtt", "srt"), "expected an original YouTube VTT or SRT track")
        encoded = result.get("rawTranscriptBase64")
        self.assertTrue(isinstance(encoded, str) and encoded, "missing original caption bytes")
        try:
            raw = base64.b64decode(encoded, validate=True)
        except ValueError:
            raise self.failureException("invalid caption base64") from None
        self.assertTrue(raw and base64.b64encode(raw).decode("ascii") == encoded,
                        "empty or noncanonical caption base64")
        self.assertTrue(hashlib.sha256(raw).hexdigest() == result.get("rawTranscriptSHA256"),
                        "original caption SHA-256 mismatch")
        try:
            text = raw.decode("utf-8-sig")
        except UnicodeDecodeError:
            raise self.failureException("original caption is not UTF-8") from None
        if fmt == "vtt":
            self.assertTrue(re.match(r"^WEBVTT(?:[ \t]|\r?\n|$)", text), "missing WebVTT header")
        stamp = r"(?:\d+:)?\d{2}:\d{2}\.\d{3}" if fmt == "vtt" else r"\d{2}:\d{2}:\d{2},\d{3}"
        self.assertTrue(re.search(rf"^\s*{stamp}[ \t]+-->[ \t]+{stamp}", text, re.MULTILINE),
                        "original caption has no timestamp cue in its declared format")

    def test_capture(self):
        videos = dict.fromkeys(video.strip() for video in os.environ["SPARK_PUBLIC_CAPTION_IDS"].split(","))
        for fixture_number, video in enumerate(videos, start=1):
            with self.subTest(fixture=fixture_number), tempfile.TemporaryDirectory() as root:
                request = dict(video=video, request=video, allowAudio=False)
                with service(root, "team", initialize=True,
                             execute=worker(os.environ["SPARK_WORKER_TEST"])) as account:
                    key = account("submit", **request)["id"]
                    deadline = time.monotonic() + 900
                    while True:
                        result = account("status", id=key)
                        if result["state"] in ("failed", "done", "cancelled"):
                            break
                        if time.monotonic() >= deadline:
                            account("cancel", id=key)
                            self.fail("episode did not finish within 900 seconds")
                        time.sleep(0.5)
                    self.assertTrue(result["state"] == "done", "episode did not complete successfully")
                    self.assert_live_result(result)

                # Submit requires an enabled worker. A replay must never reach the live worker.
                with service(root, "team", execute=lambda _: {"error": "stage_failed"}) as reopened:
                    persisted = reopened("status", id=key)
                    self.assertTrue(persisted == result, "completed result changed after reopening")
                    replay = reopened("submit", **request)
                    self.assertTrue(replay.get("id") == key, "identical request returned a different job ID")
                    self.assertTrue(replay == persisted, "replay changed the completed result")
