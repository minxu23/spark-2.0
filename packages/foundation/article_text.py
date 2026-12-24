"""Main text of a web page, without navigation, advertising, sharing, comments and recommendations.

When a page gives no clear sign of where its article is, the result keeps too much rather than too little.
"""
from collections import Counter
from html.parser import HTMLParser
import re

_VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"}
_HIDDEN = {"script", "style", "noscript", "template", "head", "svg", "nav", "footer", "iframe", "object", "button",
           "select", "textarea", "dialog", "canvas", "audio", "video"}
_BLOCKS = {"p", "div", "section", "article", "main", "header", "aside", "blockquote", "pre", "figure", "figcaption",
           "ul", "ol", "dl", "table", "hr", "h1", "h2", "h3", "h4", "h5", "h6", "form", "fieldset", "details", "summary"}
_LINES = {"br", "li", "tr", "dt", "dd"}
_CELLS = {"td", "th"}
_HEADINGS = {"h1", "h2", "h3", "h4", "h5", "h6"}
# A start tag that ends an element left open, and the elements that stop the search for it.
_ENDS = {"li": ({"li"}, {"ul", "ol"}), "dt": ({"dt", "dd"}, {"dl"}), "dd": ({"dt", "dd"}, {"dl"}),
         "tr": ({"tr"}, {"table"}), "td": ({"td", "th"}, {"tr", "table"}), "th": ({"td", "th"}, {"tr", "table"}),
         "a": ({"a"}, _CELLS)}
_DEPTH = 400

# Words in class and id. Each list has its own limit on how much running text may be removed with it.
_CLUTTER = set("""ad ads adv advert adverts advertisement advertisements advertising advertorial adsbygoogle adsense
    adslot adbox adwrap adwrapper adcontainer adunit dfp guanggao sponsor sponsored sponsors promo promos promoted
    promotion taboola outbrain share shares sharing sharebar sharedaddy addthis addtoany social sns newsletter newsletters
    subscribe signup cookie cookies gdpr consent popup modal breadcrumb breadcrumbs sidebar menu navbar nav navigation
    pagination pager toolbar copyright footer qrcode reward donate dashang skiplink
    tags taglist crumbs cta offer offers overlay dropdown""".split())
_RELATED = set("""related recommend recommended recommendation recommendations recirc recirculation readmore readnext
    morefrom trending popular tuijian xiangguan nocontent""".split())
_COMMENTS = set("comments commentlist commentform comment disqus respond replies pinglun".split())
_NOTES = {"footnote", "footnotes", "endnote", "endnotes"}
# These prefixes describe the page or its topic, not the element.
_DESCRIBES = re.compile(r"(?:has|no|not|with|without|is|tag|category|format|status|type|topic|section)[-_]", re.I)
_UUID = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", re.I)
_CONTENT = re.compile(r"""(?:^|\s)(?:(?:entry|post|article|story|blog|news|rich[-_]media|single|markdown)[-_]?
    (?:content|body|text)|js_content|artibody|articlebody|articlecontent|markdown-body|(?:post|article|story|entry))(?:\s|$)""",
                      re.I | re.X)

# A paragraph made of nothing else but one of these is a label, not text.
_LABEL = re.compile(r"""[\W_]*(?:
    (?:third[- ]party\s+)?(?:advertisement|advertisment|advertising|sponsored(?:\s+(?:content|links?))?|ads?\s+by\s+\w+)
      (?:\W+(?:continue\s+reading|scroll|story\s+continues|article\s+continues)[\w\s]{0,40})?
    |(?:story|article)\s+continues\s+(?:below|after)(?:\s+(?:this\s+)?(?:advertisement|ad))?
    |(?:continue\s+reading|scroll)\s+(?:below|(?:down\s+)?to\s+continue)(?:\s+(?:with\s+)?(?:content|reading))?
    |skip\s+(?:advertisement|ad|to\s+(?:main\s+)?content)|scroll\s+to\s+top|back\s+to\s+top
    |subscribe(?:\s+now)?|sign\s+up|prefer\s+[^.!?。！？]{1,40}\s+on\s+google
    |here['’]s\s+a\s+preview\s+of\s+(?:a|another)\s+related\s+post[^.!?。！？]{0,60}|learn\s+more|read\s+full\s+story
    |skip\s+past\s+[\w\s]{0,40}|discussion\s+about\s+this\s+post|ready\s+for\s+more
    |广告|廣告|赞助(?:内容|商)|推广|文章继续|广告后继续|返回顶部|回到顶部
    |(?:点击|打开|展开)?(?:阅读|查看|展开)(?:全文|原文)
    |(?:share|tweet|email|print|分享|点赞|收藏|打印)(?:\s*(?:this|on|to|分享|到)?\s*[:：]?\s*(?:facebook|twitter|x|weibo|微信|微博|朋友圈)?)
    )[\W_]*""", re.I | re.X)
_MORE = re.compile(r"""[\W_]*(?:related(?:\s+(?:articles?|stories|posts?|content|topics?|coverage|reading|news|links?|sponsors?))?
    |recommended(?:\s+(?:for\s+you|reading|articles?|stories|posts?))?|you\s+(?:may|might)\s+(?:also\s+)?(?:like|enjoy)[\w\s]{0,20}
    |more\s+(?:from|on|in|stories|articles|news|like\s+this)[\w\s'’.&]{0,40}|read\s+(?:more|next|also)|also\s+read
    |most\s+(?:read|popular|viewed)|popular\s+(?:posts?|stories|articles)|trending(?:\s+now)?|latest\s+(?:news|posts?|stories)
    |相关(?:阅读|文章|新闻|推荐|内容|资讯|报道)|推荐(?:阅读|文章|内容)|猜你喜欢|热门(?:文章|推荐|阅读|新闻)|最新(?:文章|资讯|新闻)
    |更多(?:文章|精彩|新闻|推荐|内容)|大家都在看|延伸阅读)[\W_]*""", re.I | re.X)
_INVITE = re.compile(r"[\W_]*subscribe\s+to\s+[^.!?。！？]{1,40}[\W_]*", re.I)
_AUTHOR = re.compile(r"[\W_]*(?:about\s+the\s+authors?|关于作者|作者(?:简介|介绍))[\W_]*", re.I)
_TEASER = re.compile(r"[\W_]*(?:continue\s+reading|read\s+(?:more|full\s+story)|阅读全文|继续阅读|查看全文)[\W_]*", re.I)
_CARD = re.compile(r"[\W_]*(?:read(?:\s+(?:more|full\s+story))?|learn\s+more|阅读更多|了解更多|查看更多)[\W_]*", re.I)
_LOCKED = re.compile(r"keep\s+reading|continue\s+reading|finish\s+this\s+article|already\s+a\s+(?:subscriber|member)"
                     r"|subscribe(?:rs?)?\s+(?:to|only)|(?:订阅|付费|会员|登录)后?.{0,6}(?:阅读|查看|解锁)|阅读全文", re.I)
_CUT = "（网页只公开了以上内容，其余部分需要订阅后阅读。）"
_WIDE = re.compile(r"[\u0e00-\u0eff\u1000-\u109f\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]")
_SENTENCE = re.compile(r"[。！？；.!?…][\"'”’」』)）\]]*$")


class _Node:
    __slots__ = ("tag", "attrs", "kids", "parent", "text", "links", "prose")

    def __init__(self, tag, attrs=(), parent=None):
        self.tag, self.attrs, self.parent = tag, {key: value or "" for key, value in attrs}, parent
        self.kids = []
        self.text = self.links = self.prose = 0

    def path(self):
        """The element and everything around it, from the inside out."""
        node = self
        while node is not None:
            yield node
            node = node.parent


class _Tree(HTMLParser):
    def __init__(self):
        super().__init__()
        self.root = _Node("body")
        self.open = [self.root]
        self.counts = Counter()
        self.title, self.window = "", []

    def close_to(self, tags, stops):
        if not any(self.counts[tag] for tag in tags):
            return False
        for i in range(len(self.open) - 1, 0, -1):
            if self.open[i].tag in tags:
                self.counts.subtract(node.tag for node in self.open[i:])
                del self.open[i:]
                return True
            if self.open[i].tag in stops:
                break
        return False

    def handle_starttag(self, tag, attrs):
        if tag in ("html", "body"):
            return
        if tag in _BLOCKS:
            self.close_to({"p"}, _CELLS | _BLOCKS - {"p"})
            # Text after an unclosed heading is not part of the heading.
            if tag in _HEADINGS and self.open[-1].tag in _HEADINGS:
                self.counts[self.open.pop().tag] -= 1
        # Cards of other posts are links that hold further links. They are removed as a whole.
        if tag in _ENDS and not (tag == "a" and self.counts["a"] and any(
                node.attrs.get("data-component-name") == "DigestPostEmbed" for node in self.open)):
            self.close_to(*_ENDS[tag])
        node = _Node(tag, attrs, self.open[-1])
        if tag == "meta" and node.attrs.get("property") == "og:title" and not self.title:
            self.title = node.attrs.get("content", "").strip()
        self.open[-1].kids.append(node)
        if tag not in _VOID and len(self.open) < _DEPTH:
            self.open.append(node)
            self.counts[tag] += 1

    def handle_startendtag(self, tag, attrs):
        # Browsers ignore the slash, except inside SVG, which is never shown here.
        self.handle_starttag(tag, attrs)
        if self.counts["svg"]:
            self.handle_endtag(tag)

    def handle_endtag(self, tag):
        if tag in _VOID or tag in ("html", "body"):
            return
        stops = set() if tag in ("table", "tr", "tbody", "thead", "tfoot") or tag in _CELLS else _CELLS
        if tag not in _BLOCKS and tag not in _HIDDEN and tag not in _LINES:
            stops = stops | _BLOCKS
        if not self.close_to({tag}, stops) and tag == "p":
            self.open[-1].kids.append(_Node("p", parent=self.open[-1]))

    def handle_data(self, data):
        self.open[-1].kids.append(data)
        if self.open[-1].tag == "title" and not self.counts["svg"]:
            self.window.append(data)


def _walk(root):
    """Yield (node, True) at the start and (node, False) at the end of each element, and (text, parent)."""
    stack = [(root, iter(root.kids))]
    yield root, True
    while stack:
        node, kids = stack[-1]
        kid = next(kids, None)
        if kid is None:
            stack.pop()
            yield node, False
        elif type(kid) is str:
            yield kid, node
        else:
            stack.append((kid, iter(kid.kids)))
            yield kid, True


def _weight(text):
    return len(text) + len(_WIDE.findall(text))


def _measure(root):
    """Count for each element its text, the part of it in links, and the part in running text."""
    run, link, links, owner = [], 0, 0, root

    def flush():
        nonlocal run, link
        text = " ".join("".join(run).split())
        size = _weight(text)
        owner.text += size
        owner.links += min(link, size)
        if link * 2 <= size and (size - link >= 50 or size - link >= 20 and _SENTENCE.search(text)):
            owner.prose += size
        run, link = [], 0

    for item, state in _walk(root):
        if type(item) is str:
            run.append(item)
            if links:
                link += _weight(" ".join(item.split()))
            continue
        if state is True:
            item.text = item.links = item.prose = 0
        if item.tag in _BLOCKS or item.tag in _LINES and item.tag != "br" or item.tag in _CELLS or item is root:
            flush()
            owner = item if state else item.parent or root
        elif item.tag == "a":
            links += 1 if state else -1
        if state is False and item is not root:
            # Inline elements own nothing themselves but can hold blocks.
            for name in ("text", "links", "prose"):
                setattr(item.parent, name, getattr(item.parent, name) + getattr(item, name))


def _plain(node):
    return " ".join("".join(item for item, _ in _walk(node) if type(item) is str).split())


def _words(value):
    for name in _UUID.sub(" ", value).split():
        if not _DESCRIBES.match(name):
            for part in re.split(r"[\W_]+", re.sub(r"([a-z])([A-Z])", r"\1-\2", name).lower()):
                # Letters between digits are part of a random code.
                yield re.sub(r"^([^\W\d]+)\d+$", r"\1", part)


def _is_content(node):
    return (node.tag == "article" or "articlebody" in node.attrs.get("itemprop", "").lower()
            or node.tag in ("div", "section", "td") and bool(_CONTENT.search(" ".join(
                (node.attrs.get("class", ""), node.attrs.get("id", ""))))))


def _unseen(node):
    return ("hidden" in node.attrs or node.attrs.get("aria-hidden") == "true"
            or bool(re.search(r"display\s*:\s*none", node.attrs.get("style", ""))))


def _clutter(node, total, facts):
    """Whether an element is clutter. Total is the running text of the page."""
    tag, attrs, prose = node.tag, node.attrs, node.prose
    if tag == "ins":
        return "adsbygoogle" in attrs.get("class", "")
    if tag not in _BLOCKS and tag != "li" and tag != "tr" and "-" not in tag or tag in _HEADINGS or tag in ("main", "pre"):
        return False
    small = prose <= 400 and prose * 2 <= total
    if attrs.get("data-component-name") == "DigestPostEmbed" or attrs.get("data-spacefinder-role") == "richLink":
        return small
    if tag == "aside" and facts.last(node, "address"):
        return False
    if tag == "blockquote":
        # A preview of another article ends with a link to the rest of it.
        link = facts.last(node, "a")
        return link is not None and prose * 2 <= total and facts.teaser(link)
    if attrs.get("role") in ("navigation", "complementary", "banner", "contentinfo", "dialog", "search") or tag in ("aside", "form"):
        return small
    if _unseen(node):
        return small
    words = set(_words(attrs.get("class", "")))
    # The id of a section is often made from its heading, which can be about any of these words.
    names = words | set(_words(attrs.get("id", "")))
    parts = words if tag == "section" and prose and node.links * 2 <= node.text else names
    if names & _COMMENTS:
        # Comments are often longer than the article. An article about comments is not in such an element.
        return total - prose >= 200 or prose == 0
    if parts & _CLUTTER:
        return small
    if parts & _RELATED:
        return small or bool(words & _RELATED) and prose * 3 <= total
    return False


class _Facts:
    """What nested elements hold, found in one pass. Asking each of them in turn would read a deep page hundreds of times."""

    def __init__(self, root):
        self.found, self.teasers = {}, {}
        seen, starts, latest = 0, {}, {}
        for item, state in _walk(root):
            if type(item) is str:
                continue
            seen += 1
            if state is True:
                if item.tag in ("address", "a"):
                    latest[item.tag] = seen, item
                elif item.tag in ("aside", "blockquote"):
                    starts[id(item)] = seen
            elif id(item) in starts:
                start = starts.pop(id(item))
                self.found[id(item)] = {tag: node for tag, (at, node) in latest.items() if at > start}

    def last(self, node, tag):
        return self.found.get(id(node), {}).get(tag)

    def teaser(self, link):
        if id(link) not in self.teasers:
            self.teasers[id(link)] = bool(_TEASER.fullmatch(_plain(link)))
        return self.teasers[id(link)]


def _strip(root):
    """Remove what is never shown, and tell whether the rest of the article is for subscribers."""
    # Scripts can be much longer than the article, so they must be gone before anything is counted.
    queue = [root]
    while queue:
        node = queue.pop()
        node.kids = [_Node("hr" if kid.tag in _BLOCKS else "wbr", parent=node)
                     if type(kid) is _Node and kid.tag in _HIDDEN else kid for kid in node.kids]
        queue += [kid for kid in node.kids if type(kid) is _Node]
    _measure(root)
    offer = _locked(root)
    if offer is None:
        return False
    offer.tag, offer.kids = "hr", []
    _measure(root)
    return True


def _prune(root):
    """Remove clutter, but never an element that holds the article."""
    total = root.prose
    holds, facts = set(), _Facts(root)
    for item, state in _walk(root):
        if state is False and _is_content(item) and item.prose * 4 >= total:
            while item is not None and id(item) not in holds:
                holds.add(id(item))
                item = item.parent
    queue = [root]
    while queue:
        node = queue.pop()
        if node.tag == "pre":
            continue
        kept = []
        for kid in node.kids:
            if type(kid) is str:
                kept.append(kid)
            elif id(kid) not in holds and _clutter(kid, total, facts):
                # A removed element still separates the text around it.
                kept.append(_Node("hr" if kid.tag in _BLOCKS else "wbr", parent=node))
            else:
                kept.append(kid)
                queue.append(kid)
        node.kids = kept
    _measure(root)


def _shared(nodes):
    """The innermost element that holds all of these."""
    shared = nodes[0]
    for node in nodes[1:]:
        around = set(map(id, node.path()))
        shared = next(item for item in shared.path() if id(item) in around)
    return shared


def _main(root):
    """The element that holds the article."""
    total = root.prose
    if total < 200:
        return root
    marked = [item for item, state in _walk(root) if state is True and item is not root and _is_content(item)]
    best = max(marked, key=lambda node: node.prose, default=None)
    if best is not None:
        # Some pages split one article over several equal elements, and lists of articles look the same.
        def key(node):
            return node.tag, node.attrs.get("class"), node.attrs.get("itemprop")
        best = _shared([best] + [node for node in marked if key(node) == key(best) and node.prose * 10 >= best.prose])
        if best.prose * 10 < total * 6:
            best = None
    if best is not None:
        return best
    node = root
    while True:
        # Go down only while nothing but short scraps stays behind.
        inner = next((kid for kid in node.kids if type(kid) is not str and kid.prose * 100 >= node.prose * 99
                      and kid.tag in _BLOCKS | {"td", "tr", "tbody", "center"}), None)
        if inner is None or node.text - inner.text > node.text // 2 and node.links - inner.links < node.links // 2:
            return node
        node = inner


def _has_link(node):
    return any(state is True and item.tag == "a" for item, state in _walk(node) if type(item) is _Node)


def _is_cards(node):
    """Whether an element holds nothing but short articles, whose links may already be gone."""
    cards, inside = [], None
    for item, state in _walk(node):
        if state is False and item is inside:
            inside = None
        elif state is True and inside is None and item.tag == "article":
            inside = item
            cards.append(item)
    return bool(cards) and all(card.prose <= 200 for card in cards) \
        and sum(card.text for card in cards) * 10 >= node.text * 9


def _locked(root):
    """The offer that takes the place of the rest of a paid article, if only its beginning is public."""
    seen, hidden, scopes = 0, None, [(root, 0)]
    for item, state in _walk(root):
        if type(item) is str:
            continue
        if state is False:
            hidden = None if item is hidden else hidden
            if item is scopes[-1][0]:
                scopes.pop()
            continue
        if item.tag == "article":
            scopes.append((item, seen))
        before, own = seen, item.prose - sum(kid.prose for kid in item.kids if type(kid) is _Node)
        seen += own
        if hidden is not None:
            continue
        if _unseen(item):
            hidden = item
        elif seen and 0 < item.text <= 2000 and "paywall" in _words(item.attrs.get("class", "") + " " + item.attrs.get("id", "")) \
                and _LOCKED.search(_plain(item)):
            # The offer itself is no part of the text. In the middle of the text it is only an advertisement.
            scope, start = next((pair for pair in reversed(scopes) if before > pair[1]), scopes[0])
            if (start + scope.prose - before - item.prose) * 3 <= scope.prose - item.prose:
                return item
    return None


def _trim(main):
    """Remove lists of other articles, and rows of links before and after the text."""
    blocks, links, before, after = [], [], {}, {}
    for item, state in _walk(main):
        if state is not True:
            continue
        if item is not main and (item.tag in _BLOCKS or item.tag == "li"):
            blocks.append(item)
        if item.tag == "a" and item.text and not any(up.tag == "a" for up in (item.parent, item.parent.parent) if up):
            links.append(item)
        last = None
        for kid in item.kids:
            if type(kid) is str:
                last = kid if kid.strip() else last
            elif kid.text:
                before[id(kid)] = last
                if type(last) is _Node:
                    after[id(last)] = kid
                last = kid
    gone = set()

    def remove(node):
        # An empty element still separates the text around it.
        gone.update(id(item) for item, state in _walk(node) if state is True)
        node.tag, node.kids = "hr", []

    for node in blocks:
        if node.text > 160 or node.tag in ("ul", "ol", "table", "pre") or id(node) in gone \
                or any(type(kid) is _Node and kid.tag in _BLOCKS and kid.text == node.text for kid in node.kids):
            continue
        text = _plain(node)
        if node.tag in ("p", "div") and node.links == node.text and _INVITE.fullmatch(text):
            # A button. The same words can be a heading, a step in a list or a part of a sentence.
            remove(node)
            continue
        about = _AUTHOR.fullmatch(text)
        if len(text) > 80 or not about and not _MORE.fullmatch(text):
            continue
        # The heading goes with the links under it. Without links it may head a part of the article.
        top = node
        while top.parent is not main and top.parent.text == top.text:
            top = top.parent
        box, following = top.parent, after.get(id(top))
        if about:
            if box is not main and box.prose <= 600 and box.prose * 3 <= main.prose:
                remove(box)
        elif following and (following.links * 2 > following.text or not following.prose and _has_link(following)
                            or _is_cards(following)):
            remove(top)
            remove(following)
        elif not following and node.tag in _HEADINGS:
            # What stood under it is already gone.
            remove(top)
        elif box is not main and box.links * 2 > box.text - top.text and box.prose <= 400:
            remove(box)
    if _is_content(main):
        # Cards of other articles are often articles of their own.
        for node in blocks:
            if node.tag == "article" and id(node) not in gone and node.prose <= 400 \
                    and node.prose * 5 <= main.prose and _has_link(node):
                remove(node)
    for node in links:
        if id(node) in gone:
            continue
        # A card links to another article with several lines, one of which is only an invitation to read it.
        lines = [item for item, state in _walk(node) if state is True and item.tag in _BLOCKS and item.text
                 and not any(type(kid) is _Node and kid.text and kid.tag in _BLOCKS for kid in item.kids)]
        if len(lines) > 1 and node.text <= 400 and any(_CARD.fullmatch(_plain(item)) for item in lines):
            remove(node)
    order = [node for node in blocks if id(node) not in gone]
    texts = [i for i, node in enumerate(order) if node.prose > sum(kid.prose for kid in node.kids if type(kid) is _Node)]
    if not texts:
        return
    for i, node in enumerate(order):
        if i > texts[-1] and not node.prose and node.links * 2 > node.text and "not-prose" in node.attrs.get("class", "").split():
            remove(node)
            continue
        if texts[0] <= i <= texts[-1] or node.prose or node.tag not in ("ul", "div", "section", "table") \
                or node.links * 10 < node.text * 7 or id(node) in gone \
                or sum(1 for item, state in _walk(node) if state is True and item.tag == "a") < 3:
            continue
        # A titled list after the text can be its sources.
        title = before.get(id(node))
        if i < texts[0] or type(title) is not str and (title is None or title.tag not in _HEADINGS | {"p"}):
            remove(node)


def _notes(root, main):
    """Footnotes that the page keeps outside the article."""
    around, found, inside = set(map(id, main.path())), [], None
    for item, state in _walk(root):
        if state is False and item is inside:
            inside = None
        elif state is True and inside is None:
            if item is main:
                inside = item
            elif id(item) not in around and item.tag in _BLOCKS and item.text \
                    and not _NOTES.isdisjoint(_words(item.attrs.get("class", "") + " " + item.attrs.get("id", ""))):
                inside = item
                found.append(item)
    return found


def _render(main):
    parts, pre, lists = [], 0, []
    for item, state in _walk(main):
        if type(item) is str:
            # A line break in the source is only a space, except in preformatted text, where indentation counts too.
            parts.append(re.sub(r"^[ \t]+", lambda found: "\ue000" * len(found[0].expandtabs(4)), item, flags=re.M)
                         if pre else re.sub(r"\s+", " ", item))
            continue
        if item.tag == "pre":
            pre += 1 if state else -1
        if item.tag in ("ol", "ul"):
            if state:
                start = item.attrs.get("start", "")
                lists.append(int(start) if re.fullmatch(r"[0-9]{1,6}", start) else 1 if item.tag == "ol" else None)
            else:
                lists.pop()
        if item.tag in _BLOCKS:
            parts.append("\n\n")
        elif item.tag in _LINES and state:
            parts.append("\n")
            if item.tag == "li" and item.text and lists and lists[-1] is not None:
                parts.append(f"{lists[-1]}.\ue001")
                lists[-1] += 1
        elif item.tag in _CELLS and state:
            parts.append(" ")
    paragraphs = []
    # The number stays with the text of its item.
    text = re.sub(r"\ue001\s*", " ", "".join(parts))
    for part in re.split(r"\n[^\S\n]*\n\s*", text):
        lines = [" ".join(line.split()) for line in part.splitlines() if line.strip()]
        paragraph = "\n".join(lines).replace("\ue000", " ")
        # Some pages hold the same text once for each screen size.
        repeated = len(paragraph) >= 40 and paragraphs and paragraphs[-1] == paragraph
        if paragraph.strip() and not repeated and not _LABEL.fullmatch(" ".join(lines)):
            paragraphs.append(paragraph)
    return "\n\n".join(paragraphs)


def _title(tree, main, headings):
    """The title that the page declares, or its heading, or the name of the window."""
    heading = next((_plain(item) for item, state in _walk(main) if state is True and item.tag == "h1" and item.text), "")
    title = " ".join((tree.title or heading or "".join(tree.window)).split())
    # Some pages add the name of the site or the author to the heading.
    for text in [heading, *headings]:
        if len(text) * 2 > len(title) and title.startswith(text) and re.match(r"\s*(?:[|·–—]|::|\s-\s)", title[len(text):]):
            return text
    return title


def article(source):
    """The title and the text of an HTML page, with a blank line between paragraphs."""
    tree = _Tree()
    # These characters have a meaning while the text is put together.
    tree.feed(re.sub("[\ue000\ue001]", "", source))
    tree.close()
    locked = _strip(tree.root)
    headings = [" ".join(_plain(item).split()) for item, state in _walk(tree.root) if state is True and item.tag == "h1"]
    _prune(tree.root)
    main = _main(tree.root)
    _trim(main)
    text = "\n\n".join(filter(None, map(_render, [main, *_notes(tree.root, main)])))
    return _title(tree, main, headings), text + "\n\n" + _CUT if locked and text else text


def article_text(source):
    return article(source)[1]
