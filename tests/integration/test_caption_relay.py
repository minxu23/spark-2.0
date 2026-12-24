"""A Mac at home fetches for a server that YouTube refuses."""
import base64
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import unittest
from unittest.mock import patch
import zipfile

from packages.foundation import relays
from packages.foundation.workspace import Problem
from servers.service import listener
import test_cloud_episodes
from test_cloud_episodes import CAPTION, OWNER, WORDS, Worker, collected

PROJECT = Path(__file__).resolve().parents[2]


class Relay(test_cloud_episodes.Server):
    def setUp(self):
        super().setUp()
        self.space.turned_away = time.time()

    def add(self, token=OWNER):
        return self.call(token, "relay_add", label="Mac mini")["key"]

    def work(self, worker, lane=None):
        while self.space.step(worker, lane):
            pass

    def bring(self, key, lease, **data):
        return self.call(key, "relay_submit", id=lease, **(data or dict(captions=base64.b64encode(CAPTION).decode(), format="vtt", duration=9)))

    def status(self, key, token=None):
        return self.call(token or self.alice, "status", id=key)

    def later(self, seconds):
        self.enterContext(patch.object(relays.time, "time", return_value=time.time() + seconds))

    def test_a_relay_at_work_is_asked_first(self):
        relay = self.add()
        self.assertEqual(self.call(relay, "relay_claim"), {})
        key = self.submit(self.alice)
        seen = []
        worker = Worker(collect=lambda task, note: seen.append(json.loads(Path(task["given"]).read_text())) or collected())
        self.work(worker)
        self.assertEqual((worker.seen, self.status(key)["execution"]["waitReason"]), ([], "relay"))
        task = self.call(relay, "relay_claim")
        self.assertEqual((task["video"], task["want"], set(task)), ("abcdefghijk", "captions", {"id", "video", "want", "titles"}))
        self.assertEqual(self.call(relay, "relay_claim"), {})
        self.bring(relay, task["id"])
        self.work(worker)
        self.assertEqual((self.status(key)["state"], seen[0]["format"], base64.b64decode(seen[0]["captions"])), ("done", "vtt", CAPTION))
        self.assertEqual(list((self.root / "relay-files").iterdir()), [])
        self.refused("lease_lost", relay, "relay_submit", id=task["id"], error="unavailable", refused=False)

    def test_the_server_works_alone_without_a_relay_and_while_it_sleeps(self):
        worker = Worker(collect=dict(error="youtube_access", refused=True))
        key = self.submit(self.alice)
        self.work(worker)
        self.assertEqual(self.status(key)["error"], "youtube_access")
        relay = self.add()
        key = self.submit(self.alice, request="2")
        self.work(worker)
        # YouTube has refused the server, so only the relay can help, whenever it comes back.
        self.assertEqual((self.status(key)["state"], self.status(key)["execution"]["waitReason"]), ("queued", "relay_offline"))
        self.assertTrue(self.call(relay, "relay_claim")["id"])

    def test_the_server_goes_first_until_youtube_refuses_it(self):
        self.space.turned_away = 0
        relay = self.add()
        self.call(relay, "relay_claim")
        first = self.submit(self.alice)
        self.work(Worker(collect=collected()))
        self.assertEqual((self.status(first)["state"], self.call(relay, "relay_claim")), ("done", {}))
        self.submit(self.alice, video="bbbbbbbbbbb", request="2")
        worker = Worker(collect=dict(error="youtube_access", refused=True))
        self.work(worker)
        self.submit(self.alice, video="ccccccccccc", request="3")
        self.work(worker)
        self.assertEqual(len(worker.seen), 1)
        self.assertEqual(sorted(self.call(relay, "relay_claim")["video"] for _ in range(2)), ["bbbbbbbbbbb", "ccccccccccc"])
        self.later(3660)
        self.call(relay, "relay_check")
        self.submit(self.alice, video="ddddddddddd", request="4")
        self.work(worker)
        self.assertEqual(worker.seen[-1]["video"], "ddddddddddd")

    def test_the_server_tries_again_when_the_relay_is_refused_too(self):
        relay = self.add()
        self.call(relay, "relay_claim")
        key = self.submit(self.alice)
        worker = Worker(collect=collected())
        self.work(worker)
        self.bring(relay, self.call(relay, "relay_claim")["id"], error="youtube_access", refused=True)
        self.work(worker)
        self.assertEqual((worker.seen, self.status(key)["state"]), ([], "queued"))
        self.later(3660)
        self.call(relay, "relay_check")
        self.work(worker)
        self.assertEqual(self.status(key)["state"], "done")

    def test_a_relay_that_disappears_gives_the_task_back(self):
        relay = self.add()
        self.call(relay, "relay_claim")
        key = self.submit(self.alice)
        worker = Worker(collect=collected())
        self.work(worker)
        self.call(OWNER, "relay_remove", id=self.call(OWNER, "relays")["items"][0]["id"])
        self.refused("access_denied", relay, "relay_claim")
        self.work(worker)
        self.assertEqual(self.status(key)["state"], "done")

    def test_refusals_go_back_into_the_queue_and_answers_end_it(self):
        relay = self.add()
        self.call(relay, "relay_claim")
        key = self.submit(self.alice, audio=False)
        self.work(Worker())
        self.bring(relay, self.call(relay, "relay_claim")["id"], error="youtube_access", refused=True)
        self.assertEqual((self.status(key)["state"], self.call(relay, "relay_claim")), ("queued", {}))
        self.later(700)
        self.bring(relay, self.call(relay, "relay_claim")["id"], error="no_captions", refused=False)
        self.assertEqual(self.status(key)["error"], "no_captions")

    def test_sound_arrives_in_parts(self):
        relay = self.add()
        self.call(relay, "relay_claim")
        key, heard = self.submit(self.alice), []
        worker = Worker(transcribe=lambda task, note: heard.append((Path(task["given"]).read_bytes(), task["expected"])) or
                        collected("local_asr", raw=b"First", form="txt"))
        self.work(worker)
        self.bring(relay, self.call(relay, "relay_claim")["id"], error="no_captions", refused=False)
        task = self.call(relay, "relay_claim")
        self.assertEqual(task["want"], "audio")

        def part(offset, data, last=False):
            return self.call(relay, "relay_audio", id=task["id"], offset=offset, data=base64.b64encode(data).decode(), last=last, duration=9)
        part(0, b"abc")
        part(0, b"abc")
        with self.assertRaises(Problem):
            part(9, b"x")
        part(3, b"de", True)
        self.work(worker, "transcribe")
        self.assertEqual(heard, [(b"abcde", 9)])
        self.work(worker, "summarize")
        self.assertEqual(self.status(key)["state"], "done")

    def test_a_key_can_do_nothing_else_and_ends_with_its_member(self):
        relay = self.add(self.alice)
        for op in ("capabilities", "jobs", "search", "relays", "relay_add", "submit"):
            with self.subTest(op), self.assertRaises(Problem):
                self.call(relay, op)
        with self.assertRaises(Problem):
            self.call(self.alice, "relay_claim")
        self.assertNotIn(relay, json.dumps(self.call(self.alice, "relays")))
        # A member's relay learns nothing about the videos of others.
        self.call(relay, "relay_claim")
        self.submit(self.bob)
        worker = Worker(collect=collected())
        self.work(worker)
        self.assertEqual(len(worker.seen), 1)
        self.space.call("revoke", OWNER, {"id": self.call(self.alice, "capabilities")["member"]})
        self.refused("access_denied", relay, "relay_claim")

    def test_a_verified_transcript_is_reused_before_a_relay_is_asked(self):
        worker = Worker(collect=dict(error="no_captions"), transcribe=dict(collected("local_asr", raw=WORDS.encode(), form="txt"), asrVerified="1", title="Blue ship"))
        self.submit(self.alice)
        self.work(worker)
        self.call(self.add(), "relay_claim")
        key = self.submit(self.alice, request="2")
        self.work(worker)
        self.assertEqual((self.status(key)["state"], len(worker.seen)), ("done", 2))
        self.assertEqual(self.status(key)["title"], "Blue ship")

    def test_a_private_video_fails_at_once(self):
        self.add()
        key = self.submit(self.alice)
        self.work(Worker(collect=dict(error="youtube_access")))
        self.assertEqual(self.status(key)["error"], "youtube_access")

    def test_captions_that_appear_later_are_read(self):
        relay = self.add()
        self.call(relay, "relay_claim")
        self.submit(self.alice)
        self.work(Worker())
        for error in ("no_captions", "captions_appeared"):
            self.bring(relay, self.call(relay, "relay_claim")["id"], error=error, refused=False)
        self.assertEqual(self.call(relay, "relay_claim")["want"], "captions")

    def test_a_restored_backup_lacks_the_file_so_it_is_fetched_again(self):
        relay = self.add()
        self.call(relay, "relay_claim")
        self.submit(self.alice)
        self.work(Worker())
        self.bring(relay, self.call(relay, "relay_claim")["id"])
        file, = (self.root / "relay-files").iterdir()
        file.unlink()
        relays.tidy(self.space)
        self.work(Worker())
        self.assertTrue(self.call(relay, "relay_claim")["id"])

    def test_waiting_files_and_paused_tasks_cannot_fill_the_disk(self):
        relay = self.add(self.alice)
        self.call(relay, "relay_claim")
        key = self.submit(self.alice)
        self.work(Worker())
        lease = self.call(relay, "relay_claim")["id"]
        with patch.object(relays, "WAITING_MOST", 10):
            with self.assertRaises(Problem) as caught:
                self.bring(relay, lease)
        self.assertEqual(str(caught.exception), "storage_full")
        self.call(self.alice, "pause", id=key)
        with self.assertRaises(Problem):
            self.bring(relay, lease)

    def test_missing_tools_do_not_look_like_a_withdrawn_key(self):
        relay = self.add()
        self.space.own_models = False
        self.refused("worker_disabled", relay, "relay_claim")

    def test_a_new_token_frees_the_tasks_of_its_relays(self):
        relay = self.add(self.alice)
        self.call(relay, "relay_claim")
        key = self.submit(self.alice)
        self.work(Worker())
        self.call(relay, "relay_claim")
        with self.space.transaction() as c:
            relays.clear(c, c.execute("SELECT owner FROM jobs WHERE id=?", (key,)).fetchone()[0])
        self.work(Worker(collect=collected()))
        self.assertEqual(self.status(key)["state"], "done")

    def test_cancelling_ends_the_lease(self):
        relay = self.add()
        self.call(relay, "relay_claim")
        key = self.submit(self.alice)
        self.work(Worker())
        lease = self.call(relay, "relay_claim")["id"]
        self.call(self.alice, "cancel", id=key)
        with self.assertRaises(Problem):
            self.bring(relay, lease)

    def test_the_program_from_the_package(self):
        built = subprocess.run(["bash", PROJECT / "tools/build-caption-relay.sh", self.root], capture_output=True, text=True, check=True).stdout.strip()
        with zipfile.ZipFile(built) as archive:
            archive.extractall(self.root)
        home = self.root / "spark-caption-relay"
        (home / "bin").mkdir()
        (home / "bin/yt-dlp").write_text(f"""#!{sys.executable}
import json, sys
from pathlib import Path
a = sys.argv
if "-U" in a: sys.exit()
if "--dump-single-json" in a:
    print(json.dumps(dict(subtitles=dict(en=[dict(ext="vtt")]), automatic_captions={{}}, language="en", duration=9, title="Blue\\nship")))
else: Path(a[a.index("-o") + 1].replace("%(ext)s", "en.vtt")).write_bytes({CAPTION!r})
""")
        os.chmod(home / "bin/yt-dlp", 0o755)
        with listener(self.space, 0) as server:
            import threading
            thread = threading.Thread(target=server.serve_forever)
            thread.start()
            try:
                key = self.add()
                (home / "settings.json").write_text(json.dumps(dict(address=f"http://127.0.0.1:{server.server_address[1]}", key=key)))
                env = dict(PATH=os.environ["PATH"], HOME=str(self.root))
                subprocess.run([sys.executable, home / "relay.py", "check"], env=env, check=True, timeout=30)
                self.call(key, "relay_claim")
                job = self.submit(self.alice)
                worker = Worker(collect=collected())
                self.work(worker)
                with subprocess.Popen([sys.executable, home / "relay.py"], env=env, stdout=subprocess.PIPE, text=True) as process:
                    for _ in range(300):
                        self.work(worker)
                        if self.status(job)["state"] == "done":
                            break
                        time.sleep(0.1)
                    process.terminate()
                    said = process.stdout.read()
                self.assertEqual(self.status(job)["state"], "done")
                self.assertEqual(self.status(job)["title"], "Blue ship")
                self.assertIn("已推送 abcdefghijk", said)
                self.assertNotIn(key, said)
                self.call(OWNER, "relay_remove", id=self.call(OWNER, "relays")["items"][0]["id"])
                ended = subprocess.run([sys.executable, home / "relay.py"], env=env, capture_output=True, text=True, timeout=30)
                self.assertEqual(ended.returncode, 0)
                self.assertIn("密钥已撤销", ended.stdout)
            finally:
                server.shutdown()
                thread.join()

    def test_only_encrypted_addresses(self):
        spec = importlib.util.spec_from_file_location("relay", PROJECT / "tools/caption-relay/relay.py")
        relay = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(relay)
        for address in ("http://example.com", "example.com", "https://a:b@example.com", "https://example.com/x"):
            with self.subTest(address), self.assertRaises(ValueError):
                relay.Server(address, "k")


if __name__ == "__main__":
    unittest.main()
