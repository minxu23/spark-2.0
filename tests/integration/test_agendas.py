"""Web pages that list the recordings of a meeting. The pages are invented, their structure is that of real ones."""
import unittest
from unittest.mock import patch
from email.message import Message

from packages.foundation import subscription_fetch
from packages.foundation.agendas import agenda


def key(number):
    return f"video{number:06}"


def link(number, words="Video"):
    return f'<a href="https://www.youtube.com/watch?v={key(number)}" target="_blank">{words}</a>'


def found(page):
    return [(talk["video"], talk["title"], talk["track"]) for talk in agenda(page)]


TABLES = f"""<html><head><title>x</title><script>var a = "<h2>no</h2>"</script></head><body>
<a class="button" href="https://www.youtube.com/watch?v={key(99)}">Watch the trailer</a>
<figure><table><tbody><tr><td>电网</td><td><a href="#grid">[Jump]</a> <a href="https://www.youtube.com/playlist?list=PL123456789012">[Playlist]</a></td></tr></tbody></table></figure>
<h2 class="wp-block-heading"><a id="grid"></a>电网 &amp; 储能 (Date/time order)</h2>
<figure><table><thead><tr><th>Title</th><th>Speaker(s)</th><th>Video</th></tr></thead><tbody>
<tr><td>Grids for <em>all</em></td><td>甲 (某所 &#8211; 所长)<br>乙</td><td>{link(1)}</td><td><a href="https://drive.example/1">Slides</a></td></tr>
<tr><td>还没有录像</td><td>丙</td><td></td></tr>
<tr><td>储能</td><td>丁</td><td>{link(2)}</td></tr></tbody></table></figure>
<h2><a id="water"></a>排水 (Alphabetical order)</h2>
<table><tr><th>Title</th><th>Paper</th><th>Video</th></tr>
<tr><td>河道</td><td><a href="https://paper.example">Paper</a></td><td>{link(3)}</td></tr>
<tr><td>河道，获奖</td><td></td><td>{link(3)}</td></tr>
<tr><td>泵站</td><td></td><td>{link(4)}</td></tr></table>
<footer>{link(98)}</footer></body></html>"""

TABS = f"""<div class="ls-day"><a class="ls-btn" href="https://www.youtube.com/live/{key(97)}">Morning</a></div>
<div class="agenda-tabs"><div class="agenda-tab active">Atlas - Saturday</div><div class="agenda-tab">Atlas - Sunday</div></div>
<div class="resource-container active" id="agenda-track-0"><div class="timeline">
 <div class="session-header"><div class="session-time">9:30 AM</div><div class="session-title">Session 1: 城市</div></div>
 <div class="event keynote"><div class="event-time">9:30 AM</div><div class="event-content"><div class="event-title">Opening Keynote</div>
  <div class="speaker"><div class="speaker-header"><div class="speaker-name">甲</div></div><div class="event-title-2">城市与水 {link(1, "[Video]")}</div></div>
  <div class="speaker"><div class="speaker-header"><div class="speaker-name">乙</div></div><div>{link(2, "[Video]")}</div></div></div></div>
 <div class="event"><div class="event-content"><div class="event-title">圆桌：树荫 {link(3, "[Video]")}</div><div class="moderator">Panelists: 丙</div></div></div>
 <div class="event"><div class="event-content"><div class="event-title">工作坊</div><div><a href="https://youtu.be/{key(4)}?t=3">[Video]</a></div></div></div>
</div></div>
<div class="resource-container" id="agenda-track-1"><div class="session-block-wrap"><div class="session-header"><div class="session-title">Session 1: 夜间</div></div>
 <div class="event"><div class="event-content"><div class="event-title-2">灯光 {link(5, "[Video]")}</div></div></div></div></div>"""


class Agendas(unittest.TestCase):
    def test_tables_below_headings(self):
        self.assertEqual(found(TABLES), [(key(1), "Grids for all", "电网 & 储能"), (key(2), "储能", "电网 & 储能"), (key(3), "河道", "排水"), (key(4), "泵站", "排水")])

    def test_tabs(self):
        day = "Atlas - Saturday"
        self.assertEqual(found(TABS), [(key(1), "城市与水", day), (key(2), "Opening Keynote · 乙", day), (key(3), "圆桌：树荫", day),
                                       (key(4), "工作坊", day), (key(5), "灯光", "Atlas - Sunday")])

    def test_lists(self):
        page = f"<h2>第一天</h2><ul><li>开场 {link(1)}</li><li>{link(2, '水的故事')}</li></ul><h2>第二天</h2><p>闭幕 {link(3)}</p><p>答谢 {link(4)}</p>"
        self.assertEqual(found(page), [(key(1), "开场", "第一天"), (key(2), "水的故事", "第一天"), (key(3), "闭幕", "第二天"), (key(4), "答谢", "第二天")])
        # Each heading names one talk, so there are no tracks.
        page = f"<h2>开场</h2>{link(1)}<h2>闭幕</h2><iframe src='https://www.youtube.com/embed/{key(2)}?rel=0'></iframe>"
        self.assertEqual(found(page), [(key(1), "开场", ""), (key(2), "闭幕", "")])
        page = f"<h2>第一天</h2><h3>开场</h3>{link(1)}<h3>水</h3>{link(2)}<h2>第二天</h2><h3>光</h3>{link(3)}<h3>闭幕</h3>{link(4)}"
        self.assertEqual(found(page), [(key(1), "开场", "第一天"), (key(2), "水", "第一天"), (key(3), "光", "第二天"), (key(4), "闭幕", "第二天")])

    def test_broken_pages(self):
        self.assertEqual(found("<div <<a b='"), [])
        self.assertEqual(found(""), [])
        self.assertEqual(found("<a href='https://evil.example/watch?v=video000001'>x</a><a href='https://www.youtube.com/watch?v=video0000012345'>x</a>"), [])
        self.assertEqual(len(found("<div>" * 20000 + link(1, "话题"))), 1)

    def test_fetched(self):
        headers = Message()
        headers["Content-Type"] = "text/html; charset=utf-8"
        with patch.object(subscription_fetch, "_fetch", return_value=("https://meeting.example/", headers, TABLES.encode())):
            rows = subscription_fetch.meeting("https://meeting.example/")
            self.assertEqual([(row["track"], row["number"]) for row in rows], [("电网 & 储能", 1), ("电网 & 储能", 2), ("排水", 3), ("排水", 4)])
            self.assertEqual(rows[0]["url"], "https://www.youtube.com/watch?v=" + key(1))
        with patch.object(subscription_fetch, "_fetch", return_value=("https://meeting.example/", headers, b"<p>soon</p>")):
            self.assertRaises(ValueError, subscription_fetch.meeting, "https://meeting.example/")
        with patch.object(subscription_fetch, "discover", return_value=[]) as feed:
            subscription_fetch.meeting("https://www.youtube.com/playlist?list=PL123456789012")
            feed.assert_called_once()


if __name__ == "__main__":
    unittest.main()
