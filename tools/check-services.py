"""Use two temporary loopback servers. No real vault, account, media or model required."""
from contextlib import ExitStack
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from servers.service import service, listener


def fixture(task):
    if task["stage"] == "collect":
        return dict(source="youtube", transcript="Transcript.", highlights="Quote.")
    return dict(summary="样例摘要")


def main():
    with ExitStack() as stack:
        root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        for mode in ("team", "cloud"):
            session = stack.enter_context(service(root/mode, mode, initialize=True, execute=fixture))
            server = stack.enter_context(listener(session.workspace, 0))
            thread = threading.Thread(target=server.serve_forever)
            thread.start()
            stack.callback(thread.join)
            stack.callback(server.shutdown)
            (root/mode/"address").write_text("http://127.0.0.1:" + str(server.server_port))
        env = dict(os.environ, SPARK_TEST_SERVICES=str(root), SPARK_NO_BROWSER="1")
        subprocess.run(["swift", "test", "--package-path", "clients/apple/macOS", "--scratch-path",
                        ".local/macOS/service-build", "--filter", "ServiceConnectionTests"],
                       env=env, cwd=ROOT, check=True)


if __name__ == "__main__":
    main()
