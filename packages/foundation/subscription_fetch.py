"""Stateless HTTPS subscription preview and selected article extraction."""
from codecs import getincrementaldecoder
from concurrent.futures import Future
from contextlib import ExitStack
from .youtube_gate import channel_gate, is_youtube, RateLimited
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
from html.parser import HTMLParser
from http.client import HTTPResponse
from ipaddress import ip_address, ip_network
import re
import socket
import ssl
from threading import BoundedSemaphore, Thread
from time import monotonic
from urllib.parse import parse_qs, quote, urljoin, urlsplit
from xml.etree import ElementTree as ET

_TIMEOUT = 12
_LIMIT = 2 * 1024 * 1024
# Podcast feeds often carry every episode with full notes. Past this size only the first entries are read.
_FEED_LIMIT = 8 * 1024 * 1024
_SLOTS = BoundedSemaphore(8)
_TRANSITION = tuple(map(ip_network, ("64:ff9b::/96", "2001::/32", "2002::/16")))


def _public(host):
    ip = ip_address(host)
    if (not ip.is_global or ip.is_multicast or ip.is_reserved
            or ip.is_loopback or ip.is_link_local or ip.is_unspecified
            or getattr(ip, "ipv4_mapped", None)
            or any(ip in net for net in _TRANSITION)):
        raise ValueError("Non-public address")


def _target(url):
    if len(url) > 8192 or re.search(r'[\s\x00-\x1f\x7f\\]', url):
        raise ValueError("Invalid URL")
    p = urlsplit(url)
    host = (p.hostname or "").removesuffix(".")
    if (p.scheme != "https" or p.username is not None or not host
            or "%" in host or p.port == 0 or p.netloc.endswith(":")):
        raise ValueError("Expected public HTTPS URL")
    if "[" in p.netloc:
        if not re.fullmatch(r"\[[a-fA-F0-9:.]+\](?::[0-9]+)?", p.netloc):
            raise ValueError("Invalid IPv6 authority")
        _public(host)
    else:
        host = host.encode("idna").decode("ascii")
        if ("." not in host or host.endswith((".localhost", ".local", ".internal", ".home.arpa"))
                or not all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label)
                           for label in host.split("."))):
            raise ValueError("Invalid hostname")
        if re.fullmatch(r"[0-9.]+", host):
            _public(host)
    return p, host


def _remaining(end):
    seconds = end - monotonic()
    if seconds <= 0:
        raise TimeoutError("Subscription deadline exceeded")
    return seconds


class _EnterYouTube(Exception):
    """Return to the caller to wait outside the network worker pool."""


def _download(url, end, active, gated, hops, feed):
    limit = _FEED_LIMIT if feed else _LIMIT
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.load_default_certs()
    for hop in range(hops):
        _remaining(end)
        p, host = _target(url)
        if not gated and is_youtube(host):
            raise _EnterYouTube(url, hops - hop)
        port = p.port or 443
        answers = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
        _remaining(end)
        if not answers:
            raise ValueError("No address")
        for answer in answers:
            _public(answer[4][0])
        family, kind, proto, _, address = answers[0]
        authority = f"[{host}]" if ":" in host else host
        if port != 443:
            authority += f":{port}"
        path = quote(p.path or "/", safe="/%:@!$&'()*+,;=-._~")
        if p.query:
            path += "?" + quote(p.query, safe="/?%:@!$&'()*+,;=-._~")
        request = (f"GET {path} HTTP/1.1\r\nHost: {authority}\r\n"
                   "User-Agent: Spark/1.0\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n")
        # Connect directly to the validated sockaddr. Keep DNS name for TLS and Host.
        with socket.socket(family, kind, proto) as raw:
            raw.settimeout(_remaining(end))
            raw.connect(address)
            raw.settimeout(_remaining(end))
            with context.wrap_socket(raw, server_hostname=host) as stream:
                active[0] = stream
                stream.settimeout(_remaining(end))
                stream.sendall(request.encode("ascii"))
                with HTTPResponse(stream) as response:
                    response.begin()
                    if is_youtube(host) and response.status in (401, 403, 429):
                        raise RateLimited(f"YouTube HTTP {response.status}")
                    headers = response.headers
                    if response.status in (301, 302, 303, 307, 308):
                        location = headers.get("Location")
                        if not location:
                            raise ValueError("Missing redirect target")
                        url = urljoin(url, location)
                        continue
                    if response.status != 200 or headers.get("Content-Encoding", "identity").lower() != "identity":
                        raise ValueError("Unsupported HTTP response")
                    size = int(headers.get("Content-Length", "0"))
                    if size < 0 or size > limit and not feed:
                        raise ValueError("Response too large")
                    body = bytearray()
                    while len(body) <= limit:
                        stream.settimeout(_remaining(end))
                        chunk = response.read1(min(65536, limit + 1 - len(body)))
                        if not chunk:
                            if response.length:
                                raise ValueError("Incomplete response")
                            return url, headers, bytes(body)
                        body.extend(chunk)
                    if feed:
                        # One byte over the limit tells the caller that the rest is missing.
                        return url, headers, bytes(body)
                    raise ValueError("Response too large")
    raise ValueError("Too many redirects")


def _fetch(url, feed=False):
    if is_youtube(_target(url)[1]):
        return _request(url, _TIMEOUT, True, 6, feed)
    end = monotonic() + _TIMEOUT
    try:
        return _request(url, _remaining(end), False, 6, feed)
    except _EnterYouTube as redirect:
        target, hops = redirect.args
        return _request(target, _remaining(end), True, hops, feed)


def _request(url, budget, gated, hops, feed):
    # getaddrinfo has no portable timeout. Bound abandoned resolver threads too.
    result = Future()
    active = [None]

    def run():
        try:
            # The worker retains the gate even if the caller times out.
            with resources:
                value = _download(url, end, active, gated, hops, feed)
            result.set_result(value)
        except Exception as error:
            result.set_exception(error)


    resources = ExitStack()
    try:
        if gated:
            resources.enter_context(channel_gate())
        if not _SLOTS.acquire(blocking=False):
            raise TimeoutError("Too many pending requests")
        resources.callback(_SLOTS.release)
        end = monotonic() + budget
        Thread(target=run, daemon=True).start()
    except Exception:
        resources.close()
        raise
    try:
        return result.result(timeout=_remaining(end))
    except TimeoutError:
        stream = active[0]
        if stream is not None:
            try:
                stream.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
        raise


class _Text(HTMLParser):
    hidden = {"script", "style", "noscript", "template", "head", "svg", "nav", "footer"}

    def __init__(self):
        super().__init__()
        self.parts = []
        self.skip = []

    def handle_starttag(self, tag, attrs):
        if tag in self.hidden:
            self.skip.append(tag)
        elif tag in ("p", "div", "br", "li", "section", "article", "h1", "h2", "h3"):
            self.handle_data("\n")

    def handle_endtag(self, tag):
        if self.skip and self.skip[-1] == tag:
            self.skip.pop()
        elif tag in ("p", "div", "li", "h1", "h2", "h3"):
            self.handle_data("\n")

    def handle_data(self, data):
        if not self.skip:
            self.parts.append(data)


def _plain(source):
    parser = _Text()
    parser.feed(source)
    parser.close()
    return "\n".join(" ".join(line.split()) for line in "".join(parser.parts).splitlines() if line.strip())


class _Article(HTMLParser):
    """Text with a blank line between paragraphs. Readers and highlights use it to tell paragraphs apart."""
    blocks = {"p", "div", "section", "article", "main", "header", "aside", "blockquote", "pre", "figure", "figcaption",
              "ul", "ol", "dl", "table", "hr", "h1", "h2", "h3", "h4", "h5", "h6"}
    lines = {"br", "li", "tr", "dt", "dd"}

    def __init__(self):
        super().__init__()
        self.parts = []
        self.skip = []
        self.pre = 0

    def space(self, tag):
        if tag in self.blocks:
            self.parts.append("\n\n")
        elif tag in self.lines:
            self.parts.append("\n")
        elif tag in ("td", "th"):
            self.parts.append(" ")

    def handle_starttag(self, tag, attrs):
        if tag in _Text.hidden:
            self.skip.append(tag)
        elif not self.skip:
            self.space(tag)
            self.pre += tag == "pre"

    def handle_endtag(self, tag):
        if self.skip:
            if self.skip[-1] == tag:
                self.skip.pop()
        elif tag != "br":
            if tag == "pre":
                self.pre = max(0, self.pre - 1)
            if tag not in self.lines:
                self.space(tag)

    def handle_data(self, data):
        if not self.skip:
            # A line break in the source is only a space, except in preformatted text.
            self.parts.append(data if self.pre else re.sub(r"\s+", " ", data))

    def text(self):
        paragraphs = []
        for part in re.split(r"\n[^\S\n]*\n\s*", "".join(self.parts)):
            lines = [" ".join(line.split()) for line in part.splitlines() if line.strip()]
            if lines:
                paragraphs.append("\n".join(lines))
        return "\n\n".join(paragraphs)


def _paragraphs(source):
    parser = _Article()
    parser.feed(source)
    parser.close()
    return parser.text()


def _decode(body, charset):
    try:
        return body.decode(charset or "utf-8-sig", errors="replace")
    except LookupError:
        # Sites declare names such as utf8mb4. Fail this article rather than save garbled text.
        return body.decode("utf-8-sig")


def article(url):
    _, headers, body = _fetch(url)
    mime = headers.get_content_type()
    if mime not in ("text/html", "application/xhtml+xml", "text/plain"):
        raise ValueError("Expected HTML or text")
    source = _decode(body, headers.get_content_charset())
    return source.strip() if mime == "text/plain" and "Content-Type" in headers else _paragraphs(source)


class _Channel(HTMLParser):
    channel = ""

    def handle_starttag(self, tag, attrs):
        fields = dict(attrs)
        if tag == "meta" and fields.get("itemprop") == "channelId":
            value = fields.get("content") or ""
        elif tag == "link" and fields.get("type") == "application/rss+xml":
            query = parse_qs(urlsplit(fields.get("href") or "").query, keep_blank_values=True)
            channels = set(query.get("channel_id", []))
            if len(channels) > 1:
                raise ValueError("Ambiguous channel")
            value = next(iter(channels), "")
        else:
            return
        if re.fullmatch(r"UC[A-Za-z0-9_-]{22}", value):
            if self.channel and self.channel != value:
                raise ValueError("Ambiguous channel")
            self.channel = value


def _feed_url(url):
    p, host = _target(url)
    if host in ("youtube.com", "www.youtube.com", "m.youtube.com") and p.port in (None, 443):
        playlist = parse_qs(p.query).get("list", [""])[0]
        channel = re.fullmatch(r"/channel/([\w-]+)(?:/videos)?/?", p.path, re.ASCII)
        base = "https://www.youtube.com/feeds/videos.xml?"
        if re.fullmatch(r"[A-Za-z0-9_-]+", playlist):
            return base + "playlist_id=" + playlist
        if channel:
            return base + "channel_id=" + channel[1]
        handle = re.fullmatch(r"/(@[^/]+)(?:/videos)?/?", p.path)
        if handle:
            resolved, _, body = _fetch("https://www.youtube.com/" + handle[1])
            if _target(resolved)[1] not in ("youtube.com", "www.youtube.com", "m.youtube.com"):
                raise ValueError("Channel redirected off site")
            parser = _Channel()
            parser.feed(body.decode("utf-8-sig"))
            parser.close()
            if not parser.channel:
                raise ValueError("Missing channel identifier")
            return base + "channel_id=" + parser.channel
    return url


def _date(value):
    try:
        try:
            dt = datetime.fromisoformat(value)
        except ValueError:
            dt = parsedate_to_datetime(value)
        return (dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)).isoformat()
    except (ValueError, TypeError, OverflowError):
        return ""


def _field(node, *names):
    for name in names:
        child = node.find("{*}" + name)
        if child is not None:
            text = " ".join(child.itertext()).strip()
            if text:
                return text
    return ""


def _head(xml):
    """The tree of a feed that was cut off, and the elements that were read to their end."""
    parser = ET.XMLPullParser(("start", "end"))
    parser.feed(xml)
    root, complete = None, set()
    for event, node in parser.read_events():
        if root is None:
            root = node
        if event == "end":
            complete.add(node)
    if root is None:
        raise ValueError("Expected RSS or Atom")
    return root, complete


def discover(url):
    base, _, body = _fetch(_feed_url(url), feed=True)
    # Decode before checking declarations so alternate XML encodings cannot bypass it.
    partial = len(body) > _FEED_LIMIT
    xml = getincrementaldecoder("utf-8-sig")().decode(body, final=not partial)
    if "\x00" in xml or re.search(r"<!DOCTYPE|<!ENTITY", xml, re.I):
        raise ValueError("Unsafe XML")
    root, complete = _head(xml) if partial else (ET.fromstring(xml), None)
    base = urljoin(base, root.get("{http://www.w3.org/XML/1998/namespace}base", ""))
    rows = []
    kind = root.tag.split("}")[-1]
    if kind == "rss":
        entries = root.iterfind("{*}channel/{*}item")
    elif kind == "RDF":
        entries = root.iterfind("{*}item")
    elif kind == "feed":
        entries = root.iterfind("{*}entry")
    else:
        raise ValueError("Expected RSS or Atom")
    if len(base) > 8192:
        raise ValueError("Invalid feed base")
    has_entries = False
    for node in entries:
        if partial and node not in complete:
            continue
        has_entries = True
        link = next((a.get("href") for a in node.findall("{*}link")
                     if a.get("href") and a.get("rel", "alternate") == "alternate"), "")
        link = link or _field(node, "link")
        if not link:
            continue
        try:
            target = urljoin(base, link)
            p = urlsplit(target)
            if p.scheme == "http" and p.port in (None, 80):
                # Old feeds still print http links. Nothing is ever requested without TLS.
                target = p._replace(scheme="https", netloc=p.netloc.removesuffix(":80")).geturl()
            _target(target)
        except ValueError:
            continue
        summary = _field(node, "summary", "description", "encoded", "content")
        group = node.find("{*}group")
        if not summary and group is not None:
            summary = _field(group, "description")
        rows.append(dict(title=_plain(_field(node, "title")), url=target,
                         published=_date(_field(node, "published", "pubDate", "updated", "date")),
                         guid=_field(node, "guid", "id"), summary=_plain(summary)))
    if has_entries and not rows:
        raise ValueError("No usable feed entries")
    if partial:
        dates = [row["published"] for row in rows if row["published"]]
        # A feed that starts with its oldest entries would hide every new one.
        if len(dates) < 2 or datetime.fromisoformat(dates[0]) < datetime.fromisoformat(dates[-1]):
            raise ValueError("Response too large")
    return rows
