"""Offline preflight. Detect missing Apple capability markers, including untracked local replacements."""
import argparse
import subprocess
from pathlib import Path
import re
import json

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ("clients/apple/iOS/Spark", "clients/apple/iOS/ShareExtension", "clients/apple/Shared/Sources/SparkMobile")
TESTS = "clients/apple/Shared/Tests/SparkMobileTests"
# Missing names require review. A match does not mean the feature works.
FEATURES = {
    "Mac 配对、数据线与同步": ["MacSync", "CableTunnel", "MacSection"],
    "保险箱": ["VaultPage", "VaultReader", "Vault"],
    "联网与花费": ["SpendingPage", "Spending"],
    "云端资料选择与下载": ["CloudListing", "CloudBatch"],
    "研究项目与跨端上传": ["PhoneResearch"],
    "资料整理和可撤销指令": ["AgentView", "Organizer"],
    "研究长报告及核对": ["LongReport"],
    "今日简报和最近关注": ["PhoneBrief", "FocusTopic"],
    "主题与标签": ["TopicsKey", "ArticleTags", "SparkTags"],
    "笔记聚合": ["NotedPage", "ArticleNotesPage"],
    "原网页与关联资料": ["OriginalView", "Related"],
    "会议与场次归类": ["MeetingRole", "Gathering"],
    "分享接收": ["ShareIntake"],
    "图标选择": ["IconChoice"],
}

def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()

def fields(text):
    return set(re.findall(r"(?m)^\s*(?:@[\w.()]+\s+|(?:public|private|final|nonisolated|internal|fileprivate|open|indirect)\s+)*(?:actor|class|enum|struct|protocol|typealias)\s+(\w+)", text))

def collect(ref):
    ref = git("rev-parse", "--verify", "--end-of-options", ref+"^{commit}")
    baseline = git("ls-tree", "-r", "--name-only", ref, "--", *SOURCES, TESTS).splitlines()
    names = {s for s in baseline if s.endswith(".swift")}
    local = {p.relative_to(ROOT).as_posix() for folder in (*SOURCES, TESTS)
             for p in (ROOT/folder).rglob("*.swift") if p.is_file() and not p.is_symlink()}
    old = fields("\n".join(git("show", ref+":"+p) for p in sorted(names) if not p.startswith(TESTS+"/")))
    current = fields("\n".join((ROOT/p).read_text(encoding="utf-8") for p in sorted(local) if not p.startswith(TESTS+"/")))
    missing = {title:[n for n in ids if n in old and n not in current] for title, ids in FEATURES.items()}
    return dict(baseline=ref, head=git("rev-parse","HEAD"),
                appleChanges=int(git("rev-list", "--count", "HEAD.."+ref, "--", *SOURCES)),
                missingTypes={k:v for k,v in missing.items() if v},
                unknownMarkers=sorted({v for values in FEATURES.values() for v in values}-old),
                missingPaths=sorted(names-local), newPaths=sorted(local-names))

if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ref", default="main", help="本地已确认的历史版本或分支")
    parser.add_argument("--json", action="store_true")
    args=parser.parse_args()
    result=collect(args.ref)
    if args.json:
        print(json.dumps(result,ensure_ascii=False,indent=2))
    else:
        print("对照",result["baseline"][:8],"当前",result["head"][:8])
        for title,names in result["missingTypes"].items():print(title," / ".join(names))
        if result['unknownMarkers']: print("请核对参照版本中的功能标记",result['unknownMarkers'])
        print("需说明的缺失路径",len(result["missingPaths"]),"条。已纳入未跟踪源文件。通过仍需逐项验收。")
    raise SystemExit(int(bool(result["missingTypes"] or result["unknownMarkers"] or result["missingPaths"])))
