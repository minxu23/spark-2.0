"""Offline shared-lock tests. Never use the developer's HOME."""
import io
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

from packages.foundation import subscription_fetch as fetch, youtube_gate as gate


class GateTests(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, SPARK_NO_BROWSER="1"))
        self.path = Path(home) / ".cache/spark2/youtube-v1.lock"

    def state(self):
        return tuple(map(int, self.path.read_bytes().split()))

    def test_process_exclusion_and_crash(self):
        script = """
from packages.foundation.youtube_gate import channel_gate
import os
print('ready', flush=True)
with channel_gate():
    os._exit(17)
"""
        with gate.channel_gate():
            inode = self.path.stat().st_ino
            child = self.enterContext(subprocess.Popen(
                [sys.executable, "-B", "-c", script], stdout=subprocess.PIPE))
            self.assertEqual(child.stdout.readline(), b"ready\n")
            # Remove the cooldown so only flock can prevent entry.
            self.path.write_bytes(b"0 0\n")
            with self.assertRaises(subprocess.TimeoutExpired):
                child.wait(timeout=0.3)
        self.assertEqual(child.wait(timeout=8), 17)
        self.assertEqual(inode, self.path.stat().st_ino)
        self.assertGreater(self.state()[0], time.time()*1000 + 3000)

    def test_permissions(self):
        self.path.parent.mkdir(parents=True)
        self.path.symlink_to(self.path.parent / "missing")
        with self.assertRaises(OSError), gate.channel_gate():
            self.fail()

    def test_public_file(self):
        self.path.parent.mkdir(parents=True)
        self.path.touch()
        self.path.chmod(0o644)
        with self.assertRaises(PermissionError), gate.channel_gate():
            self.fail()

    def test_backoff(self):
        with patch.object(gate.time, "sleep") as sleep, patch.object(
                gate.time, "time_ns", return_value=1000000000), patch.object(
                gate.time, "time", return_value=0):
            for i, seconds in enumerate((60, 120, 240, 300, 300), 1):
                with self.assertRaises(gate.RateLimited), gate.channel_gate():
                    raise gate.RateLimited()
                self.assertEqual(self.state(), (1000 + seconds*1000, min(i, 4)))
            sleep.assert_called_with(300)
            with gate.channel_gate():
                pass
            self.assertEqual(self.state(), (6000, 4))
            with self.assertRaises(OSError), gate.channel_gate():
                raise OSError()
            self.assertEqual(self.state(), (6000, 4))

    def test_redirect_and_status(self):
        answer = (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("8.8.8.8", 443))
        with patch.object(fetch.socket, "getaddrinfo", return_value=[answer]), \
                patch.object(fetch.socket, "socket"), patch.object(fetch.ssl, "SSLContext") as tls:
            stream = tls.return_value.wrap_socket.return_value.__enter__.return_value
            stream.makefile.side_effect = [
                io.BytesIO(b"HTTP/1.1 302 Found\r\nLocation: https://youtu.be/x\r\n\r\n"),
                io.BytesIO(b"HTTP/1.1 429 Slow\r\n\r\n"),
                io.BytesIO(b"HTTP/1.1 200 OK\r\n\r\nok")]
            with self.assertRaises(gate.RateLimited):
                fetch._fetch("https://notyoutube.com/")
            self.assertEqual(self.state()[1], 1)
            self.assertEqual(fetch._fetch("https://news.example/")[2], b"ok")

    def test_wait_excludes_deadline_and_slot(self):
        from threading import BoundedSemaphore
        with gate.channel_gate():
            pass
        slots = BoundedSemaphore(1)
        clock = [0]

        def wait(seconds):
            self.assertTrue(slots.acquire(False))
            slots.release()
            clock[0] += 300

        def download(url, end, active, gated, hops, feed):
            return end - clock[0]

        with patch.object(fetch, "_SLOTS", slots), patch.object(gate.time, "sleep", wait), \
                patch.object(fetch, "monotonic", lambda: clock[0]), \
                patch.object(fetch, "_download", download):
            self.assertEqual(fetch._fetch("https://m.youtube.com/"), fetch._TIMEOUT)
            self.assertEqual(clock[0], 300)
