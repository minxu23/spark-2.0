"""Offline transport and parser tests."""
import gzip
from io import BytesIO
import json
import os
import tempfile
import socket
import ssl
import time
import unittest
from unittest.mock import patch

from packages.foundation import subscription_fetch as fetch


URL = "https://news.example/feed"


def answer(ip):
    return (socket.AF_INET, socket.SOCK_STREAM, 6, "", (ip, 443))


def ok(body, headers=b""):
    return BytesIO(b"HTTP/1.1 200 OK\r\n" + headers + b"\r\n" + body)


class SubscriptionFetchTests(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home))
        self.dns = self.enterContext(patch.object(fetch.socket, "getaddrinfo"))
        self.dns.return_value = [answer("8.8.8.8")]
        self.raw = self.enterContext(patch.object(fetch.socket, "socket")).return_value.__enter__.return_value
        self.context = self.enterContext(patch.object(fetch.ssl, "SSLContext"))
        self.wrap = self.context.return_value.wrap_socket
        self.stream = self.wrap.return_value.__enter__.return_value

    def test_rss_and_transport(self):
        self.stream.makefile.return_value = ok(b"""<rss><channel><item><title>A</title>
        <link>/article</link><guid>abc</guid><pubDate>Wed, 02 Oct 2002 08:00:00 GMT</pubDate>
        <description><![CDATA[<p>Hello &amp; <b>world</b></p>]]></description>
        </item><item><link>javascript:bad</link></item></channel></rss>""")
        self.assertEqual(fetch.discover(URL), [dict(title="A", url="https://news.example/article",
                         published="2002-10-02T08:00:00+00:00", guid="abc", summary="Hello & world")])
        self.dns.assert_called_once()
        self.raw.connect.assert_called_once_with(("8.8.8.8", 443))
        self.context.assert_called_once_with(ssl.PROTOCOL_TLS_CLIENT)
        self.context.return_value.load_default_certs.assert_called_once()
        self.wrap.assert_called_once_with(self.raw, server_hostname="news.example")
        self.assertIn(b"Host: news.example\r\nUser-Agent: Spark/1.0\r\n", self.stream.sendall.call_args.args[0])

    def test_invalid_feed_does_not_become_an_empty_success(self):
        self.stream.makefile.return_value = ok(b"<rss><channel><item><link>ftp://news.example/story</link></item></channel></rss>")
        with self.assertRaises(ValueError):
            fetch.discover(URL)
        self.stream.makefile.return_value = ok(b"<rss><channel/></rss>")
        self.assertEqual(fetch.discover(URL), [])

    def test_podcast_media(self):
        def item(name, link, more):
            return f"<item><title>{name}</title><guid>{name}</guid>{link}{more}</item>"
        show = "<link>https://show.example/</link>"
        self.stream.makefile.return_value = ok(("""<rss xmlns:podcast="https://podcastindex.org/namespace/1.0"><channel><link>https://show.example/home</link>"""
            + item("a", show, '<itunes:duration xmlns:itunes="i">1:02:03</itunes:duration>'
                   '<enclosure url="http://cdn.example/a.mp3" type="audio/mpeg"/>'
                   '<podcast:transcript url="/a.html" type="text/html"/><podcast:transcript url="/a.srt" type="application/srt"/>'
                   '<podcast:transcript url="/a.vtt" type="text/vtt"/>')
            + item("b", "<link>https://show.example/#b</link>", '<enclosure url="https://cdn.example/b.mp3?x=1" type=""/>')
            + item("c", "", '<enclosure url="https://cdn.example/c" type="audio/x-m4a"/>')
            + item("d", "<link>https://show.example/d</link>", '<enclosure url="https://127.0.0.1/d.mp3" type="audio/mpeg"/>')
            + item("e", "<link>https://show.example/e</link>", '<enclosure url="https://cdn.example/e.mp4" type="video/mp4"/>')
            + "</channel></rss>").encode())
        rows = [{key: value for key, value in row.items() if key in ("url", "audio", "captions", "form", "identity", "duration")} for row in fetch.discover(URL)]
        self.assertEqual(rows, [
            dict(url="https://show.example/", audio="https://cdn.example/a.mp3", captions="https://news.example/a.vtt", form="vtt",
                 duration=3723, identity="https://cdn.example/a.mp3"),
            dict(url="https://show.example/#b", audio="https://cdn.example/b.mp3?x=1", identity="https://cdn.example/b.mp3?x=1"),
            dict(url="https://show.example/home", audio="https://cdn.example/c", identity="https://cdn.example/c"),
            dict(url="https://show.example/d"), dict(url="https://show.example/e")])

    def test_audio_goes_to_a_file(self):
        path = os.path.join(os.environ["HOME"], "audio")
        moved = BytesIO(b"HTTP/1.1 302 Found\r\nLocation: http://cdn.example/a.mp3\r\n\r\n")
        self.stream.makefile.side_effect = [moved, ok(b"sound", b"Content-Length: 5\r\n")]
        self.assertTrue(fetch.save("http://count.example/a.mp3", path, 5, 60))
        with open(path, "rb") as file:
            self.assertEqual(file.read(), b"sound")
        self.assertEqual([call.kwargs["server_hostname"] for call in self.wrap.call_args_list], ["count.example", "cdn.example"])
        self.stream.makefile.side_effect = [ok(b"sound")]
        self.assertFalse(fetch.save("https://cdn.example/a.mp3", path, 5, 60))
        for body, headers in ((b"sou", b"Content-Length: 5\r\n"), (b"sounds", b""), (b"", b"")):
            with self.subTest(body):
                self.stream.makefile.side_effect = [ok(body, headers)]
                with self.assertRaises(Exception):
                    fetch.save("https://cdn.example/a.mp3", path, 5, 60)
        self.dns.return_value = [answer("169.254.169.254")]
        with self.assertRaises(ValueError):
            fetch.save("https://cdn.example/a.mp3", path, 5, 60)

    def test_http_entry_links_are_upgraded(self):
        links = {"http://news.example/a?b=1": "https://news.example/a?b=1", "http://news.example:80/c": "https://news.example/c",
                 "http://news.example:8080/d": None, "http://localhost/e": None, "http://127.0.0.1/f": None,
                 "http://a@news.example/g": None}
        self.stream.makefile.return_value = ok(("<rss><channel>" + "".join(
            f"<item><title>t</title><link>{link}</link></item>" for link in links) + "</channel></rss>").encode())
        self.assertEqual([row["url"] for row in fetch.discover(URL)], [url for url in links.values() if url])

    def test_large_feed_but_not_large_article(self):
        item = b"<item><title>t</title><link>/a</link><description>" + b"x" * 1000 + b"</description></item>"
        body = b"<rss><channel>" + item * 3000 + b"</channel></rss>"
        self.assertGreater(len(body), fetch._LIMIT)
        self.stream.makefile.return_value = ok(body)
        self.assertEqual(len(fetch.discover(URL)), 3000)
        for response in (ok(body, b"Content-Type: text/html\r\n"),
                         ok(b"", b"Content-Type: text/html\r\nContent-Length: %d\r\n" % (fetch._LIMIT + 1))):
            self.stream.makefile.return_value = response
            with self.assertRaisesRegex(ValueError, "too large"):
                fetch.article(URL)

    def test_oversized_feed_reads_only_complete_leading_entries(self):
        def feed(days):
            return ("<rss><channel><title>台</title>" + "".join(
                f"<item><title>节目{day}</title><link>/{day}</link><pubDate>2026-01-{day:02d}T00:00:00+00:00</pubDate></item>"
                for day in days) + "</channel></rss>").encode()
        newest = feed(range(28, 0, -1))
        cut = newest.index("节目20".encode()) + 1  # Inside a character of an unfinished entry.
        with patch.object(fetch, "_FEED_LIMIT", cut):
            for headers in (b"", b"Content-Length: %d\r\n" % len(newest)):
                self.stream.makefile.return_value = ok(newest, headers)
                self.assertEqual([row["title"] for row in fetch.discover(URL)], [f"节目{day}" for day in range(28, 20, -1)])
            # The new entries of an oldest-first feed would be missing without notice.
            self.stream.makefile.return_value = ok(feed(range(1, 29)))
            with self.assertRaisesRegex(ValueError, "too large"):
                fetch.discover(URL)

    def test_youtube(self):
        for path, query in [("channel/UC123/videos", "channel_id=UC123"), ("playlist?list=PL-x", "playlist_id=PL-x")]:
            self.stream.makefile.return_value = ok(b"""<feed xmlns="urn:atom" xmlns:m="urn:media">
            <entry><id>yt:1</id><title>Video</title><link rel="self" href="/self"/>
            <link href="/watch?v=1"/><m:group><m:description>Info</m:description></m:group>
            </entry></feed>""")
            self.assertEqual(fetch.discover("https://youtube.com/" + path), [
                dict(title="Video", url="https://www.youtube.com/watch?v=1", guid="yt:1",
                     published="", summary="Info")])
            self.assertTrue(any(("/feeds/videos.xml?" + query).encode() in call.args[0] for call in self.stream.sendall.call_args_list))

    def test_all_of_a_channel_is_its_feed_and_its_uploads(self):
        channel = "UC" + "a" * 22
        feed = [dict(title="One", url="https://www.youtube.com/watch?v=video1", published="2026-01-01", guid="1", summary="")]
        with patch.object(fetch, "discover", return_value=list(feed)), \
             patch.object(fetch, "playlist", return_value=([("video1", "One"), ("video2", "Two")], True)) as listed:
            rows, complete = fetch.everything("https://www.youtube.com/channel/" + channel)
        listed.assert_called_once_with("UU" + "a" * 22)
        self.assertEqual([(r["url"][-6:], r["published"], r.get("listed", False), "whole" in r) for r in rows],
                         [("video1", "2026-01-01", False, False), ("video2", "", True, False)])
        self.assertTrue(complete)
        # Nothing read of the list is a failure, and other sources have nothing more to ask for.
        with patch.object(fetch, "discover", return_value=list(feed)), patch.object(fetch, "playlist", return_value=([], False)):
            with self.assertRaises(ValueError):
                fetch.everything("https://www.youtube.com/channel/" + channel)
        for url in ("https://www.youtube.com/playlist?list=PL-x", "https://feeds.example.invalid/show"):
            with patch.object(fetch, "discover", return_value=list(feed)), patch.object(fetch, "playlist") as listed:
                self.assertEqual(fetch.everything(url), (feed, True))
            listed.assert_not_called()

    def test_a_playlist_is_read_to_its_end(self):
        def row(key, title="T"):
            return {"lockupViewModel": {"contentType": "LOCKUP_CONTENT_TYPE_VIDEO", "contentId": key,
                                        "metadata": {"lockupMetadataViewModel": {"title": {"content": title}}}}}
        more = {"continuationItemRenderer": {"continuationEndpoint": {"continuationCommand": {"token": "t"}}}}
        pages = [{"contents": [row("video1"), row("video2"), more]}, {"contents": [row("video3"), row("gone1", "[Deleted video]")]}]
        feed = (b'<feed xmlns="urn:atom"><entry><id>yt:1</id><title>One</title>'
                b'<link href="/watch?v=video1"/></entry></feed>')
        self.stream.makefile.side_effect = [ok(feed), *(ok(json.dumps(page).encode()) for page in pages)]
        fetch._LISTS.clear()
        with patch("packages.foundation.youtube_gate.time.sleep"):
            rows = fetch.discover("https://youtube.com/playlist?list=PL-x")
        self.assertEqual([(r["url"][-6:], r.get("listed", False), r["whole"]) for r in rows],
                         [("video1", False, True), ("video2", True, True), ("video3", True, True)])
        sent = self.stream.sendall.call_args.args[0]
        self.assertTrue(sent.startswith(b"POST /youtubei/v1/browse"))
        self.assertIn(b'"continuation": "t"', sent)
        # The same day the list is not asked for again.
        self.stream.makefile.side_effect = [ok(feed)]
        with patch("packages.foundation.youtube_gate.time.sleep"):
            self.assertEqual(fetch.discover("https://youtube.com/playlist?list=PL-x"), rows)
        # A refusal by YouTube leaves what the feed named.
        fetch._LISTS.clear()
        self.stream.makefile.side_effect = [ok(feed), BytesIO(b"HTTP/1.1 429 Too Many\r\n\r\n")]
        with patch("packages.foundation.youtube_gate.time.sleep"):
            self.assertEqual(len(fetch.discover("https://youtube.com/playlist?list=PL-x")), 1)
        # A page that cannot be read leaves what the feed and the earlier pages named, and the list is not whole.
        fetch._LISTS.clear()
        self.stream.makefile.side_effect = [ok(feed), ok(json.dumps(pages[0]).encode()), ok(b"<html>")]
        with patch("packages.foundation.youtube_gate.time.sleep"):
            rows = fetch.discover("https://youtube.com/playlist?list=PL-x")
        self.assertEqual(len(rows), 2)
        self.assertFalse(any("whole" in r for r in rows))

    def test_handle_uses_only_canonical_feed(self):
        channel = "UC" + "x"*22
        self.stream.makefile.side_effect = [
            ok(f'<link type="application/rss+xml" href="https://other.example/?channel_id={channel}">'.encode()),
            ok(b"<feed/>"), ok(b"<html></html>")]
        self.assertEqual(fetch.discover("https://youtube.com/@demo/videos"), [])
        self.assertIn(("GET /feeds/videos.xml?channel_id=" + channel).encode(), self.stream.sendall.call_args.args[0])
        self.assertEqual(self.wrap.call_args.kwargs["server_hostname"], "www.youtube.com")
        with self.assertRaises(ValueError):
            fetch.discover("https://youtube.com/@demo")

    def test_ambiguous_channel_is_never_fetched(self):
        first, second = "UC" + "x"*22, "UC" + "y"*22
        self.stream.makefile.return_value = ok(
            f'<link type="application/rss+xml" href="?channel_id={first}&amp;channel_id={second}">'.encode())
        with self.assertRaisesRegex(ValueError, "Ambiguous channel"):
            fetch.discover("https://youtube.com/@demo")
        self.assertEqual(self.stream.sendall.call_count, 1)

    def test_article_redirect(self):
        self.stream.makefile.side_effect = [
            BytesIO(b"HTTP/1.1 302 Found\r\nLocation: https://other.example/a\r\n\r\n"),
            ok(b"<script>bad</script><p>First</p><p>Second</p>", b"Content-Type: text/html\r\n")]
        self.assertEqual(fetch.article(URL)[1], "First\n\nSecond")
        self.assertEqual(self.wrap.call_args.kwargs["server_hostname"], "other.example")

    def test_article_keeps_paragraphs(self):
        self.stream.makefile.return_value = ok("""<html><head><title>x</title></head><body><nav><p>menu</p></nav>
          <div><div><h1>Title</h1></div><p>One line
            wrapped <b>in</b> source.</p><p>First<br>second</p>
          <p></p>Loose<br><br>text<ul><li>a</li> <li><p>b</p></li></ul>
          <table><tr><td>1</td><td>2</td></tr><tr><td>3</td></tr></table><pre>x = 1
y = 2</pre><script>bad</script></div></body></html>""".encode(), b"Content-Type: text/html\r\n")
        self.assertEqual(fetch.article(URL)[1].split("\n\n"), [
            "Title", "One line wrapped in source.", "First\nsecond", "Loose", "text", "a", "b", "1 2\n3", "x = 1\ny = 2"])

    def test_verification_page_is_not_an_article(self):
        for text in ("环境异常</p><p>当前环境异常，完成验证后即可继续访问。</p><p>去验证", "Verify you are human by completing the action below."):
            self.stream.makefile.return_value = ok(f"<p>{text}</p>".encode(), b"Content-Type: text/html; charset=utf-8\r\n")
            self.assertEqual(fetch.article(URL)[1], "")
        story = "<p>" + "网站提示用户完成验证后即可继续访问，这是一篇讨论验证页的文章。" * 20 + "</p>"
        self.stream.makefile.return_value = ok(story.encode(), b"Content-Type: text/html; charset=utf-8\r\n")
        self.assertIn("讨论验证页", fetch.article(URL)[1])

    def test_unknown_charset_affects_only_garbled_articles(self):
        headers = b"Content-Type: text/html; charset=utf8mb4\r\n"
        self.stream.makefile.return_value = ok("<p>正文</p>".encode(), headers)
        self.assertEqual(fetch.article(URL)[1], "正文")
        self.stream.makefile.return_value = ok("<p>正文</p>".encode("gbk"), headers)
        with self.assertRaises(ValueError):
            fetch.article(URL)

    def test_private_redirect(self):
        self.dns.side_effect = [[answer("8.8.8.8")], [answer("8.8.8.8"), answer("10.0.0.1")]]
        self.stream.makefile.return_value = BytesIO(b"HTTP/1.1 301 Moved\r\nLocation: /next\r\n\r\n")
        with self.assertRaises(ValueError):
            fetch.article(URL)
        self.raw.connect.assert_called_once()

    def test_invalid(self):
        for url in ["http://news.example", "https://a@news.example", "https://localhost",
                    "https://127.0.0.1", "https://[::1]", "https://[::ffff:127.0.0.1]",
                    "https://169.254.169.254", "https://[64:ff9b::7f00:1]"]:
            with self.subTest(url=url), self.assertRaises(ValueError):
                fetch.article(url)
        self.dns.assert_not_called()

    def test_limits(self):
        for response in [ok(b"x"*33), ok(b"", b"Content-Length: 33\r\n"),
                         ok(b"<!DOCTYPE rss><rss/>"), ok(b"", b"Content-Encoding: gzip\r\n")]:
            self.stream.makefile.return_value = response
            with patch.object(fetch, "_FEED_LIMIT", 32), self.assertRaises(ValueError):
                fetch.discover(URL)

    def test_compressed_answers(self):
        body = b"<rss><channel><item><title>A</title><link>/a</link></item></channel></rss>"
        packed, headers = gzip.compress(body), b"Content-Encoding: gzip\r\n"
        self.stream.makefile.return_value = ok(packed, headers)
        self.assertEqual([row["title"] for row in fetch.discover(URL)], ["A"])
        self.stream.makefile.return_value = ok(packed[:-12], headers)
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            fetch.discover(URL)
        # A small answer that unpacks to far more than the limit.
        self.stream.makefile.return_value = ok(gzip.compress(b"x" * (fetch._LIMIT * 20)), b"Content-Type: text/html\r\n" + headers)
        with self.assertRaisesRegex(ValueError, "too large"):
            fetch.article(URL)

    def test_control_characters_do_not_cost_the_feed(self):
        self.stream.makefile.return_value = ok(b"<rss><channel><item><title>A\x0bB</title><link>/a</link></item></channel></rss>")
        self.assertEqual([row["title"] for row in fetch.discover(URL)], ["A B"])

    def test_broken_connection_is_tried_once_more(self):
        body = b"<rss><channel><item><title>A</title><link>/a</link></item></channel></rss>"
        self.stream.makefile.return_value = ok(body)
        self.raw.connect.side_effect = [ConnectionResetError, None]
        self.assertEqual(len(fetch.discover(URL)), 1)
        self.raw.connect.side_effect = ConnectionResetError
        self.raw.connect.reset_mock()
        with self.assertRaises(ConnectionResetError):
            fetch.discover(URL)
        self.assertEqual(self.raw.connect.call_count, 2)

    def test_dns_timeout(self):
        def slow(*args, **kwargs):
            time.sleep(.05)
            return [answer("8.8.8.8")]
        self.dns.side_effect = slow
        with patch.object(fetch, "_TIMEOUT", .01), self.assertRaises(TimeoutError):
            fetch.article(URL)
        time.sleep(.07)
        self.raw.connect.assert_not_called()
