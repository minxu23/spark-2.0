"""Prepare a private document for a public snapshot. Refuse text whose private notes cannot be separated."""
import re

from .subscription_sources import address
from .workspace import Problem, require

# Characters in one public article. Transcripts of long interviews fit.
LIMIT = 300_000
# Every pattern below is bounded, because an unclosed marker must not make the scan quadratic.
FENCE = re.compile(r" {0,3}(`{3,}|~{3,})(.*)")
INLINE = re.compile(r"(?<!`)(`{1,2})(?!`)[^\n`]{1,500}\1(?!`)")
SOURCE = re.compile(r'''(?im)^(?:链接|原文链接|url|source_url|link)[:：]\s*["']?(https?://[^\s"'<>]+)["']?[ \t]*$''')
LOCAL_PATH = re.compile(r"file://|(?<![\w/.])(?:/(?:Users|home|Volumes|private)/|~/|[A-Za-z]:\\)")


def origin(header):
    match = SOURCE.search(header)
    if match:
        try:
            return address({"url": match[1].split("#")[0]})
        except Problem:
            pass
    return ""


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


def prepare(title, body):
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

    text, codes = hide_code(text)
    notes = images = 0

    def strip(pattern, replacement=""):
        nonlocal text
        text, count = re.subn(pattern, replacement, text)
        return count

    for start, end in (("<!--", "-->"), ("%%", "%%")):
        text, count = drop_between(text, start, end)
        notes += count
    notes += strip(r"(?m)^## 读后感[ \t]*(?:\n(?!## ).*)*\n?")
    notes += strip(r"(?m)^\[\^note-[^\[\]\n]{0,200}\]:.*(?:\n(?:[ \t]+\S.*|[ \t]*(?=\n[ \t]+\S)))*\n?")
    strip(r"\[\^note-[^\[\]\n]{0,200}\]")
    notes += strip(r"(?<!=)==([^=\n](?:=?[^=\n])*)==(?!=)", r"\1")
    # Pictures live in the private library. Their paths must not reach the public copy.
    images += strip(r"!\[\[[^\[\]\n]{0,500}\]\]")
    images += strip(r"!\[[^\[\]\n]{0,500}\]\((?:<[^<>\n]{0,2000}>|[^()\n]{0,2000}(?:\([^()\n]{0,500}\)[^()\n]{0,500}){0,4})\)")
    images += strip(r"(?i)<img\b[^<>]{0,4000}>")
    strip(r"\[\[(?:[^\[\]|\n]{0,500}\|)?([^\[\]|\n]{0,500})\]\]", r"\1")
    strip(r"\[([^\[\]\n]{0,500})\]\((?!<?https?://)(?:<[^<>\n]{0,2000}>|[^()\n]{0,2000})\)", r"\1")
    require(not re.search(r"<!--|%%|\[\^note-|(?m:^#+[ \t]*读后感[ \t]*$)", text), 409, "private_notes_unresolved")
    text = re.sub(r"\0(\d+)\0", lambda match: codes[int(match[1])], text)
    text = re.sub(r"[\x01-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]", "", text)
    text = re.sub(r"\n{3,}", "\n\n", text).strip()
    require(text, 409, "nothing_to_publish")
    require(len(text) <= LIMIT, 413, "text_too_long")
    heading = " ".join(re.sub(r"[\x00-\x1f\x7f-\x9f\u2028\u2029]", " ", title).split())[:256]
    return dict(title=heading, text=text, url=url, notes=notes, images=images,
                localPaths=bool(LOCAL_PATH.search(text)))
