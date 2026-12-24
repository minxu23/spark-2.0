"""Paragraphs and excerpts of a manuscript, after EpisodeNotes.swift. Every word stays, in its order."""
import re
from collections import Counter

LONGEST = 520
_STOP = frozenset("about after again also because before being could going have here just know like more much really right some than "
                  "that their them then there these they think this very what when where which will with would your".split())
# A sentence ends at its mark, with the quotes that close after it. Latin text needs a space there: 3.5 is one number.
_SENTENCE = re.compile(r"[^。！？…]*?(?:[。！？…]+[”’」』）】]*|[.!?]+[\"'”’)\]]*(?=\s)|$)", re.S)
_ABBREVIATION = re.compile(r"(?:^|[\s(\"“])(?:[A-Z]|Mr|Mrs|Ms|Dr|Prof|St|Jr|Sr|vs|e\.g|i\.e|No|Inc|Ltd|Co|U\.S)\.$")


def flat(text):
    return " ".join(text.split())


def sentences(text):
    result, open_ = [], ""
    for match in _SENTENCE.finditer(text):
        open_ += match[0]
        if open_.strip() and not _ABBREVIATION.search(open_):
            result.append(open_.strip())
            open_ = ""
    if open_.strip():
        result.append(open_.strip())
    return result


def _pieces(sentence):
    while len(sentence) > LONGEST:
        cut = sentence.rfind(" ", 1, LONGEST + 1)
        cut = cut if cut > 0 else LONGEST
        yield sentence[:cut].strip()
        sentence = sentence[cut:].strip()
    if sentence:
        yield sentence


def paragraphs(raw):
    """Return the paragraphs and all their sentences."""
    text = flat(raw.replace("&amp;", "&").replace("&gt;", ">").replace("&lt;", "<"))
    blocks, every = [], []
    for turn in text.split(">>"):
        block = ""
        for sentence in sentences(turn.strip()):
            for piece in _pieces(sentence):
                if block and len(block) + len(piece) > LONGEST:
                    blocks.append(block)
                    block = ""
                # Chinese sentences follow each other without a space.
                block += (" " if block and block[-1] < "\u2e80" else "") + piece
                every.append(piece)
        if block:
            blocks.append(block)
    return blocks, every


def _terms(sentence):
    words = re.findall(r"[a-z0-9']+", sentence.lower())
    han = re.findall(r"[\u4e00-\u9fff]+", sentence)
    return ({word for word in words if len(word) >= 5 and word not in _STOP}
            | {run[i:i + 2] for run in han for i in range(len(run) - 1)})


def highlights(every):
    """Up to five telling sentences, spread over the whole episode."""
    terms = [_terms(sentence) for sentence in every]
    frequency = Counter(term for found in terms for term in found)
    scores = [sum(min(20, frequency[term]) for term in found) * 100 // (len(found) + 5) for found in terms]
    count = min(5, max(1, len(every) // 6))
    chosen = []
    for part in range(count):
        span = [i for i in range(part * len(every) // count, (part + 1) * len(every) // count)
                if 24 <= len(every[i]) <= 300 and every[i] not in chosen]
        if span:
            chosen.append(every[max(span, key=lambda i: scores[i])])
    return chosen or every[:1]


def chunks(blocks, budget):
    """Join paragraphs up to a size in UTF-8 bytes, in order."""
    result, text = [], ""
    for block in blocks:
        if text and len(text.encode()) + 1 + len(block.encode()) > budget:
            result.append(text)
            text = ""
        text += ("\n" if text else "") + block
    return result + [text] if text else result


def chapter_starts(blocks, lines, seconds, budget):
    """The second at which each chapter starts. Empty unless the paragraphs hold exactly the words of the cues."""
    def plain(text):
        return "".join(filter(str.isalnum, text.replace("&amp;", "&").replace("&gt;", ">").replace("&lt;", "<")))
    chapters, cues = [plain(chunk) for chunk in chunks(blocks, budget)], [plain(line) for line in lines]
    if not cues or "".join(chapters) != "".join(cues):
        return []
    result, cursor, end, start = [], 0, len(cues[0]), 0
    for chapter in chapters:
        while cursor + 1 < len(cues) and end <= start:
            cursor += 1
            end += len(cues[cursor])
        result.append(seconds[cursor])
        start += len(chapter)
    return result
