"""离线迁移已隔离的 Spark 旧库副本。默认仅向 stdout 输出 JSON 预览。

python3 -B tools/migrate_legacy_library.py SOURCE
python3 -B tools/migrate_legacy_library.py SOURCE --copy NEW --expect PREVIEW_SHA256

SOURCE 是 Spark 内容目录或仅包含 Spark、output 和旧状态的外层副本。
复制必须提供预览的 source_sha256。只放行 .manifest.json、.tags.json、.remarks.json 三种隐藏文件。
NEW 保持输入层级，父目录必须存在。验收和历史导入文件位于 NEW/.migration。
失败的临时目录保留供排查。仅支持 macOS / Linux 本地文件系统。
"""
import argparse
from contextlib import contextmanager, ExitStack
import ctypes
import datetime
from collections import Counter
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import posixpath
import re
import secrets
import stat
import sys
import unicodedata
from urllib.parse import unquote

YEARS = {"剪藏", "笔记", "随手记", "论文"}
CATEGORIES = YEARS | {"信息", "信息跟进", "播客", "会议", "报告", "转写"}
HISTORY = {"reading-log.jsonl", "reading-positions.json"}
SIDECARS = {".manifest.json", ".tags.json", ".remarks.json"}
PROTECTED = {"保险箱", "回收站", "废纸篓", "test_valut"}
DIRECTORY = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW


def encode(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, allow_nan=False).encode()


def key(path):
    return unicodedata.normalize("NFC", path).casefold()


def sensitive(name):
    return name.startswith(".") or key(name) in PROTECTED


def hidden(info):
    return bool(getattr(info, "st_flags", 0) & getattr(stat, "UF_HIDDEN", 0))


def absolute(path):
    path = Path(path).absolute()
    if not path.name or any(map(sensitive, path.parts)) or path.is_symlink():
        raise ValueError(f"拒绝上溯或符号链接 {path}")
    # macOS /var and /tmp themselves are system aliases.
    # Reject custom aliases even if they currently resolve outside the source.
    for ancestor in reversed(path.parents):
        if ancestor.is_symlink() and not (
                sys.platform == "darwin" and ancestor in (Path("/var"), Path("/tmp"))
                and ancestor.resolve(strict=True) == Path("/private") / ancestor.name):
            raise ValueError("拒绝符号链接父目录")
    parent = path.parent.resolve(strict=True)
    if any(map(sensitive, parent.parts)) or any(
            hidden(p.stat()) for p in (parent, *parent.parents) if p != Path("/private")):
        raise ValueError("拒绝受保护目录")
    return parent / path.name


def signature(st):
    return (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns)


def scan(root, visit):
    """Pin each directory and file, never follow a link encountered during traversal."""
    result = {}

    def legacy_series(fd, folder):
        # A folder name alone cannot distinguish a legacy show from unrelated data.
        try:
            info = os.stat(".manifest.json", dir_fd=fd, follow_symlinks=False)
        except FileNotFoundError:
            return False
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or hidden(info) or info.st_size > 64 * 1024 * 1024:
            return False
        child = os.open(".manifest.json", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
        with os.fdopen(child, "rb") as stream:
            if signature(os.fstat(child)) != signature(info):
                raise ValueError(f"清单已替换 {folder}")
            manifest = json.load(stream)
        if not isinstance(manifest, dict) or manifest.get("content_type") != "series":
            return False
        entries = manifest.get("entries")
        return isinstance(entries, dict) and any(
            isinstance(entry, dict) and any(isinstance(entry.get(field), str) and entry[field].lower().endswith(".md")
                                           for field in ("relative_path", "note_relative_path"))
            for entry in entries.values())

    def walk(fd, prefix):
        before = os.fstat(fd)
        if hidden(before):
            raise ValueError("拒绝隐藏目录")
        names = sorted(os.listdir(fd))
        allowed = {"Spark", "output"} if "Spark" in names else CATEGORIES | {"output"}
        allowed |= HISTORY | SIDECARS
        result[prefix] = signature(before)
        for name in names:
            path = prefix + name
            # Finder metadata is machine-local. Never read or copy its bytes.
            if name == ".DS_Store":
                entry = os.stat(name, dir_fd=fd, follow_symlinks=False)
                if stat.S_ISREG(entry.st_mode) and entry.st_nlink == 1:
                    continue
                raise ValueError("拒绝伪装为 Finder 元数据的链接或目录")
            legacy = prefix in ("", "Spark/") and name not in allowed
            info = os.stat(name, dir_fd=fd, follow_symlinks=False)
            folder = stat.S_ISDIR(info.st_mode)
            if legacy and ("Spark" in names or not folder):
                raise ValueError(f"请提供隔离副本，根目录含未识别项目 {name}")
            if ("\\" in name or (sensitive(name) or hidden(info))
                    and (folder or name not in SIDECARS)):
                raise ValueError("拒绝隐藏或受保护项目")
            if not folder and (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1):
                raise ValueError(f"不支持链接或特殊文件 {path}")
            flags = DIRECTORY if folder else os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
            child = os.open(name, flags, dir_fd=fd)
            try:
                if signature(os.fstat(child)) != signature(info):
                    raise ValueError(f"源已替换 {path}")
                if legacy and not legacy_series(child, path):
                    raise ValueError(f"请提供隔离副本，根目录含未识别项目 {name}")
                if folder:
                    walk(child, path + "/")
                else:
                    with os.fdopen(child, "rb", closefd=False) as stream:
                        result[path] = (*signature(info), visit(path, stream, info))
                if signature(os.fstat(child)) != signature(info):
                    raise ValueError(f"源已变化 {path}")
            finally:
                os.close(child)
        if signature(os.fstat(fd)) != signature(before):
            raise ValueError(f"目录已变化 {prefix}")

    with open_directory(root) as fd:
        walk(fd, "")
        with open_directory(root) as current:
            if signature(os.fstat(current)) != result[""]:
                raise ValueError("源目录已替换")
    return result


def digest(stream, outputs=()):
    h = hashlib.sha256()
    while chunk := stream.read(1024 * 1024):
        h.update(chunk)
        for out in outputs:
            out.write(chunk)
    return h.hexdigest()


FRONT = re.compile(r"\ufeff?---[ \t]*\r?\n(.*?)^---[ \t]*\r?$", re.M | re.S)


def metadata(text):
    header = FRONT.match(text)
    values = {}
    if header:
        for field, raw in re.findall(r"^([\w-]+):[ \t]*(.*?)\r?$", header[1], re.M):
            if field in values:
                raise ValueError(f"重复字段 {field}")
            raw = raw.rstrip()
            if raw.startswith('"'):
                raw = json.loads(raw)
            elif raw.startswith("'") and raw.endswith("'"):
                raw = raw[1:-1].replace("''", "'")
            values[field] = raw.strip()
    return values


def component(value):
    clean = re.sub(r'[\x00-\x1f/\\:*?"<>|#\[\]]+', "-", value).strip(" .-")
    clean = re.sub(r"[\s.-]+$", "", clean.encode()[:220].decode(errors="ignore"))
    if not clean or sensitive(clean):
        raise ValueError("缺失或不安全的来源或标题")
    return clean


def destination(rel, text):
    parts = rel.split("/")
    category, name = parts[0], parts[-1]
    if category == "笔记" and len(parts) == 3 and re.fullmatch(r"\d{4}", parts[1]):
        return "随手记/" + "/".join(parts[1:])
    if len(parts) != 2 or category not in YEARS | {"信息", "信息跟进"}:
        return rel
    info = category in {"信息", "信息跟进"}
    dated = re.match(r"(\d{8})[_ -]", name)
    fields = metadata(text) if info or not dated else {}
    dates = ("published", "published_at", "date", "created_at", "clipped", "clipped_at")
    raw = dated[1] if dated else next((fields[k] for k in dates if fields.get(k)), "")
    match = re.match(r"(\d{4})-?(\d\d)-?(\d\d)(?!\d)", raw)
    if not match:
        raise ValueError(f"无法确定日期 {rel}")
    day = "".join(match.groups())
    datetime.datetime.strptime(day, "%Y%m%d")
    if info:
        source = component(fields.get("source", ""))
        title = component(fields.get("title", ""))
        return f"信息/{source}/{day}_{title}.md"
    if not dated:
        name = day + "_" + component(fields.get("title") or name[:-3]) + ".md"
    return f"{'随手记' if category == '笔记' else category}/{day[:4]}/{name}"


# Keep Markdown byte-identical, including footnotes, anchors and code examples.
# Conservative over-detection is preferable to silently breaking a relative link.
LINK = re.compile(
    r'\]\(\s*(<[^>\n]+>|(?:[^()\n]|\([^()\n]*\))+)\)'
    r'|\[\[([^\]|\n]+)(?:\|[^\]\n]*)?\]\]'
    r'|^(?:pdf|video_file|audio_file|image|cover|spark_transcript):[ \t]*(.+)$'
    # A reference destination containing spaces needs angle brackets.
    # Exclude standalone transcript cues such as [applause].
    r'|^ {0,3}\[(?!\^)[^\]\n]+\]:[ \t]*(<[^>\n]+>|(?!\[[^\]\n]+\][ \t]*$)\S+)'
    r"""(?:[ \t]+(?:"[^"\n]*"|'[^'\n]*'|\([^()\n]*\)))?[ \t]*$"""
    r'''|(?:src|href)=["']([^"'\n]+)["']''', re.M | re.I)


FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})(.*)$")


def outside_fences(text):
    fence = None
    for line in text.split("\n"):
        match = FENCE.match(line)
        if fence:
            if match and match[1].startswith(fence) and not match[2].strip():
                fence = None
        elif match and (match[1][0] == "~" or "`" not in match[2]):
            fence = match[1]
        else:
            yield line
            continue
        yield ""


def links(text):
    for target, wiki, _ in link_occurrences(text):
        yield target, wiki


def link_occurrences(text):
    visible = "\n".join(outside_fences(text.replace("\r\n", "\n")))
    header = FRONT.match(visible)
    for match in LINK.finditer(visible):
        raw = next(x for x in match.groups() if x).strip()
        if match[4] and re.fullmatch(r"[\w-]+", raw) and re.match(
                r"^ {0,3}\[(?:主持人|嘉宾|Host|Guest|Speaker)(?:[ 0-9一二三]*)\]:", match[0], re.I):
            # Preserve even an extensionless reference if someone actually links to this label.
            label = re.escape(match[0].split("]", 1)[0].lstrip() + "]")
            if not re.search(label + r"(?!:)", text, re.I):
                continue
        if match[0].lower().startswith("spark_transcript:") and raw.startswith('"'):
            raw = json.loads(raw)
        # Inline Markdown titles can also be enclosed in parentheses.
        # Never trim a literal parenthesized suffix inside an angle destination.
        if match[1] and not raw.startswith("<"):
            raw = re.sub(r'\s+\([^()\n]*\)$', "", raw)
        raw = re.sub(r'''\s+["'][^"']*["']$''', "", raw).strip('<>"\' ')
        if re.match(r"^(?:[a-zA-Z][\w+.-]*:|/|#|\?)", raw):
            continue
        target = unquote(re.split(r"[?#]", raw)[0])
        if target:
            is_show = False
            if match[2] and header and match.start() < header.end(1):
                line_start = visible.rfind("\n", 0, match.start()) + 1
                is_show = visible[line_start:match.start()].rstrip(" \t'\"") == "节目:"
            yield target, bool(match[2]), is_show


def unresolved_details(missing, mapping):
    """Explain the original evidence. Never use a basename to retarget a link."""
    names = {key(posixpath.basename(path)) for path in mapping}
    for doc, target, wiki, is_show in missing:
        name = posixpath.basename(target)
        if is_show:
            reason = "show_metadata"
        elif target == "原链接":
            reason = "placeholder"
        elif key(name) in names or (wiki and key(name + ".md") in names):
            reason = "same_name_elsewhere"
        elif name.lower().endswith((".jpg", ".jpeg", ".png", ".webp", ".gif", ".avif", ".heic")):
            reason = "source_image_absent"
        elif name.lower().endswith(".md"):
            reason = "source_document_absent"
        else:
            reason = "needs_review"
        yield dict(document=doc, target=target, reason=reason)


def protect_links(mapping, references, prefix):
    index = {key(p): p for p in mapping}
    outputs = {key(v): k for k, v in mapping.items()}
    missing, mirrors = [], {}
    checked = 0

    def candidates(path, target, wiki):
        rel = posixpath.normpath(posixpath.join(posixpath.dirname(path), target))
        for base in dict.fromkeys((rel, target, prefix + target)):
            yield base
            if wiki:
                yield base + ".md"

    for doc, targets in references.items():
        for target, wiki, is_show in targets:
            old = next((index[key(x)] for x in candidates(doc, target, wiki) if key(x) in index), None)
            after = list(candidates(mapping[doc], target, wiki))
            hit = next((outputs[key(x)] for x in after if key(x) in outputs), None)
            if not old:
                if hit:
                    raise ValueError(f"原有缺失链接会误指 {doc}")
                missing.append((doc, target, wiki, is_show))
                continue
            checked += 1
            if hit == old:
                continue
            alias = after[0]
            if (hit or "attachments" not in PurePosixPath(old).parts or
                    old.lower().endswith(".md") or alias.startswith(("../", "/")) or
                    ".." in PurePosixPath(target).parts or "\\" in alias):
                raise ValueError(f"无法原样保护链接 {doc} → {old}")
            mirrors[alias] = old
            outputs[key(alias)] = old
    if mirrors:
        # A later attachment mirror must not shadow an earlier link.
        for doc, targets in references.items():
            for target, wiki, is_show in targets:
                old = next((index[key(x)] for x in candidates(doc, target, wiki) if key(x) in index), None)
                hit = next((outputs[key(x)] for x in candidates(mapping[doc], target, wiki) if key(x) in outputs), None)
                if hit != old:
                    raise ValueError(f"附件副本导致引用歧义 {doc}")
    return checked, missing, mirrors


def history_copy(name, data, aliases, unresolved):
    def update(record):
        old = record.get("path")
        if old:
            if old in aliases:
                record["path"] = aliases[old]
            else:
                unresolved.append(old)
    if name.endswith(".jsonl"):
        rows = [json.loads(row) for row in data.splitlines() if row.strip()]
        for row in rows:
            update(row)
        return b"".join(encode(row) + b"\n" for row in rows)
    obj = json.loads(data)
    for doc in obj["docs"]:
        update(doc)
    return encode(obj)


def plan(root):
    documents, histories, hashes, manifests = {}, {}, {}, {}

    def inspect(path, stream, info):
        if path.lower().endswith(".md") or Path(path).name in HISTORY | {".manifest.json"}:
            if info.st_size > 64 * 1024 * 1024:
                raise ValueError(f"文稿或历史过大 {path}")
            data = stream.read()
            if path.lower().endswith(".md"):
                documents[path] = data.decode("utf-8")
            elif Path(path).name == ".manifest.json":
                manifests[path] = json.loads(data)
            else:
                histories[path] = data
            hashes[path] = hashlib.sha256(data).hexdigest()
        else:
            hashes[path] = digest(stream)
        return hashes[path]

    snapshot = scan(root, inspect)
    prefix = "Spark/" if "Spark/" in snapshot else ""

    # Keep the manifest and all its targets at their original paths.
    indexed = {key(p): p for p in hashes}
    if len(indexed) != len(hashes):
        raise ValueError("源路径存在大小写或 Unicode 歧义")
    protected, missing_refs = set(), []
    for name, manifest in manifests.items():
        parent = posixpath.dirname(name)
        for entry_id, entry in manifest.get("entries", {}).items():
            for field in ("relative_path", "note_relative_path", "speech_relative_path", "speech_en_relative_path"):
                raw = entry.get(field)
                if not raw:
                    continue
                if (not isinstance(raw, str) or "\\" in raw or "\0" in raw
                        or any(not part or sensitive(part) for part in raw.split("/"))):
                    raise ValueError(f"清单路径越界 {name}")
                ref = posixpath.join(parent, raw)
                found = indexed.get(key(ref))
                if found:
                    protected.add(found)
                else:
                    missing_refs.append(dict(manifest=name, entry=entry_id, field=field, path=ref))
    roots = {path[len(prefix):].split("/")[0] for path in snapshot
             if path.startswith(prefix) and path != prefix and path.endswith("/")}
    legacy_roots = roots - CATEGORIES - {"output"}
    for folder in legacy_roots:
        if not any(p.startswith(prefix + folder + "/") and p in documents for p in protected):
            raise ValueError(f"旧节目没有可核对的清单稿件 {folder}")
    if not any(p.removeprefix(prefix).split("/")[0] in CATEGORIES | legacy_roots
               for p in documents if p.startswith(prefix)):
        raise ValueError("未识别到 Spark 资料")
    mapping = {p: p for p in hashes}
    for path, text in documents.items():
        if path.startswith(prefix) and path not in protected:
            mapping[path] = prefix + destination(path[len(prefix):], text)
    checked, missing, mirrors = protect_links(mapping, {p: list(link_occurrences(t)) for p, t in documents.items()}, prefix)
    aliases, ambiguous = {}, set()
    for old, new in mapping.items():
        if not old.startswith(prefix):
            continue
        rel = old[len(prefix):]
        names = [rel]
        if rel.startswith("信息/"):
            names.append("信息跟进/" + rel[3:])
        if rel.startswith(("播客/", "会议/")):
            names.append(rel[3:])
        for name in names:
            for alias in (name, "Spark/" + name):
                if aliases.setdefault(alias, new) != new:
                    ambiguous.add(alias)
    for name in ambiguous:
        del aliases[name]
    unresolved = []
    extra = {".migration/history/" + p: history_copy(p, data, aliases, unresolved)
             for p, data in histories.items()}
    files, dirs = set(), {}
    for path in [*mapping.values(), *mirrors, *extra, ".migration/report.json"]:
        if key(path) in files or key(path) in dirs:
            raise ValueError(f"目标冲突 {path}")
        files.add(key(path))
        for parent in PurePosixPath(path).parents:
            name = str(parent)
            if key(name) in files or dirs.setdefault(key(name), name) != name:
                raise ValueError(f"目录冲突 {name}")
    for ref in missing_refs:
        if key(ref["path"]) in files:
            raise ValueError(f"原有缺失清单引用会误指 {ref['manifest']}")
    details = list(unresolved_details(missing, mapping))
    report = dict(manifest_redirects={}, missing_manifest_refs=missing_refs,
                  protected_drafts=sorted(protected.intersection(documents)),
                  version=1, status="preview", source_sha256=hashlib.sha256(encode(snapshot)).hexdigest(),
                  sha256=hashes, paths=mapping, history_paths=aliases, ambiguous=sorted(ambiguous),
                  unresolved_history=unresolved, history_exports=list(extra), mirrors=mirrors,
                  markdown=len(documents), manifests=sum(Path(p).name == ".manifest.json" for p in hashes),
                  moved=sum(k != v for k, v in mapping.items()), links_checked=checked,
                  unresolved_links=[[doc, target] for doc, target, _, _ in missing], files=len(hashes),
                  unresolved_link_counts=dict(Counter(d["reason"] for d in details)),
                  unresolved_link_details=details)
    return snapshot, report, extra


@contextmanager
def open_directory(path):
    """Walk an already canonical absolute path without following replacement links."""
    fd = os.open("/", DIRECTORY)
    try:
        for part in path.parts[1:]:
            child = os.open(part, DIRECTORY, dir_fd=fd)
            os.close(fd)
            fd = child
        yield fd
    finally:
        os.close(fd)


def check_identity(fd, name, expected):
    current = os.stat(name, dir_fd=fd, follow_symlinks=False)
    if not os.path.samestat(current, expected):
        raise ValueError(f"副本路径被替换 {name}")


class Stage:
    """All writes use exclusive leaf creation under verified directory handles."""

    def __init__(self, parent, dest):
        self.parent = parent
        self.dest = dest
        self.name = ".spark-migration-" + secrets.token_hex(12)
        self.dirs = {}
        self.files = {}
        self.children = {"": set()}

    def __enter__(self):
        os.mkdir(self.name, 0o700, dir_fd=self.parent)
        info = os.stat(self.name, dir_fd=self.parent, follow_symlinks=False)
        self.fd = os.open(self.name, DIRECTORY, dir_fd=self.parent)
        if not os.path.samestat(info, os.fstat(self.fd)):
            os.close(self.fd)
            raise ValueError("暂存目录被替换")
        self.dirs[""] = info
        return self

    def __exit__(self, *exc):
        os.close(self.fd)

    @contextmanager
    def directory(self, path):
        fd = os.dup(self.fd)
        prefix = ""
        try:
            check_identity(self.parent, self.name, self.dirs[""])
            for part in path.split("/") if path else ():
                if part in ("", ".", ".."):
                    raise ValueError("无效输出目录")
                rel = posixpath.join(prefix, part)
                if rel not in self.dirs:
                    os.mkdir(part, 0o700, dir_fd=fd)
                    self.dirs[rel] = os.stat(part, dir_fd=fd, follow_symlinks=False)
                    self.children[prefix].add(part)
                    self.children[rel] = set()
                child = os.open(part, DIRECTORY, dir_fd=fd)
                os.close(fd)
                fd = child
                if not os.path.samestat(os.fstat(fd), self.dirs[rel]):
                    raise ValueError(f"副本目录已替换 {rel}")
                prefix = rel
            yield fd
        finally:
            os.close(fd)

    @contextmanager
    def create(self, name):
        folder, leaf = posixpath.split(name)
        if name.startswith("/") or leaf in ("", ".", ".."):
            raise ValueError("无效输出路径")
        with self.directory(folder) as fd:
            flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
            with os.fdopen(os.open(leaf, flags, 0o600, dir_fd=fd), "wb") as out:
                yield out
                out.flush()
                info = os.fstat(out.fileno())
                if info.st_nlink != 1:
                    raise ValueError(f"副本文件存在额外链接 {name}")
                check_identity(fd, leaf, info)
                self.files[name] = signature(info)
                self.children[folder].add(leaf)

    def verify(self, checksums):
        if self.files.keys() != checksums.keys():
            raise ValueError("副本清单不一致")
        for folder, names in self.children.items():
            with self.directory(folder) as fd:
                if set(os.listdir(fd)) != names:
                    raise ValueError(f"副本目录内容已变化 {folder}")
                for leaf in names:
                    name = posixpath.join(folder, leaf)
                    if name in self.dirs:
                        check_identity(fd, leaf, self.dirs[name])
                        continue
                    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
                    with os.fdopen(os.open(leaf, flags, dir_fd=fd), "rb") as saved:
                        info = os.fstat(saved.fileno())
                        if (info.st_nlink != 1 or signature(info) != self.files[name]
                                or digest(saved) != checksums[name]
                                or signature(os.fstat(saved.fileno())) != self.files[name]):
                            raise ValueError(f"副本校验失败 {name}")
                        check_identity(fd, leaf, info)
                self.dirs[folder] = os.fstat(fd)
        self.recheck()

    def recheck(self):
        with open_directory(self.dest.parent) as parent:
            if not os.path.samestat(os.fstat(parent), os.fstat(self.parent)):
                raise ValueError("目标父目录已替换")
        for folder, before in self.dirs.items():
            with self.directory(folder) as fd:
                if signature(os.fstat(fd)) != signature(before):
                    raise ValueError(f"验收后目录已变化 {folder}")
                for leaf in self.children[folder]:
                    name = posixpath.join(folder, leaf)
                    if name in self.files:
                        info = os.stat(leaf, dir_fd=fd, follow_symlinks=False)
                        if signature(info) != self.files[name] or info.st_nlink != 1:
                            raise ValueError(f"验收后文件已变化 {name}")
        check_identity(self.parent, self.name, self.dirs[""])


def publish(parent_fd, stage, final):
    """Atomic no-replace even if another process just created an empty directory."""
    libc = ctypes.CDLL(None, use_errno=True)
    if sys.platform == "darwin":
        rename, exclusive = libc.renameatx_np, 4  # RENAME_EXCL
    elif sys.platform == "linux":
        rename, exclusive = libc.renameat2, 1  # RENAME_NOREPLACE
    else:
        raise ValueError("系统不支持独占发布")
    stage.recheck()
    if rename(parent_fd, os.fsencode(stage.name), parent_fd, os.fsencode(final), exclusive):
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code), final)


def generate(root, stage, snapshot, report, extra):
    from collections import defaultdict

    targets = defaultdict(list)
    expected = {}
    for old, new in report["paths"].items():
        targets[old].append(new)
    for new, old in report["mirrors"].items():
        targets[old].append(new)

    def copy(path, stream, info):
        if path not in targets:
            raise ValueError(f"源新增文件 {path}")
        with ExitStack() as stack:
            outputs = [stack.enter_context(stage.create(n)) for n in targets[path]]
            actual = digest(stream, outputs)
            for output in outputs:
                output.flush()
                os.utime(output.fileno(), ns=(info.st_atime_ns, info.st_mtime_ns))
        if actual != report["sha256"][path]:
            raise ValueError(f"源校验失败 {path}")
        for name in targets[path]:
            expected[name] = actual
        return actual

    if scan(root, copy) != snapshot:
        raise ValueError("复制时源已变化")
    for name, data in extra.items():
        with stage.create(name) as out:
            out.write(data)
        expected[name] = hashlib.sha256(data).hexdigest()
    if scan(root, lambda path, stream, info: digest(stream)) != snapshot:
        raise ValueError("验收时源已变化")
    stage.verify(expected)
    return expected


def finish_publication(stage, expected, report):
    # Rename can move a substituted entry. Never roll back an untrusted path.
    stage.name = stage.dest.name
    check_identity(stage.parent, stage.name, os.fstat(stage.fd))
    stage.verify(expected)
    report = dict(report, status="verified", verified_files=len(expected))
    data = encode(report) + b"\n"
    with stage.create(".migration/report.json") as out:
        out.write(data)
    expected[".migration/report.json"] = hashlib.sha256(data).hexdigest()
    stage.verify(expected)
    return report


def migrate(source, copy=None, expect=None):
    if copy is not None and (not isinstance(expect, str) or not re.fullmatch("[0-9a-f]{64}", expect)):
        raise ValueError("--copy 必须提供 --expect，使用预览的 source_sha256")
    root = absolute(source)
    if copy is not None:
        dest = absolute(copy)
        parent_info = dest.parent.stat()
        if dest == root or root in dest.parents or os.path.lexists(dest):
            raise ValueError("目标必须是源目录外的全新目录")
        # Also reject alternate spellings on a case-insensitive volume.
        if any(os.path.samefile(p, root) for p in dest.parents):
            raise ValueError("目标位于源内")
    snapshot, report, extra = plan(root)
    if expect is not None and report["source_sha256"] != expect:
        raise ValueError("源与预览不一致")
    if copy is None:
        return report

    with open_directory(dest.parent) as parent:
        if not os.path.samestat(parent_info, os.fstat(parent)):
            raise ValueError("目标父目录已变化")
        with Stage(parent, dest) as stage:
            expected = generate(root, stage, snapshot, report, extra)
            publish(parent, stage, dest.name)
            return finish_publication(stage, expected, report)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("source", type=Path)
    parser.add_argument("--copy", type=Path, metavar="NEW")
    parser.add_argument("--expect", metavar="PREVIEW_SHA256")
    args = parser.parse_args()
    if args.copy is not None and not args.expect:
        parser.error("--copy 必须提供 --expect，使用预览的 source_sha256")
    try:
        report = migrate(args.source, args.copy, args.expect)
    except (OSError, ValueError, KeyError, TypeError, AttributeError, OverflowError) as exc:
        print(json.dumps({"status": "blocked", "error": str(exc)}, ensure_ascii=False), file=sys.stderr)
        return 1
    sys.stdout.buffer.write(encode(report) + b"\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
