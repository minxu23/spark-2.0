"""Stateless HTTPS subscription preview and selected article extraction."""
from codecs import getincrementaldecoder
from collections import Counter
from concurrent.futures import Future
from contextlib import ExitStack
from .agendas import agenda
from .article_text import article as extract
from .youtube_gate import channel_gate, is_youtube, RateLimited
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
from html.parser import HTMLParser
from http.client import HTTPException, HTTPResponse
from ipaddress import ip_address, ip_network
import json
import re
import socket
import ssl
from threading import BoundedSemaphore, Thread
from time import monotonic
from urllib.parse import parse_qs, quote, urljoin, urlsplit
from xml.etree import ElementTree as ET
import zlib

_TIMEOUT = 12
# Some small sites need ten seconds for the first answer. Nobody waits for a check that takes longer than usual.
_FEED_TIMEOUT = 25
_LIMIT = 2 * 1024 * 1024
# Podcast feeds often carry every episode with full notes. Past this size only the first entries are read.
_FEED_LIMIT = 8 * 1024 * 1024
# Podcasts with decades of episodes fit. A hostile feed must not add more than this at once.
_ENTRIES = 5000
_BROWSE = "https://www.youtube.com/youtubei/v1/browse?prettyPrint=false"
# A playlist gives a hundred videos to a page.
_PAGES = 20
# A list that was read to its end is not asked for again for a day. Process memory only.
_AGAIN = 86400
_LISTS = {}
_SLOTS = BoundedSemaphore(16)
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


def _download(url, end, active, gated, hops, feed, sink=None, most=0, data=None):
    """The body as bytes. With a `sink` it goes there instead, because audio must not fill the memory."""
    limit = most if sink else _FEED_LIMIT if feed else _LIMIT

    def patience():
        # Audio may take long as a whole, but not without a sign of life.
        return min(_remaining(end), _TIMEOUT * 2) if sink else _remaining(end)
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
        # Only the page of a list is asked with a body.
        posted = "" if data is None else f"Content-Type: application/json\r\nContent-Length: {len(data)}\r\n"
        request = (f"{'GET' if data is None else 'POST'} {path} HTTP/1.1\r\nHost: {authority}\r\n{posted}"
                   "User-Agent: Spark/1.0\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n")
        # Connect directly to the validated sockaddr. Keep DNS name for TLS and Host.
        with socket.socket(family, kind, proto) as raw:
            raw.settimeout(patience())
            raw.connect(address)
            raw.settimeout(patience())
            with context.wrap_socket(raw, server_hostname=host) as stream:
                active[0] = stream
                stream.settimeout(patience())
                stream.sendall(request.encode("ascii") + (data or b""))
                with HTTPResponse(stream) as response:
                    response.begin()
                    if is_youtube(host) and response.status in (401, 403, 429):
                        raise RateLimited(f"YouTube HTTP {response.status}")
                    headers = response.headers
                    if response.status in (301, 302, 303, 307, 308):
                        location = headers.get("Location")
                        if not location or data is not None:
                            raise ValueError("Missing redirect target")
                        url = urljoin(url, location)
                        if sink and url.startswith("http://"):
                            # Counting services in front of podcasts often name the old address.
                            url = secure(url)
                        continue
                    coding = headers.get("Content-Encoding", "identity").strip().lower()
                    # Some sites compress although the request asks them not to.
                    packed = coding in ("gzip", "x-gzip") and not sink
                    if response.status != 200 or coding != "identity" and not packed:
                        raise ValueError("Unsupported HTTP response")
                    size = int(headers.get("Content-Length", "0"))
                    if size < 0 or size > limit and not feed:
                        raise ValueError("Response too large")
                    if sink:
                        size = 0
                        while size <= limit:
                            stream.settimeout(patience())
                            chunk = response.read1(65536)
                            if not chunk:
                                if response.length or not size:
                                    raise ValueError("Incomplete response")
                                return url, headers, b""
                            sink.write(chunk)
                            size += len(chunk)
                        raise ValueError("Response too large")
                    body = bytearray()
                    unpack = zlib.decompressobj(31) if packed else None
                    while len(body) <= limit:
                        stream.settimeout(_remaining(end))
                        chunk = response.read1(min(65536, limit + 1 - len(body)))
                        if not chunk:
                            if response.length or unpack and not unpack.eof:
                                raise ValueError("Incomplete response")
                            return url, headers, bytes(body)
                        # A few packed bytes can stand for gigabytes, so the limit holds for what comes out.
                        body.extend(unpack.decompress(chunk, limit + 1 - len(body)) if unpack else chunk)
                    if feed:
                        # One byte over the limit tells the caller that the rest is missing.
                        return url, headers, bytes(body)
                    raise ValueError("Response too large")
    raise ValueError("Too many redirects")


def secure(url):
    """Old feeds still print http links. Nothing is ever requested without TLS."""
    parts = urlsplit(url)
    if parts.scheme == "http" and parts.port in (None, 80):
        return parts._replace(scheme="https", netloc=parts.netloc.removesuffix(":80")).geturl()
    return url


def save(url, path, most, seconds):
    """Download one file of a podcast. The caller runs in a process of its own, which can be ended at any time.

    Return whether the server said how long the file is. Otherwise a broken connection looks like the end."""
    with open(path, "wb") as file:
        _, headers, _ = _download(secure(url), monotonic() + seconds, [None], False, 10, False, file, most)
    return bool(headers.get("Content-Length") or headers.get("Transfer-Encoding"))


def _videos(answer):
    """The videos of one page of a playlist in their order, how many rows of videos it had, and what asks for the next."""
    found, rows, next_page = [], 0, ""

    def token(value):
        if isinstance(value, dict):
            command = value.get("continuationCommand")
            if isinstance(command, dict) and isinstance(command.get("token"), str):
                return command["token"]
            value = list(value.values())
        return next(filter(None, map(token, value)), "") if isinstance(value, list) else ""

    def words(value, *path):
        for name in path:
            value = value.get(name) if isinstance(value, dict) else None
        return value if isinstance(value, str) else ""

    def walk(value):
        nonlocal rows, next_page
        if isinstance(value, dict):
            video, old = value.get("lockupViewModel"), value.get("playlistVideoRenderer")
            if isinstance(video, dict) and video.get("contentType") == "LOCKUP_CONTENT_TYPE_VIDEO":
                key = words(video, "contentId")
                title = words(video, "metadata", "lockupMetadataViewModel", "title", "content")
            elif isinstance(old, dict):
                key = words(old, "videoId")
                runs = (old.get("title") or {}).get("runs") or [{}]
                title = words(runs[0], "text") or words(old, "title", "simpleText")
            else:
                for child in value.values():
                    walk(child)
                return
            rows += 1
            if re.fullmatch(r"[A-Za-z0-9_-]{5,20}", key) and title not in ("", "[Private video]", "[Deleted video]"):
                found.append((key, title))
        elif isinstance(value, list):
            # The next page stands beside the videos. The page as a whole has a continuation of its own.
            if any(isinstance(row, dict) and ("lockupViewModel" in row or "playlistVideoRenderer" in row) for row in value):
                for row in value:
                    if isinstance(row, dict):
                        more = row.get("continuationItemRenderer") or row.get("continuationItemViewModel")
                        next_page = token(more) if more else next_page
            for child in value:
                walk(child)
    walk(answer)
    return found, rows, next_page


def playlist(key):
    """All that the page of a playlist lists, and whether that is all of it. Its feed names fifteen videos only."""
    known = _LISTS.get(key)
    # A list of thousands takes minutes at the gate, which every other check and the subtitles wait on.
    if known and monotonic() - known[0] < _AGAIN:
        return known[1], True
    videos, body = {}, {"browseId": "VL" + key}
    for page in range(_PAGES):
        try:
            body["context"] = {"client": {"clientName": "WEB", "clientVersion": "2.20260101.00.00", "hl": "en"}}
            _, _, answer = _request(_BROWSE, _TIMEOUT, True, 1, True, json.dumps(body).encode())
            if len(answer) > _FEED_LIMIT:
                raise ValueError("Response too large")
            found, rows, next_page = _videos(json.loads(answer))
        except Exception:
            # What the feed and the earlier pages named still counts. The gate has noted a refusal by now.
            break
        for video, title in found:
            videos.setdefault(video, title)
        if page and not rows or next_page and next_page == body.get("continuation"):
            break
        if not next_page:
            if videos:
                if len(_LISTS) >= 200:
                    _LISTS.pop(next(iter(_LISTS)), None)
                _LISTS[key] = monotonic(), list(videos.items())
            return list(videos.items()), bool(videos)
        body = {"continuation": next_page}
    # Broken off, or longer than Spark reads.
    return list(videos.items()), False


def _fetch(url, feed=False):
    if is_youtube(_target(url)[1]):
        return _request(url, _TIMEOUT, True, 6, feed)
    end = monotonic() + (_FEED_TIMEOUT if feed else _TIMEOUT)
    for last in (False, True):
        try:
            return _request(url, _remaining(end), False, 6, feed)
        except _EnterYouTube as redirect:
            target, hops = redirect.args
            return _request(target, _remaining(end), True, hops, feed)
        except ConnectionError:
            # A site that breaks off once often answers the next time.
            if last:
                raise


def _request(url, budget, gated, hops, feed, data=None):
    # getaddrinfo has no portable timeout. Bound abandoned resolver threads too.
    result = Future()
    active = [None]

    def run():
        try:
            # The worker retains the gate even if the caller times out.
            with resources:
                more = {} if data is None else dict(data=data)
                value = _download(url, end, active, gated, hops, feed, **more)
            result.set_result(value)
        except Exception as error:
            result.set_exception(error)


    resources = ExitStack()
    try:
        if gated:
            resources.enter_context(channel_gate())
        # Other members' checks may hold every slot for a moment. That says nothing about this source.
        if not _SLOTS.acquire(timeout=budget):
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


def _decode(body, charset):
    try:
        return body.decode(charset or "utf-8-sig", errors="replace")
    except LookupError:
        # Sites declare names such as utf8mb4. Fail this article rather than save garbled text.
        return body.decode("utf-8-sig")


# Sites answer some requests with a check instead of the article.
_CHECK = re.compile(r"完成验证后即可继续访问|请完成.{0,8}验证|verify (?:that )?you are (?:a )?human|checking your browser before"
                    r"|enable javascript and cookies to continue", re.I)


def article(url):
    """The title and the text of a page. Plain text has no title."""
    _, headers, body = _fetch(url)
    mime = headers.get_content_type()
    if mime not in ("text/html", "application/xhtml+xml", "text/plain"):
        raise ValueError("Expected HTML or text")
    source = _decode(body, headers.get_content_charset())
    title, text = ("", source.strip()) if mime == "text/plain" and "Content-Type" in headers else extract(source)
    # An empty text marks the item as failed, so it can be collected again.
    return ("", "") if len(text) < 400 and _CHECK.search(text) else (title, text)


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


def _media(node, base):
    """The addresses of the sound and of a published transcript, as far as this entry names them."""
    found = {}

    def keep(name, address):
        try:
            target = secure(urljoin(base, (address or "").strip()))
            _target(target)
        except ValueError:
            return
        if len(target) <= 2048:
            found.setdefault(name, target)
    for sound in [*node.findall("{*}enclosure"), *(link for link in node.findall("{*}link") if link.get("rel") == "enclosure")]:
        address = sound.get("url") or sound.get("href") or ""
        kind = (sound.get("type") or "").lower()
        if kind.startswith("audio/") or not kind.startswith("video/") and re.search(r"\.(?:mp3|m4a|aac|ogg|opus|wav|flac)(?:\?|$)", address, re.I):
            keep("audio", address)
    for form, kinds in (("vtt", ("text/vtt",)), ("srt", ("application/srt", "application/x-subrip", "text/srt"))):
        for text in node.findall("{*}transcript"):
            if "captions" not in found and (text.get("type") or "").split(";")[0].strip().lower() in kinds:
                keep("captions", text.get("url"))
                if "captions" in found:
                    found["form"] = form
    length = _field(node, "duration")
    if found and re.fullmatch(r"\d{1,6}(?::\d{1,2}){0,2}", length):
        seconds = 0
        for part in length.split(":"):
            seconds = seconds * 60 + int(part)
        if seconds <= 864000:
            found["duration"] = seconds
    return found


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


def meeting(url):
    """The talks of a meeting, from the page of its agenda or recordings. A playlist or a feed is read like any other."""
    if is_youtube(_target(url)[1]):
        return discover(url)
    _, headers, body = _fetch(url, feed=True)
    if headers.get_content_type() not in ("text/html", "application/xhtml+xml"):
        return discover(url)
    if len(body) > _FEED_LIMIT:
        raise ValueError("Response too large")
    talks = agenda(_decode(body, headers.get_content_charset()))
    if not talks:
        raise ValueError("No recordings in this agenda")
    return [dict(title=talk["title"], url="https://www.youtube.com/watch?v=" + talk["video"], published="", guid="", summary="",
                 track=talk["track"], number=number) for number, talk in enumerate(talks[:_ENTRIES], 1)]


def everything(url):
    """The feed of a source and, for a YouTube channel, all that it has uploaded, and whether that is all of it.

    The two are read together: a list alone gives no dates, so what the feed names keeps its own.
    """
    rows = discover(url)
    asked = _target(_feed_url(url))
    query = parse_qs(asked[0].query)
    key = query.get("playlist_id", [""])[0] or "UU" + query.get("channel_id", [""])[0][2:]
    # Any other playlist is read to its end by every check, and other sources list what they have.
    if asked[1] not in ("youtube.com", "www.youtube.com", "m.youtube.com") or not re.fullmatch(r"UU[A-Za-z0-9_-]{22}", key):
        return rows, True
    videos, complete = playlist(key)
    if not videos:
        raise ValueError("The list of the channel could not be read")
    named = {parse_qs(urlsplit(row["url"]).query).get("v", [""])[0] for row in rows}
    # None of these says "whole": a video that turns up only later is an old one of the channel, not a new one.
    return rows + [dict(title=title, url="https://www.youtube.com/watch?v=" + video, published="", guid="", summary="",
                        listed=True) for video, title in videos if video not in named], complete


def discover(url):
    feed = _feed_url(url)
    base, _, body = _fetch(feed, feed=True)
    # Decode before checking declarations so alternate XML encodings cannot bypass it.
    partial = len(body) > _FEED_LIMIT
    xml = getincrementaldecoder("utf-8-sig")().decode(body, final=not partial)
    if "\x00" in xml or re.search(r"<!DOCTYPE|<!ENTITY", xml, re.I):
        raise ValueError("Unsafe XML")
    # XML allows none of these. They get into titles by accident and must not cost the whole feed.
    xml = re.sub(r"[\x01-\x08\x0b\x0c\x0e-\x1f\ufffe\uffff]", " ", xml)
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
    home = _field(root.find("{*}channel"), "link") if kind == "rss" and root.find("{*}channel") is not None else ""
    entries = [node for node in entries if not partial or node in complete]
    if len(entries) > _ENTRIES:
        first, last = (_date(_field(entries[index], "published", "pubDate", "updated", "date")) for index in (0, -1))
        oldest_first = first and last and datetime.fromisoformat(first) < datetime.fromisoformat(last)
        entries = entries[-_ENTRIES:] if oldest_first else entries[:_ENTRIES]
    for node in entries:
        has_entries = True
        link = next((a.get("href") for a in node.findall("{*}link")
                     if a.get("href") and a.get("rel", "alternate") == "alternate"), "")
        media = _media(node, base)
        link = link or _field(node, "link")
        if not link and "audio" in media:
            media["identity"] = media["audio"]
            link = home or media["audio"]
        if not link:
            continue
        try:
            target = secure(urljoin(base, link))
            _target(target)
        except ValueError:
            continue
        summary = _field(node, "summary", "description", "encoded", "content")
        group = node.find("{*}group")
        if not summary and group is not None:
            summary = _field(group, "description")
        rows.append(dict(title=_plain(_field(node, "title")), url=target,
                         published=_date(_field(node, "published", "pubDate", "updated", "date")),
                         guid=_field(node, "guid", "id"), summary=_plain(summary), **media))
    pages = Counter(row["url"].partition("#")[0] for row in rows)
    for row in rows:
        # Some shows give every episode the address of the show. Only the sound tells these apart.
        if pages[row["url"].partition("#")[0]] > 1 and "audio" in row:
            row["identity"] = row["audio"]
    if has_entries and not rows:
        raise ValueError("No usable feed entries")
    if partial:
        dates = [row["published"] for row in rows if row["published"]]
        # A feed that starts with its oldest entries would hide every new one.
        if len(dates) < 2 or datetime.fromisoformat(dates[0]) < datetime.fromisoformat(dates[-1]):
            raise ValueError("Response too large")
    asked = _target(feed)
    key = parse_qs(asked[0].query).get("playlist_id", [""])[0]
    # A playlist may grow at its end, which its feed never shows. The uploads of a channel come newest first.
    if asked[1] in ("youtube.com", "www.youtube.com", "m.youtube.com") and key and not key.startswith("UU"):
        videos, complete = playlist(key)
        named = {parse_qs(urlsplit(row["url"]).query).get("v", [""])[0] for row in rows}
        rows += [dict(title=title, url="https://www.youtube.com/watch?v=" + video, published="", guid="", summary="",
                      listed=True) for video, title in videos if video not in named]
        if complete:
            for row in rows:
                row["whole"] = True
    return rows
