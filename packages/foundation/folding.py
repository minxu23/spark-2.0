"""Short videos and recurring columns, which the lists gather into one line each. No model runs here.

A short video is a YouTube Short, or a video of three minutes at most, that a podcast subscription brought.
A column is what one news subscription publishes again and again under the same opening words: numbered,
dated or with almost the same title. Nothing is stored about the materials. What the member decides is kept
in the personal preferences, so every device reads it the same way.
"""
import functools
import json
import re
import unicodedata

SHORT_SECONDS = 180
# A column needs so many members, and may not be most of what its source publishes.
MIN_MEMBERS, MAJORITY = 3, 0.6
WORDS_MAX, CJK_MIN, CJK_MAX = 5, 2, 12
SHARE = 2 / 3
RULES, ITEMS = 200, 2000

_CJK = "\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff"
_TOKEN = re.compile(rf"[{_CJK}]|[^\s{_CJK}]+")
_CHINESE = re.compile(rf"[{_CJK}]")
_LEAD = re.compile(r"^[\s\"'“”‘’「」『』《》〈〉【】\[\(（]+")
_TRAIL = " \t:：|｜·,，;；\"”’」』》-–—"
_EDGE = "\"'“”‘’「」『』《》〈〉【】[]()（）:：,，.。!！?？;；|｜·-–—"
_MONTH = r"(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.?"
_DATE = re.compile(rf"\b\d{{1,2}}\s+{_MONTH}\s+\d{{4}}\b|\b{_MONTH}\s+\d{{1,2}},?\s+\d{{4}}\b|"
                   r"\b\d{4}[-/.]\d{1,2}[-/.]\d{1,2}\b|\d{4}\s*年\s*\d{1,2}\s*月(?:\s*\d{1,2}\s*日)?|\d{1,2}\s*月\s*\d{1,2}\s*日", re.I)
_NUMBER = re.compile(r"^(?:(?:#|no\.?|nr\.?|vol\.?|ep\.?|issue|part|week|day)\s*)?v?\d+(?:[.\-]\d+)*[a-z0-9]*\b|"
                     r"^第\s*[\d一二三四五六七八九十百千]+\s*[期篇集回章讲周]", re.I)
_STOP = frozenset("""the a an how why what when where who which whose i i'm my me we we're our you your it it's its this that these those
is are was were be do does did can could should would will may might must introducing announcing announcement new on in at of for to from
with by and or but not about into over after before there here so if as all some any more most just now today one two three let let's""".split())
_STOP_CJK = ("如何", "为什么", "为何", "什么", "怎么", "怎样", "我们", "我的", "你的", "一个", "一些", "关于", "这个", "这些",
             "那个", "今天", "昨天", "明天", "如果", "可以", "是否", "哪些")
# A company or product by itself names a subject, not a column.
_PRODUCTS = frozenset("""redis gemini anthropic openai claude chatgpt gpt google apple microsoft meta nvidia deepmind amazon aws azure llama
mistral deepseek qwen grok xai tesla android ios iphone ipad mac macos linux windows python rust go zig swift javascript typescript node
react kubernetes docker github gitlab postgres postgresql sqlite mysql ghostty""".split())
# With one of these a numbered title is an issue even under a product's name, as in "Ghostty Devlog 001".
_SERIES = ("devlog", "weekly", "daily", "monthly", "roundup", "newsletter", "digest", "changelog", "issue", "episode",
           "周报", "日报", "周刊", "月报", "月刊")


def fold_text(text):
    return unicodedata.normalize("NFKC", text or "").casefold()


def _signals(prefix, titles):
    rests = [title[len(prefix):].lstrip(_TRAIL) for title in titles]
    needed, found = len(titles) * SHARE, set()
    if sum(bool(_NUMBER.match(rest)) for rest in rests) >= needed:
        found.add("numbered")
    if sum(bool(_DATE.search(rest)) for rest in rests) >= needed:
        found.add("dated")
    same = {}
    for rest in map(fold_text, rests):
        same[rest] = same.get(rest, 0) + 1
    if max(same.values()) >= max(2, needed):
        found.add("same")
    return found


@functools.lru_cache(maxsize=2048)
def columns(titles):
    """The columns among the titles of one source, as (opening words, positions of the members), longest first."""
    groups = {}
    cleaned = [_LEAD.sub("", unicodedata.normalize("NFKC", title)).strip() for title in titles]
    for at, title in enumerate(cleaned):
        words, seen = list(_TOKEN.finditer(title)), set()
        if not words or words[0].group().strip(_EDGE).casefold() in _STOP:
            continue
        for count in range(1, len(words)):
            last = words[count - 1]
            prefix = title[:last.end()]
            chinese = len(_CHINESE.findall(prefix))
            if chinese:
                length = len(re.sub(r"\s", "", prefix))
                if length > CJK_MAX:
                    break
                if length < CJK_MIN or prefix.startswith(_STOP_CJK):
                    continue
            elif count > WORDS_MAX:
                break
            key = prefix.rstrip(_TRAIL).casefold()
            if not last.group().strip(_EDGE) or not key or key in seen:
                continue
            seen.add(key)
            groups.setdefault(key, (prefix.rstrip(_TRAIL), count, bool(chinese), []))[3].append(at)
    # Of several openings that hold the same members, the longest says the most.
    longest = {}
    for key, group in groups.items():
        members = tuple(group[3])
        if len(members) >= MIN_MEMBERS and (members not in longest or len(key) > len(longest[members][0])):
            longest[members] = (key, group)
    found = []
    for members, (key, (prefix, count, chinese, _)) in longest.items():
        signals = _signals(prefix, [cleaned[at] for at in members])
        first = _TOKEN.search(prefix).group().strip(_EDGE).casefold()
        if first in _PRODUCTS and "dated" not in signals and not any(word in key for word in _SERIES):
            signals.discard("numbered")   # "Gemini 2.5" is a version, not an issue of a column.
        if not signals or not chinese and count == 1 and (first in _PRODUCTS or signals == {"same"}):
            continue
        # "周报第 12 期" is the column 周报.
        prefix = prefix.removesuffix("第").rstrip(_TRAIL) or prefix
        found.append((key, prefix, members, frozenset(signals)))
    # A longer opening inside a shorter column adds nothing.
    found = [one for one in found if not any(other is not one and one[0].startswith(other[0]) and set(one[2]) <= set(other[2])
                                             and one[3] <= other[3] for other in found)]
    found.sort(key=lambda one: (-len(one[0]), one[0]))
    return tuple((prefix, members) for _, prefix, members, _ in found)


def _check_entry(entry, names):
    if type(entry) is not dict or set(entry) != set(names):
        return False
    return all(isinstance(entry[name], str) and len(entry[name]) <= 200 for name in names) and bool(entry["title"].strip())


def valid(value):
    """Whether this may be stored as the member's `folding` preference."""
    if type(value) is not dict or not set(value) <= {"series", "off", "together", "items"}:
        return False
    series, off = value.get("series", []), value.get("off", [])
    together, items = value.get("together", []), value.get("items", {})
    return (type(series) is list and len(series) <= RULES and all(_check_entry(e, ("source", "title", "name")) for e in series)
            and type(off) is list and len(off) <= RULES and all(_check_entry(e, ("source", "title")) for e in off)
            and type(together) is list and len(together) <= RULES and all(isinstance(e, str) and len(e) <= 200 for e in together)
            and type(items) is dict and len(items) <= ITEMS
            and all(0 < len(key) <= 140 and kind in ("short", "plain") for key, kind in items.items()))


def chosen(db, member):
    row = db.execute("SELECT fields FROM personal_state WHERE member=? AND kind='preferences' AND resource=''", (member,)).fetchone()
    value = json.loads(row["fields"]).get("folding", {}) if row else {}
    return value if valid(value) else {}


def _same_column(entry, source, title):
    """Whether a rule of the member speaks about this column."""
    mine, theirs = fold_text(entry["title"]).rstrip(_TRAIL), fold_text(title).rstrip(_TRAIL)
    return entry["source"] in ("", source) and (mine in theirs or theirs in mine)


def marks(rows, shorts, value):
    """Which of the member's materials the lists gather: {(kind, id): fold}. `rows` are all of them,
    `shorts` the keys of the videos that are short."""
    result, sources = {}, {}
    overrides, together = value.get("items", {}), set(value.get("together", []))
    for row in rows:
        key = (row["kind"], row["id"])
        own = overrides.get(row["kind"] + ":" + row["id"])
        if own == "plain":
            continue
        short = own == "short" or (key in shorts and row["category"] == "播客" and bool(row["source"]))
        if short and (own == "short" or not together & {"*", row["source"]}):
            result[key] = {"kind": "short"}
        elif row["source"]:
            sources.setdefault(row["source"], []).append(row)
    rules, off = value.get("series", []), value.get("off", [])

    def put(row, source, title, name, own):
        result.setdefault((row["kind"], row["id"]), dict(kind="series", source=source, title=title, name=name, own=own))
    for source, members in sources.items():
        # What the member named comes first, the earlier rule winning.
        for rule in rules:
            if rule["source"] in ("", source):
                words = fold_text(rule["title"])
                for row in members:
                    if words in fold_text(row["title"]):
                        put(row, rule["source"], rule["title"], rule["name"] or rule["title"], True)
        # Only news has columns that are found without being named. A show keeps its episodes.
        news = [row for row in members if row["category"] == "信息"]
        for prefix, positions in columns(tuple(row["title"] for row in news)) if len(news) >= MIN_MEMBERS else ():
            if len(positions) >= len(members) * MAJORITY or any(_same_column(entry, source, prefix) for entry in off):
                continue
            free = [news[at] for at in positions if (news[at]["kind"], news[at]["id"]) not in result]
            if len(free) >= MIN_MEMBERS:
                for row in free:
                    put(row, source, prefix, prefix, False)
    return result
