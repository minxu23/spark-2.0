"""Marks on exact words. They belong to one member and are kept apart from the paragraph marks of older clients."""
import re
import unicodedata
from bisect import bisect_right

from . import reading
from .workspace import require, string

LIMIT = 500
QUOTE = 5000
CONTEXT = 32
# Characters one request may search inside its transaction.
SEARCH = 200_000_000
SCHEMA = """
CREATE TABLE IF NOT EXISTS exact_marks(
    member TEXT, kind TEXT, resource TEXT, id TEXT, rev INTEGER NOT NULL, section TEXT NOT NULL,
    paragraph INTEGER NOT NULL, start INTEGER NOT NULL, quote TEXT NOT NULL, before TEXT NOT NULL, after TEXT NOT NULL,
    note TEXT NOT NULL, updated INTEGER NOT NULL, PRIMARY KEY(member,kind,resource,id));
"""


def name(key):
    require(isinstance(key, str) and re.fullmatch(r"[A-Za-z0-9_-]{1,64}", key))
    return key


def _paragraphs(text):
    """Positions count the characters of a paragraph as it is stored, composed, with line ends as LF."""
    return [unicodedata.normalize("NFC", part) for part in reading.paragraphs(reading.normalized(text))]


def save(db, me, item, changes, removed, now):
    """Changes and removals by name. None stands for all marks of this material."""
    key = me, item["kind"], item["id"]
    if removed is None:
        db.execute("DELETE FROM exact_marks WHERE member=? AND kind=? AND resource=?", key)
    else:
        db.executemany("DELETE FROM exact_marks WHERE member=? AND kind=? AND resource=? AND id=?",
                       [(*key, each) for each in removed])
    require(type(changes) is dict and len(changes) <= LIMIT)
    texts = {}
    for each, mark in changes.items():
        name(each)
        require(type(mark) is dict and type(mark.get("note")) is str and len(mark["note"]) <= 2000)
        if set(mark) == {"note"}:
            # A note can be edited although its words are gone from the text.
            require(db.execute("""UPDATE exact_marks SET note=?,updated=?
                                  WHERE member=? AND kind=? AND resource=? AND id=?""",
                               (mark["note"], now, *key, each)).rowcount, 409, "revision_conflict")
            continue
        require(set(mark) == {"section", "paragraph", "start", "end", "quote", "note"})
        section, index, start, end = (mark[field] for field in ("section", "paragraph", "start", "end"))
        require(section in ("body", "summary") and all(type(n) is int for n in (index, start, end)))
        if section not in texts:
            texts[section] = _paragraphs(item[section])
        require(0 <= index < len(texts[section]))
        text, quote = texts[section][index], unicodedata.normalize("NFC", reading.normalized(string(mark, "quote", QUOTE)))
        require(0 <= start < end <= len(text) and text[start:end] == quote and reading.has_text(quote))
        db.execute("INSERT OR REPLACE INTO exact_marks VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)", (
            *key, each, item["rev"], section, index, start, quote,
            text[max(0, start - CONTEXT):start], text[end:end + CONTEXT], mark["note"], now))
    count = db.execute("SELECT count(*) FROM exact_marks WHERE member=? AND kind=? AND resource=?", key).fetchone()[0]
    require(count <= LIMIT, 413, "too_many_marks")


class _Text:
    def __init__(self, text):
        self.parts = _paragraphs(text)
        self.starts, at = [], 1
        for part in self.parts:
            self.starts.append(at)
            at += len(part) + 1
        # The separator keeps a hit inside one paragraph and marks where each one begins and ends.
        self.whole = "\0" + "\0".join(self.parts) + "\0"

    def stands(self, row):
        if row["paragraph"] >= len(self.parts):
            return False
        text, start = self.parts[row["paragraph"]], row["start"]
        end = start + len(row["quote"])
        return (text[start:end] == row["quote"] and text[max(0, start - CONTEXT):start] == row["before"]
                and text[end:end + CONTEXT] == row["after"])

    def places(self, words):
        """The first two places are enough to know whether there is only one."""
        first = self.whole.find(words)
        return [at for at in (first, self.whole.find(words, first + 1) if first >= 0 else -1) if at >= 0]

    def locate(self, row):
        """The only place these words can mean now, or None, and whether the text still holds them."""
        # Short context means that the paragraph began or ended there.
        before, after = (words if len(words) == CONTEXT else edge for words, edge in (
            (row["before"], "\0" + row["before"]), (row["after"], row["after"] + "\0")))
        around = self.places(before + row["quote"] + after)
        found = [around[0] + len(before)] if len(around) == 1 else self.places(row["quote"])
        if len(found) != 1:
            return None, bool(found)
        index = bisect_right(self.starts, found[0]) - 1
        return (index, found[0] - self.starts[index]), True


def load(db, me, item):
    rows = db.execute("SELECT * FROM exact_marks WHERE member=? AND kind=? AND resource=? ORDER BY section,paragraph,start,id",
                      (me, item["kind"], item["id"])).fetchall()
    texts, marks, searched, same = {}, {}, 0, {}
    for row in rows:
        section, state, place, present = row["section"], "current", (row["paragraph"], row["start"]), True
        if row["rev"] not in same:
            same[row["rev"]] = reading.same_text(db, item, row["rev"])
        if not same[row["rev"]]:
            if section not in texts:
                texts[section] = _Text(item[section])
            text = texts[section]
            if not text.stands(row):
                place, present = None, False
                if searched <= SEARCH:
                    searched += len(text.whole)
                    place, present = text.locate(row)
                state = "moved" if place else "changed"
        mark = dict(section=section, state=state, note=row["note"], updatedAt=row["updated"])
        if place:
            mark.update(paragraph=place[0], start=place[1], end=place[1] + len(row["quote"]))
        # What another member took out of an article must not come back through old marks.
        if present or item["owner"] == me:
            mark["quote"] = row["quote"]
        marks[row["id"]] = mark
    return marks
