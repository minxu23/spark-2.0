"""The recordings that a web page of a meeting lists, and the track of each. Scripts of the page are never run."""
from html.parser import HTMLParser
import re

# A link in the text of a page. Playlists and channels are no talks.
_VIDEO = re.compile(r"https?://(?:(?:www\.|m\.)?youtube(?:-nocookie)?\.com/(?:watch\?(?:[^#]*&)?v=|(?:live|embed|shorts)/)|youtu\.be/)([\w-]{11})(?![\w-])", re.A)
_EMPTY = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"}
_SKIPPED = {"script", "style", "noscript", "template", "svg", "nav", "footer"}
_HEADINGS = ("h2", "h3", "h4")
# Words that only say that there is a recording.
_BUTTON = re.compile(r"[\[(（【]?\s*(?:watch(?: (?:the )?(?:video|recording|replay|now))?|video|recording|replay|youtube|link|play|录像|视频|回放|观看)\s*[\])）】]?", re.I)
# What pages write behind the name of a track: how it is sorted.
_ORDER = re.compile(r"\s*\([^()]*\border\)\s*$", re.I)
_DEEP = 400


class _Node:
    __slots__ = ("name", "classes", "parent", "parts", "video", "place")

    def __init__(self, name, classes, parent, video="", place=0):
        self.name, self.classes, self.parent, self.video, self.place = name, classes, parent, video, place
        self.parts = []  # Texts and elements, in the order of the page.

    def inside(self):
        """Every element within, in the order of the page."""
        waiting = [part for part in reversed(self.parts) if isinstance(part, _Node)]
        while waiting:
            node = waiting.pop()
            yield node
            waiting.extend(part for part in reversed(node.parts) if isinstance(part, _Node))

    def first(self, name):
        return next((node for node in self.inside() if name in node.classes), None)

    def above(self, *names):
        node = self.parent
        while node and not (node.name in names or node.classes & set(names)):
            node = node.parent
        return node

    def text(self, limit=600):
        """Without the words of links to recordings."""
        found, waiting, size = [], list(reversed(self.parts)), 0
        while waiting and size < limit * 2:
            part = waiting.pop()
            if isinstance(part, str):
                found.append(part)
                size += len(part)
            elif not (part.video and _BUTTON.fullmatch(part.text().strip())):
                waiting.extend(reversed(part.parts))
                if part.name == "br":
                    found.append(" ")
        return " ".join("".join(found).split())[:limit]


class _Page(HTMLParser):
    def __init__(self):
        super().__init__()
        self.root = self.node = _Node("", set(), None)
        self.depth, self.hidden, self.count = 0, [], 0

    def handle_starttag(self, tag, attrs):
        if tag in _SKIPPED:
            self.hidden.append(tag)
        if self.hidden:
            return
        fields = dict(attrs)
        self.count += 1
        address = fields.get({"a": "href", "iframe": "src"}.get(tag, "")) or ""
        found = _VIDEO.match(address.strip()) if address else None
        node = _Node(tag, set((fields.get("class") or "").split()), self.node, found[1] if found else "", self.count)
        if tag == "iframe" and fields.get("title"):
            node.parts.append(fields["title"])
        self.node.parts.append(node)
        # Deep nesting only comes from tags that are never closed.
        if tag not in _EMPTY and self.depth < _DEEP:
            self.node, self.depth = node, self.depth + 1

    def handle_startendtag(self, tag, attrs):
        if tag in _SKIPPED:
            return
        self.handle_starttag(tag, attrs)
        if tag not in _EMPTY:
            self.handle_endtag(tag)

    def handle_endtag(self, tag):
        if self.hidden:
            if tag == self.hidden[-1]:
                self.hidden.pop()
            return
        node, steps = self.node, 1
        while node.parent and node.name != tag:
            node, steps = node.parent, steps + 1
        if node.parent:
            self.node, self.depth = node.parent, self.depth - steps

    def handle_data(self, data):
        if not self.hidden:
            self.node.parts.append(data)


def _named(link, lines):
    """The words of the link itself, or of the line that it ends. `lines` keeps what was found for the others of the page."""
    own = link.text()
    if own and not _BUTTON.fullmatch(own):
        return own
    if link.parent not in lines:
        # A line that holds more than this one says nothing about any of them.
        others = sum(1 for node in link.parent.inside() if node.video or node.name in _HEADINGS)
        lines[link.parent] = "" if others > 1 else link.parent.text()
    return "" if _BUTTON.fullmatch(lines[link.parent]) else lines[link.parent]


def _tabs(root):
    """Pages of agendas with one tab for each stage and day, whose parts follow in the same order."""
    names = [node.text() for node in root.inside() if "agenda-tab" in node.classes]
    parts = [node for node in root.inside() if "resource-container" in node.classes]
    if not names or len(names) != len(parts):
        return []
    talks, lines, words = [], {}, {}

    def named(node, kind):
        if (node, kind) not in words:
            found = node and node.first(kind)
            words[node, kind] = found.text() if found else ""
        return words[node, kind]
    for name, part in zip(names, parts):
        session = ""
        for node in part.inside():
            if "session-title" in node.classes:
                session = node.text()
            if not node.video:
                continue
            event, speaker = node.above("event"), node.above("speaker")
            title = _named(node, lines) if node.parent is not event and node.parent is not speaker else ""
            if not title:
                title = " · ".join(text for text in (named(event, "event-title") or session, named(speaker, "speaker-name")) if text)
            talks.append(dict(video=node.video, title=title or session, track=name))
    return talks


def _track(heading):
    return _ORDER.sub("", heading.text(200)).strip()


def _headed(root):
    """Any other page: tables or lists below headings."""
    nodes = list(root.inside())
    links = [node for node in nodes if node.video]
    rows = {link: link.above("tr") for link in links}
    if any(rows.values()):
        # What stands beside the tables advertises the meeting.
        links = [link for link in links if rows[link]]
    headings = {level: [node for node in nodes if node.name == level] for level in _HEADINGS}

    def before(level):
        """The last heading of that level in front of each link, unless a higher one ended its part."""
        result, waiting, last = {}, sorted([node for name in _HEADINGS[:_HEADINGS.index(level) + 1] for node in headings[name]] + links,
                                         key=lambda node: node.place), None
        for node in waiting:
            if node.name == level:
                last = node
            elif node.name in _HEADINGS:
                last = None
            else:
                result[node] = last
        return result
    tracks, nearest = {}, {}
    levels = [before(level) for level in _HEADINGS]
    for found in levels:
        nearest.update({link: heading for link, heading in found.items() if heading})
    for found in levels:
        named = [heading for heading in found.values() if heading]
        # Headings that hold one recording each are the titles of talks.
        if len(set(named)) > 1 and len(named) >= 2 * len(set(named)):
            tracks = found
            break
    talks, lines, cells = [], {}, {None: ""}
    for link in links:
        row = rows[link]
        if row not in cells:
            cell = next((node for node in row.inside() if node.name in ("td", "th")), None)
            cells[row] = cell.text() if cell else ""
        title = cells[row]
        if not title or _BUTTON.fullmatch(title):
            title = _named(link, lines) or (nearest[link].text() if link in nearest else "")
        heading = tracks.get(link)
        talks.append(dict(video=link.video, title=title, track=_track(heading) if heading else ""))
    return talks


def agenda(source):
    """The talks in the order of the page, each once: `video`, `title` and `track`, which may be empty."""
    page = _Page()
    page.feed(source)
    page.close()
    found = {}
    for talk in _tabs(page.root) or _headed(page.root):
        found.setdefault(talk["video"], talk)
    return list(found.values())
