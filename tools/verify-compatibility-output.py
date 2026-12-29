"""Read only an isolated Mac acceptance library and 1.0 outputs. No network."""
import argparse
import hashlib
import json
import re
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
for name in ("library", "legacy", "baseline"):
    parser.add_argument("--" + name, required=True, type=Path)
args = parser.parse_args()
root = args.library
if (root.resolve() != root or root.name != "Spark"
        or not re.fullmatch(r"/private/tmp/spark-check76-[a-zA-Z0-9]+", str(root.parent))):
    parser.error("Expected the disposable acceptance copy")
for folder in (root, args.legacy, args.baseline):
    if not folder.is_dir() or folder.is_symlink() or any(p.is_symlink() for p in folder.rglob("*")):
        parser.error("Missing folder or unexpected symlink")

errors = []
def check(condition, label):
    print("OK" if condition else "FAIL", label)
    if not condition:
        errors.append(label)

def digest(path):
    return hashlib.sha256(path.read_bytes()).digest()

def body(text):
    return text.partition("\n# ")[2].partition("\n")[2].strip()

def local(folder, name):
    target = (folder / name).resolve()
    if not target.is_relative_to(folder.resolve()) or not target.is_file():
        raise ValueError("Invalid local attachment")
    return target

def pictures(folder, text):
    return [digest(local(folder, f)) for f in re.findall(r'!\[.*?\]\(<?([^>\)]+)>?\)', text)]

def prose(text):
    return re.sub(r"\s+", "", "".join(line.strip() for line in text.splitlines()
                                     if not line.strip().startswith("![")).replace("**", ""))

before = [p for p in args.baseline.rglob("*") if p.is_file()]
targets = [root / p.relative_to(args.baseline) for p in before]
check(bool(before) and all(q.is_file() and digest(p) == digest(q) for p,q in zip(before,targets)),
      f"baseline unchanged ({len(before)} files)")
docs = {p:p.read_text(encoding="utf-8-sig") for p in root.rglob("*.md") if p not in targets}
check(not any("example.org/spark-missing-76" in text for text in docs.values()),"no 404 document")
for kind in ("wx","X"):
    old = args.legacy / kind
    ref = json.loads((old / "article.json").read_text())
    matches = [p for p,text in docs.items() if ref["url"] in text.split("\n---\n",1)[0]]
    check(len(matches) == 1, f"{kind} count {len(matches)}")
    for p in matches:
        new = docs[p]
        check(p.parent == root/"剪藏"/ref["published"][:4] and
              p.stem == ref["published"].replace("-","")+"_"+ref["title"],kind+" date, filename and location")
        check(all(k+": "+json.dumps(ref[k],ensure_ascii=False) in new.splitlines() for k in ("title","source","url")),
              kind+" title, source and URL")
        check(bool(prose(body(new))) and prose(body(new)) == prose(ref["markdown"]),kind+" prose")
        if kind == "wx":
            pics = pictures(p.parent, body(new))
            check(len(pics)==27 and pics==pictures(old,ref["markdown"]),"27 ordered local image hashes")
            check(len(re.findall(r'(?m)^\*\*\d\d\.\*\*$',body(new)))==13,"13 numbered sections")

papers = [p for p,text in docs.items() if 'url: "https://arxiv.org/pdf/1706.03762"' in text]
check(len(papers)==1,"one arXiv paper")
for p in papers:
    text = docs[p]
    title = "Attention Is All You Need"
    check(title in p.stem and f'title: "{title}"' in text.splitlines() and p.parent.parent==root/"论文","paper heading and filename")
    pdf = local(p.parent, next(line[5:] for line in text.splitlines() if line.startswith("pdf: "))).read_bytes()
    check(pdf.startswith(b"%PDF-") and b"%%EOF" in pdf[-1024:] and "Transformer" in body(text),"PDF and text")
raise SystemExit(int(bool(errors)))
