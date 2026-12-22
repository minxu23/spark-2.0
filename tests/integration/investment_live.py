"""Starts a throwaway Team service for InvestmentRemoteTests on the Mac and prints its address and tokens as JSON.

Run it from the repository root with Python 3.13. Everything lives in a temporary folder and goes when it stops."""
import json
import secrets
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from packages.foundation.workspace import Workspace  # noqa: E402
from servers.service import Session, listener  # noqa: E402

PORT = 18919


def main():
    with tempfile.TemporaryDirectory() as folder:
        token = secrets.token_urlsafe(32)
        space = Workspace(Path(folder) / "team.sqlite", "team", owner=token)
        owner = Session(space, token)
        people = [space.call("join", owner("invite", role="member")["invitation"], {}) for _ in range(2)]
        Session(space, people[0]["token"])("subscription_save", kind="info", name="行业新闻", url="https://feeds.example.invalid/a")
        with listener(space, PORT) as server:
            print(json.dumps({"SPARK_INVESTMENT_SERVICE": f"http://127.0.0.1:{PORT}", "SPARK_INVESTMENT_A": people[0]["token"],
                              "SPARK_INVESTMENT_B": people[1]["token"]}), flush=True)
            server.serve_forever()


if __name__ == "__main__":
    main()
