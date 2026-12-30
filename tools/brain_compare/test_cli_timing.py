import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from cli_timing import observe


class TimingTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.trace = Path(temp.name) / "events.json"

    def run_process(self, source, timeout=3):
        proc = subprocess.Popen([sys.executable, "-u", "-c", source], text=True,
                                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        return observe(proc, "confidential", self.trace, timeout)

    def test_no_user_data_is_written_and_streams_are_drained(self):
        out, err = self.run_process("""
import json, sys
text=sys.stdin.read()
print('overloaded '+text+'x'*100000,file=sys.stderr)
print(json.dumps({'type':'turn.started'}))
print(json.dumps({'type':'error','message':'stream disconnected '+text}))
print(json.dumps({'type':'item.completed','item':{'type':'agent_message','text':text}}))
print(json.dumps({'type':'turn.completed','usage':{'output_tokens':3}}))
""")
        self.assertIn("confidential",out)
        self.assertIn("overloaded",err)
        log=self.trace.read_text()
        self.assertNotIn("confidential",log)
        self.assertNotIn("output_tokens",log)
        self.assertIn("overloaded",log)
        self.assertIn("stream disconnected",log)
        rows=json.loads(log)
        self.assertEqual([x["kind"] for x in rows if x["kind"]!="stderr"],
                         ["spawned","turn.started","error","answer.complete","turn.completed","exit"])
        self.assertEqual(sorted(e["seconds"] for e in rows),[e["seconds"] for e in rows])

    def test_no_receipt_after_timeout(self):
        with self.assertRaises(subprocess.TimeoutExpired):
            self.run_process("import time;time.sleep(10)",0.15)
        self.assertEqual(json.loads(self.trace.read_text())[-1]["kind"],"timeout")

    def test_receipt_precedes_stalled_exit(self):
        out,_=self.run_process("""import time
print('{"type":"turn.completed","usage":{"output_tokens":4}}')
time.sleep(10)""",1)
        self.assertEqual(json.loads(out)["usage"]["output_tokens"],4)

    def test_missing_log_folder_does_not_lose_reply(self):
        self.trace=self.trace.parent/'missing'/'events.json'
        out,_=self.run_process("print('response')")
        self.assertEqual(out.strip(),"response")

    def test_read_server_delay_with_no_free_text(self):
        self.run_process("""import sys
for msg in [
 'stream disconnected - retrying sampling request (1/5 in 358.997521166s)... sampling_error=Selected model is at capacity. confidential',
 'stream disconnected - retrying sampling request (2/5 in 326.9939154s)... sampling_error=Selected model is at capacity. confidential',
 'retrying response stream delay=309.9992s error_kind="server_overloaded" confidential',
 'stream disconnected - retrying sampling request (4/5 in 650ms)... confidential',
 'retry delay=1250s confidential']:
    print(msg,file=sys.stderr)
""")
        self.assertNotIn('confidential',self.trace.read_text())
        rows = [x for x in json.loads(self.trace.read_text()) if x['kind']=='stderr']
        self.assertEqual([v.get("retry_seconds") for v in rows], [358.998,326.994,309.999,0.65,None])
        self.assertIn('model is at capacity', rows[0]['flags'])
