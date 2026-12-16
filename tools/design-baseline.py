"""Refresh approved screenshots explicitly, otherwise fail on changed pixels."""
import sys
from pathlib import Path
from shutil import copyfile
from PIL import Image, ImageChops

root = Path(__file__).resolve().parents[1]
images = root / "design/prototypes/apple"
review = root / ".local/review"
mapping = {n: n+"-1440-浅" for n in ["晨报","分栏","书架","会议","阅读","笔记","助手","复盘","我的","专注"]}
mapping.update({"平板":"书架-1194-浅","手机":"复盘-393-浅","手机今天":"晨报-393-浅",
                "手机助手":"助手-393-浅","深色复盘":"复盘-1260-深","Mac紧凑窗口":"晨报-1260-浅"})
mapping.update({"统一书架":"Mac-library","统一书架绿色":"Mac-绿色","团队服务":"Mac-team"})
mapping.update({"Mac今天":"Mac-home","Mac相关阅读":"Mac-阅读-1260","Mac文末推荐":"Mac-阅读-1024"})
mapping.update({"Mac打开资料库":"Mac-start","Mac分栏":"Mac-split"})
mapping.update({"Mac阅读版式":"Mac-typeset","Mac版式试读":"Mac-版式试读"})
mapping.update({"Mac今日简报":"Mac-brief","Mac简报已读":"Mac-briefRead",
                "Mac暂无重要变化":"Mac-quiet","手机简报":"手机简报"})
changed = []
for label,scene in mapping.items():
    baseline = images / (label + ".png")
    render = review / (scene + ".png")
    if "--approve" in sys.argv:
        copyfile(render, baseline)
    with Image.open(render) as current, Image.open(baseline) as ref:
        if ref.size != current.size or ImageChops.difference(ref.convert("RGB"),current.convert("RGB")).getbbox():
            changed.append(label)
if changed:
    raise SystemExit("以下基准有变化，请核对  " + "、".join(changed))
print(len(mapping), "张基准图核对通过")
