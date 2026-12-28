"""Exercise the worker protocol with an offline executable in place of yt-dlp."""
import json
import os
from pathlib import Path
import secrets
import subprocess
import sys
import tempfile
import unittest

from packages.foundation.workspace import Workspace


class MediaWorkerOffline(unittest.TestCase):
    def collect(self, warning="", body="", task=None):
        with tempfile.TemporaryDirectory() as home:
            root = Path(home)
            lock = root / ".cache/spark2/youtube-v1.lock"
            lock.parent.mkdir(parents=True)
            lock.write_text("0 1\n")
            lock.chmod(0o600)
            downloader = root / "download"
            downloader.write_text("""#!/bin/sh
echo "$*" >> "$HOME/calls"
case " $* " in
  *" --dump-single-json "*)
    echo "$WARNING" >&2
    echo '{"duration":900,"subtitles":{"zh-CN":[{"ext":"vtt"}],"en":[{"ext":"vtt"}]},"automatic_captions":{"zh_cn":[{"ext":"vtt"}],"en":[{"ext":"vtt"}]}}'
    ;;
  *)
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --sub-langs) shift; lang=$1 ;;
        -o) shift; printf '%s' "$BODY" > "${1%/*}/video.$lang.vtt" ;;
      esac
      shift
    done
    ;;
esac
""")
            downloader.chmod(0o700)
            run = subprocess.run([sys.executable, "-B", "-m", "packages.episodes"],
                                 env=dict(HOME=home, TMPDIR=home, SPARK_NO_BROWSER="1", SPARK_YTDLP=str(downloader),
                                          WARNING=warning, BODY=body, PATH="/usr/bin:/bin"),
                                 input=json.dumps(task or dict(stage="collect", video="abcdefghijk", allowAudio=True)),
                                 text=True, capture_output=True, check=True, timeout=30)
            result = json.loads(run.stdout.splitlines()[-1])["result"]
            return result, (root / "calls").read_text().splitlines(), int(lock.read_text().split()[1])

    def test_zero_exit_does_not_hide_refusal(self):
        for warning, expected, streak in [
            ("WARNING: HTTP Error 429", dict(error="youtube_limited", refused=True), 2),
            ("WARNING: Private video", dict(error="youtube_access"), 1),
        ]:
            with self.subTest(warning):
                result, calls, actual = self.collect(warning)
                self.assertEqual((result, len(calls), actual), (expected, 1, streak))

    def test_copied_tracks_and_real_output(self):
        result, calls, streak = self.collect("id=abc429def", "WEBVTT\n\n00:00.000 --> 15:00.000\n第一段真实文字。\n")
        self.assertIn("--sub-langs zh-CN ", calls[-1])
        self.assertEqual((result["transcript"], streak), ("第一段真实文字。", 0))

    def test_comment_cannot_complete_a_truncated_track(self):
        result, _, streak = self.collect(body="WEBVTT\n\n00:00.000 --> 01:00.000\n开头。\n\nNOTE\n14:59.000 --> 15:00.000\n注释。\n")
        self.assertEqual((result.get("error"), "transcript" in result, streak), ("captions_incomplete", False, 1))

    def test_incomplete_worker_output_stays_retryable_without_audio(self):
        for mode in ("team", "cloud"):
            with self.subTest(mode), tempfile.TemporaryDirectory() as home:
                token = secrets.token_urlsafe(32)
                db = Path(home) / "service.sqlite"
                space = Workspace(db, mode, owner=token, enabled=True)
                space.own_models = True
                job = space.call("submit", token, dict(video="abcdefghijk", allowAudio=True, request="offline"))["id"]
                collect = self.collect
                results = []

                class Worker:
                    def run(self, task, cancelled, note):
                        response, _, _ = collect(task=task, body=(
                            "WEBVTT\n\n00:00.000 --> 01:00.000\n开头。\n\nNOTE ignored\n14:59.000 --> 15:00.000\n注释。\n"))
                        results.append(response)
                        return response

                self.assertTrue(space.step(Worker(), "collect"))
                self.assertEqual(results, [{"error": "captions_incomplete"}])
                reopened = Workspace(db, mode, enabled=True)
                status = reopened.call("status", token, dict(id=job))
                self.assertEqual((status["state"], status["error"]), ("failed", "captions_incomplete"))
                self.assertFalse(status.get("transcript"))
                with reopened.transaction() as c:
                    self.assertEqual(c.execute("SELECT count(*) FROM job_audio").fetchone()[0], 0)
                reopened.call("retry", token, dict(id=job))
                self.assertEqual(reopened.call("status", token, dict(id=job))["state"], "queued")
