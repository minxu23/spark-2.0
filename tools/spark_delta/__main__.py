"""Run from the checkout with python3 -m tools.spark_delta."""

import argparse
import json
import os
from pathlib import Path

from .run import conflict_list, links, rollback, run
from .store import initialize


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description="Spark 本地资料增量迁移，默认只预览")
    parser.add_argument(
        "--state",
        type=Path,
        default=Path.home() / "Library/Application Support/Spark Migration/V43",
    )
    commands = parser.add_subparsers(dest="command")
    seed = commands.add_parser("init")
    for arg in ("source", "target", "records"):
        seed.add_argument("--" + arg, type=Path, required=True)
    commands.add_parser("preview")
    commands.add_parser("conflicts")
    commands.add_parser("keep-current").add_argument("choice", nargs=3, metavar="BATCH_ID_FIELD")
    commands.add_parser("apply").add_argument("--expect", required=True)
    commands.add_parser("links").add_argument("--output", type=Path, required=True)
    for command in ("rollback", "recover"):
        commands.add_parser(command).add_argument("batch")
    args = parser.parse_args()
    if args.command == "init":
        result = initialize(args.source, args.target, args.state, args.records)
    elif args.command in ("rollback", "recover"):
        result = rollback(args.state, args.batch, args.command == "recover")
    elif args.command == "links":
        result = links(args.state, args.output)
    elif args.command in ("conflicts", "keep-current"):
        result = conflict_list(args.state, getattr(args, "choice", None))
    else:
        result = run(args.state, getattr(args, "expect", None))
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
