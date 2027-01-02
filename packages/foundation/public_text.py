"""Prepare a private document for a public snapshot. Refuse text whose private notes cannot be separated."""
import re
import unicodedata
from urllib.parse import unquote

from .subscription_sources import address
from .workspace import Problem, require

# Characters in one public article. Transcripts of long interviews fit.
LIMIT = 300_000
# Every pattern below is bounded, because an unclosed marker must not make the scan quadratic.
FENCE = re.compile(r" {0,3}(`{3,}|~{3,})(.*)")
INLINE = re.compile(r"(?<!`)(`{1,2})(?!`)[^\n`]{1,500}\1(?!`)")
SOURCE = re.compile(r'''(?im)^(?:链接|原文链接|url|source_url|link)[:：]\s*["']?(https?://[^\s"'<>]+)["']?[ \t]*$''')
# The line that the clients write above a page they read. It stands among the first ones.
PAGE = re.compile(r"(?:- )?原网页[:：]\s*<?(https?://[^\s\"'<>]+)>?\s*")
# Headings of the sections that hold private notes, in the spellings a Markdown reader treats alike.
PRIVATE = r"(?:读后感|以前的划线)"
# Possessive, so that a long run of spaces cannot be divided in countless ways.
CLOSING = r"[ \t]*+[：:]?+[ \t]*+#*+[ \t]*+"
UNRESOLVED = re.compile(rf"(?m)<!--|%%|\[\^note-|^[ \t>]*#+[ \t]*[*_]{{0,3}}{PRIVATE}|^[ \t>]*{PRIVATE}{CLOSING}\n[ \t>]*(?:=+|-+)[ \t]*$")
INDENTED = r"(?:\n(?:[ \t]+\S.*|[ \t]*(?=\n[ \t]+\S)))*\n?"
# A label may hold one pair of brackets, such as [图 [1]](a.png).
LABEL = r"(?:[^\[\]\n]|\[[^\[\]\n]{0,200}\]){0,500}"
DEFINITION = re.compile(r"""(?m)^ {0,3}\[(?!\^)([^\[\]\n]{1,500})\]:[ \t]*(<[^<>\n]{0,2000}>|[^\s<]\S{0,2000})(?:[ \t]+(?:"[^"\n]{0,500}"|'[^'\n]{0,500}'|\([^()\n]{0,500}\)))?[ \t]*(?:\n|\Z)""")
LOCAL_PATH = re.compile(r"file://|(?<![\w/.])(?:/(?:Users|home|Volumes|private)/|~/|[A-Za-z]:\\)")


def origin(header):
    match = SOURCE.search(header)
    if match:
        try:
            return address({"url": match[1].split("#")[0]})
        except Problem:
            pass
    return ""


def page(text):
    """Takes the line with the page of the article out of its beginning. Returns the address, if everybody may see it, and the rest."""
    from .library import may_be_told
    rows = text.split("\n", 40)
    found = [(index, match[1]) for index, row in enumerate(rows[:40]) if (match := PAGE.fullmatch(row))]
    if len(found) != 1:
        return "", text
    (index, link), = found
    rest = "\n".join(rows[:index] + rows[index + 1:]).lstrip("\n")
    return origin("url: " + link) if may_be_told(link) else "", rest


def hide_code(text):
    """Swap code for placeholders, so that note markers inside it stay as written."""
    codes, out, block, mark = [], [], [], ""

    def keep(value):
        codes.append(value)
        return f"\0{len(codes)-1}\0"

    for row in text.split("\n"):
        fence = FENCE.fullmatch(row)
        if mark:
            block.append(row)
            if fence and fence[1].startswith(mark) and not fence[2].strip():
                out.append(keep("\n".join(block)))
                block, mark = [], ""
        elif fence:
            block, mark = [row], fence[1]
        else:
            out.append(INLINE.sub(lambda match: keep(match[0]), row))
    # An unclosed fence is ordinary text, so any notes inside it are still removed.
    return "\n".join(out + block), codes


def drop_between(text, start, end):
    parts, position, count = [], 0, 0
    while (left := text.find(start, position)) >= 0:
        right = text.find(end, left + len(start))
        if right < 0:
            break
        parts.append(text[position:left])
        position, count = right + len(end), count + 1
    return "".join(parts) + text[position:], count


MARKER = re.compile(r"［图片 ?(\d+)］")
ADDRESS = re.compile(r"""\((<[^<>\n]*>|.*?)(?:[ \t]+(?:"[^"\n]*"|'[^'\n]*'))?[ \t]*\)\Z""")
IMG_SOURCE = re.compile(r"""(?i)\ssrc[ \t]*=[ \t]*(?:"([^"]*)"|'([^']*)')""")


class Places:
    """Finds the attachment behind each removed picture, so that readers can see it where the author put it."""

    def __init__(self, names):
        self.names = {unicodedata.normalize("NFC", name): index for index, name in enumerate(names)}

    def token(self, address):
        path, mark, query = address.strip().strip("<>").partition("?")
        path = unquote(path).rsplit("/", 1)[-1]
        # A question mark starts a query, unless a file is named exactly that way.
        for name in (path + mark + unquote(query), path):
            name = unicodedata.normalize("NFC", name)
            if name in self.names:
                return f"\0p{self.names[name]}\0"
        return ""

    def picture(self, written):
        """The place for one picture as written in Markdown, as a wiki embed or as HTML."""
        if written.startswith("![["):
            return self.token(written[3:-2].split("|")[0])
        match = (ADDRESS if written.startswith("!") else IMG_SOURCE).search(written)
        return self.token(match[1] or match.group(match.lastindex)) if match else ""

    @staticmethod
    def number(text):
        """Counts the pictures in reading order. Returns the text and the attachment index of each number."""
        order = {}
        text = re.sub(r"\0p(\d+)\0", lambda match: f"［图片 {order.setdefault(int(match[1]), len(order) + 1)}］", text)
        return text, list(order)


def drop_references(text, places=None):
    """Resolves [text][name] and ![text][name] whose address stands elsewhere. Returns the text and the pictures removed."""
    known, private, images = {}, set(), 0
    name = lambda value: " ".join(value.split()).casefold()

    def define(match):
        known.setdefault(name(match[1]), match[2])
        if re.match(r"<?https?://", match[2], re.I):
            return match[0]
        private.add(name(match[1]))
        return ""

    def picture(match):
        nonlocal images
        if match[2] is None and name(match[1]) not in known:
            return match[0]
        images += 1
        address = known.get(name(match[2] or match[1]), "")
        return places.token(address) if places and address else ""

    text = DEFINITION.sub(define, text)
    text = re.sub(rf"!\[({LABEL})\](?!\()(?:\[([^\[\]\n]{{0,500}})\])?", picture, text)
    if private:
        text = re.sub(rf"\[({LABEL})\]\[([^\[\]\n]{{0,500}})\]",
                      lambda match: match[1] if name(match[2] or match[1]) in private else match[0], text)
    return text, images


# A web address may hold `==`, as WeChat's do. Those signs are no highlight.
SIGNED_ADDRESS = re.compile(r"""(?<=\]\()<?(?:[^\s()<>]|\([^\s()]*\))+|https?://(?:[^\s<>\[\]()"'`\x80-\U0010ffff]|\([^\s()]*\))+""")


def hide_signs(match):
    found, before = match[0], match.string[max(0, match.start() - 2):match.start()]
    kept = len(found) - 2 if found.startswith("http") and found.endswith("==") and before != "](" else len(found)
    return found[:kept].replace("=", "\ue010") + found[kept:]


def prepare(title, body, names=None):
    """The public copy. With attachment names, a numbered marker stands where each of those pictures was."""
    places = None if names is None else Places(names)
    # Anything this long cannot fit after cleaning in practice. Skip the pattern work inside the transaction.
    require(len(body) <= LIMIT * 2, 413, "text_too_long")
    text = body.replace("\0", "").replace("\r\n", "\n").replace("\r", "\n").lstrip("\ufeff\n")
    url = ""
    if text.startswith("---\n"):
        header, end, rest = text[4:].partition("\n---\n")
        # An unclosed header could hold private fields.
        require(end, 409, "private_notes_unresolved")
        url, text = origin(header), rest.lstrip("\n")
    first, _, rest = text.partition("\n")
    if SOURCE.fullmatch(first):
        url, text = url or origin(first), rest
    link, text = page(text)
    url = url or link

    if places:
        # Such text written by the author must not be mistaken for a place.
        text = MARKER.sub(r"〔图片 \1〕", text)
    text, codes = hide_code(text)
    text = re.sub(r"\n(?:[ \t]*\n){2,}", "\n\n", text)
    notes = images = 0

    def strip(pattern, replacement=""):
        nonlocal text
        text, count = re.subn(pattern, replacement, text)
        return count

    for start, end in (("<!--", "-->"), ("%%", "%%")):
        text, count = drop_between(text, start, end)
        notes += count
    notes += strip(rf"(?m)^ {{0,3}}##[ \t]+{PRIVATE}{CLOSING}$(?:\n(?!## ).*)*\n?")
    notes += strip(rf"(?m)^[ \t]*\[\^note-[^\[\]\n]{{0,200}}\]:.*{INDENTED}")
    notes += strip(rf"(?m)^[ \t]*[-*+][ \t]+备注[：:].*{INDENTED}")
    strip(r"\[\^note-[^\[\]\n]{0,200}\]")
    text = SIGNED_ADDRESS.sub(hide_signs, text)
    notes += strip(r"(?<!=)==([^= \t\n](?:(?:=?[^=\n])*=?[^= \t\n])?)==(?!=)", r"\1")
    text = text.replace("\ue010", "=")
    # Pictures live in the private library. Their paths must not reach the public copy.
    drawn = (lambda match: places.picture(match[0])) if places else ""
    images += strip(r"!\[\[[^\[\]\n]{0,500}\]\]", drawn)
    images += strip(rf"!\[{LABEL}\]" r"\((?:<[^<>\n]{0,2000}>|[^()\n]{0,2000}(?:\([^()\n]{0,500}\)[^()\n]{0,500}){0,4})\)", drawn)
    images += strip(r"(?i)<img\b[^<>]{0,4000}>", drawn)
    strip(r"\[\[(?:[^\[\]|\n]{0,500}\|)?([^\[\]|\n]{0,500})\]\]", r"\1")
    strip(rf"\[({LABEL})\]" r"\((?!<?https?://)(?:<[^<>\n]{0,2000}>|[^()\n]{0,2000})\)", r"\1")
    text, count = drop_references(text, places)
    images += count
    require(not UNRESOLVED.search(text), 409, "private_notes_unresolved")
    text = re.sub(r"\0(\d+)\0", lambda match: codes[int(match[1])], text)
    text = re.sub(r"[\x01-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]", "", text)
    text = re.sub(r"\n{3,}", "\n\n", text).strip()
    order = []
    if places:
        text, order = places.number(text)
    require(text, 409, "nothing_to_publish")
    require(len(text) <= LIMIT, 413, "text_too_long")
    heading = " ".join(re.sub(r"[\x00-\x1f\x7f-\x9f\u2028\u2029]", " ", title).split())[:256]
    copy = dict(title=heading, text=text, url=url, notes=notes, images=images,
                localPaths=bool(LOCAL_PATH.search(text)))
    return copy if places is None else dict(copy, order=order)
