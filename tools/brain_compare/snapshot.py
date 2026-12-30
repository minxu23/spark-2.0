"""Standalone offline copy. Copy this script to a new isolated run directory first.
Usage: snapshot.py /path/to/v49 /path/to/library
Requires a separately audited public allowlist and verified content hashes.
"""
from pathlib import Path
import sys,os,json,hashlib,stat,collections,re
p=Path(__file__).resolve().parent
if not (p.name.startswith("spark-six-") and p.parent == Path("/private/tmp")):
    raise SystemExit("Use a new isolated temporary directory")
src=Path(sys.argv[2]).resolve(strict=True)
if src == p or src in p.parents or p in src.parents:
    raise ValueError("overlap with temporary directory")
v=Path(sys.argv[1])
ref=json.loads((v.parent/'v44/verified.json').read_text())
authorized=set(json.loads((v/'allowed.json').read_text()))
out=p/'vault'
os.umask(0o077)
out.mkdir(exist_ok=False)
manifest={}; allowed=[]; stats=collections.Counter()
for root,dirs,files in os.walk(src,followlinks=False):
    for fn in sorted(files):
        f=Path(root)/fn
        if f.suffix.lower()!='.md':continue
        if f.is_symlink():stats['symlinks']+=1;continue
        name=str(f.relative_to(src))
        path=out/name
        path.parent.mkdir(parents=True,exist_ok=True)
        with open(os.open(f,os.O_RDONLY|os.O_NOFOLLOW),'rb') as fp:
            a=os.fstat(fp.fileno())
            data=fp.read()
            b=os.fstat(fp.fileno())
        if not (stat.S_ISREG(a.st_mode) and len(data)==a.st_size and a.st_mtime_ns==b.st_mtime_ns):
            raise RuntimeError("source changed during snapshot")
        sha=hashlib.sha256(data).hexdigest()
        path.write_bytes(data)
        os.utime(path,ns=(a.st_atime_ns,a.st_mtime_ns));path.chmod(0o400)
        manifest[name]=sha
        if name not in authorized:stats["notPublicOrAnnotated"]+=1;continue
        if ref.get(name)!=sha:stats['changed']+=1;continue
        if re.search(r'(?i)%%|\[\[|批注|<!--|^#{1,5}\s*(私人|笔记|我的笔记|读后|划线)|(?:api[_ -]?key|password)\s*[:=]|private key|obsidian://',data.decode(),flags=re.M):
            stats['hold']+=1;continue
        allowed.append(name)
for n in manifest:
    if hashlib.sha256((src/n).read_bytes()).hexdigest()!=manifest[n]:
        raise RuntimeError("source changed during snapshot")
raw=json.dumps(manifest,ensure_ascii=False,sort_keys=True)
(p/'manifest.json').write_text(raw)
(p/'allowed.json').write_text(json.dumps(sorted(allowed)))
report=dict(scanned=len(manifest),eligible=len(allowed),hash=hashlib.sha256(raw.encode()).hexdigest(),**stats)
(p/'snapshot.json').write_text(json.dumps(report))
print(report)
