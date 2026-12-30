"""Query Spark's offline handoff from any directory, without a browser or packages."""
import argparse
import json
import zipfile
from pathlib import Path

parser = argparse.ArgumentParser(description="查逐页标注。默认输出文字摘要，加 --json 可读完整样式、图标与状态。")
parser.add_argument("scene", nargs="?", default="today", help="场景 ID，如 today、shows、subDetail")
parser.add_argument("query", nargs="?", default="", help="名称、角色或动作的一部分")
parser.add_argument("--device", choices=("phone", "duo", "pad", "fold"), default="fold")
parser.add_argument("--mode", choices=("light", "dark"), default="light")
parser.add_argument("--list", action="store_true", help="所有场景和操作路径")
parser.add_argument("--json", action="store_true", help="完整 JSON，展开样式、父层、SVG")
args = parser.parse_args()
part = f"{args.device}-{args.mode}"
with zipfile.ZipFile(Path(__file__).with_name("layouts.zip")) as data:
    frames = json.loads(data.read(part + ".json"))
    tokens = json.loads(data.read("tokens.json"))
scenes = frames["scenes"]
if args.list:
    entries = [{k: scene[k] for k in ("key", "title", "group", "steps")} for scene in scenes.values()]
    if args.json:
        print(json.dumps(entries, ensure_ascii=False, indent=2))
    else:
        for scene in entries:
            print(scene["key"], scene["group"], scene["title"], " → ".join(scene["steps"]), sep="\t")
    raise SystemExit
if args.scene not in scenes:
    parser.error("找不到该场景。请用 --list 查询场景 ID。")
scene = scenes[args.scene]
matches = []
for i, row in enumerate(scene["rows"]):
    if not any(args.query.casefold() in row[k].casefold() for k in ("role", "name", "action")):
        continue
    match = dict(row, index=i, style=frames["styles"][row["style"]])
    if "icon" in row:
        match["svg"] = frames["icons"][row["icon"]]
    if row["parent"] >= 0:
        parent = scene["rows"][row["parent"]]
        match["parentRole"] = parent["role"]
        match["localXY"] = [round(a - b, 2) for a, b in zip(row["bounds"][:2], parent["bounds"])]
    matches.append(match)
if not matches:
    parser.error("该场景下找不到匹配组件。")
device = tokens["devices"][args.device]
if args.json:
    result = {**scene, "rows": matches, "sourceSHA256": tokens["sourceSHA256"], "device": device,
              "mode": args.mode, "colors": tokens["colors"][args.mode]}
    print(json.dumps(result, ensure_ascii=False, indent=2))
else:
    print(part, device["canvas"], scene["title"], " → ".join(scene["steps"]))
    print("序号", "组件", "名称", "动作", "x,y,w,h", "字号/行高", "字重", "前景", "背景", sep="\t")
    for row in matches:
        style = row["style"]
        print(row["index"], row["role"], row["name"], row["action"], row["bounds"],
              style["fontSize"] + "/" + style["lineHeight"], style["fontWeight"], style["color"],
              style["backgroundColor"], sep="\t")
