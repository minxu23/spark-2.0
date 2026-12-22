"""Short pages with the structure of real articles that were clipped badly, and what must be kept or left out.

`[[420]]` stands for 420 characters of running text, a different one each time, and `[[=152]]` for one that is the same each time.
"""
import re

_WORDS = ("the grid operator published new rules for data centers and asked every region to compare its records "
          "before winter while engineers measured how much power the older halls really used").split()


def fill(page):
    count = 0

    def text(found):
        nonlocal count
        count += 0 if found[1] else 1
        size, seed = int(found[2]), 0 if found[1] else count
        words = [f"Part{seed}"]
        while len(" ".join(words)) < size:
            words.append(_WORDS[(len(words) * (seed + 1) + seed) % len(_WORDS)])
        return " ".join(words)[:size - 1].rstrip() + "."
    return re.sub(r"\[\[(=?)(\d+)\]\]", text, page).replace("[[JS]]", "<script>" + "var a = 'x y z. ';" * 1200 + "</script>")


THREE = "<p>[[420]]</p><p>[[450]]</p><p>[[400]]</p>"
# Name: page, title, texts to keep, texts to leave out.
PAGES = {
    "paywall": (f"""<main><article class="post"><div class="entry-content"><h1>Story title</h1><div class="content-wrapper"><p>[[220]]</p>
        <p>[[310]]</p></div><section class="paywall-content decoder-paywall"><div class="paywall__fade" aria-hidden="true"></div><div class="content">
        <div class="pw-offer pw-offer--plus not-prose"><h2>Keep reading with PLUS</h2><ul><li><span>Finish this article and get full access</span></li>
        </ul><p>Already a subscriber? <a href="/sign-in/">Sign in</a></p></div></div></section></div></article></main>""",
                "Story title", ["Part1", "Part2", "其余部分需要订阅"], ["Keep reading"]),
    "short paywall": ("""<main><article class="post"><h1>Story title</h1><div class="entry-content"><p>[[320]]</p><p>[[220]]</p>
        <section class="paywall-content"><h2>Keep reading with PLUS</h2><p>[[209]]</p><a href="/sign-in/">Sign in</a></section><p>[[224]]</p></div></article></main>""",
                      "Story title", ["Part1", "Part2", "其余部分需要订阅"], []),
    "paywall and sidebar": ("""<div><main><article class="post"><div class="entry-content"><h1>Story title</h1><p>[[259]]</p><p>[[167]]</p>
        <section class="paywall-content"><p>THE PLUS</p><h2>Keep reading with PLUS</h2><ul><li>[[78]]</li></ul><p>[[72]]</p></section></div></article></main>
        <aside><p>[[72]]</p></aside><div class="card"><ul><li>[[96]]</li><li>[[124]]</li></ul><p>[[71]]</p></div></div>""",
                            "Story title", ["Part1", "Part2", "其余部分需要订阅"], ["Keep reading"]),
    "card section": (f"""<main><section><h1>Story title</h1><a class="button" href="/paper"><div>Read the paper</div></a><label role="button">Share</label></section>
        <section><div>{THREE}</div></section><section class="grey"><div class="inner"><div><div class="header"><h2>Related posts</h2></div></div>
        <div class="news-group"><div><article class="card"><a aria-hidden="true" href="/b/1"></a><h3>A model for the better understanding of genomes everywhere</h3>
        <time>June 2025</time><a href="/b/1"><div>Learn more</div></a></article></div><div><article class="card"><h3>Other story two</h3>
        <a href="/b/2"><div>Learn more</div></a></article></div></div></div></section></main>""",
                     "Story title", ["Part3", "Read the paper"], ["Related posts", "genomes", "Other story", "Learn more"]),
    "labels": (f"""<article><h1>Story title</h1><aside><address>Pat Example</address><div><a href="https://www.google.com/preferences">Prefer the Example on Google</a></div></aside>
        {THREE}<p class="button-wrapper"><a class="button" href="/subscribe"><span>Subscribe to Example Frontier</span></a></p>
        <p>Here's a preview of a related post that shares tags with this one.</p><blockquote><p>Other post headline?</p><p>[[330]]</p>
        <a href="/o">Continue reading...</a></blockquote><div class="topics"><h5>Related Topics:</h5><ul class="related__topics"><li><a href="/t">Topic one</a></li></ul></div>
        </article>""", "Story title", ["Part3", "Pat Example"], ["Prefer the", "Subscribe to", "preview of", "Related Topics", "Topic one"]),
    "words of a button in the text": ("""<article><h1>Story title</h1><p>[[420]]</p><p><em>Be sure to <a href="/s">subscribe to them</a> if you like it, or <a href="/m">learn more</a> about the show.</em></p>
        <h2>Subscribe to events</h2><p>[[310]]</p><ol><li><a href="/u">Subscribe to the updates channel</a></li><li>Wait</li></ol><p>[[300]]</p></article>""",
                                      "Story title", ["Part3", "subscribe to them", "learn more", "Subscribe to events", "Subscribe to the updates channel"], []),
    "buttons beside the text": (f"""<article><h1>Story title</h1>{THREE}<a class="btn" href="/m">Learn more</a><p>[[300]]</p><span>Advertisement</span><p>[[320]]</p></article>""",
                                "Story title", ["Part3", "Part5"], ["Learn more", "Advertisement"]),
    "cards without links": (f"""<main><section><h1>Story title</h1><div>{THREE}</div></section><section><div><h2>Related posts</h2></div>
        <div class="news-group"><article class="card"><a aria-hidden="true" href="/b/1"></a><h3>A model for the better understanding of genomes everywhere</h3>
        <div class="meta__cta"><a href="/b/1"><div>Learn more</div></a></div></article><article class="card"><h3>Other story two</h3>
        <div class="meta__cta"><a href="/b/2"><div>Learn more</div></a></div></article></div></section></main>""",
                            "Story title", ["Part3"], ["Related posts", "genomes", "Other story"]),
    "heading outside the text": (f"""<title>Story title is now here - Example</title><meta property="og:title" content="Story title is now here - Example">
        <section class="hero"><h1>Story title is now here</h1></section><section class="single-content"><div class="post-content">{THREE}</div></section>""",
                                 "Story title is now here", ["Part3"], []),
    "link in a link": (f"""<article><h1>Story title</h1><div class="body">{THREE}<div data-component-name="DigestPostEmbed"><a href="/o"><div><div><h4>Other story</h4>
        <div><div><a href="/pat">Pat Example</a>, and others</div><div>·</div><div>Nov 13</div></div></div></div></a></div><p>[[300]]</p></div></article>""",
                       "Story title", ["Part3", "Part4"], ["Other story", "Nov 13", "·"]),
    "title with the site": (f"""<title>Story title of some length | Example Capital</title><meta property="og:title" content="Story title of some length | Example Capital">
        <article><h1>Story title of some length</h1>{THREE}</article>""", "Story title of some length", ["Part3"], []),
    "nested cards": (f"""<article><h1>Story title</h1>{THREE}<div class="news-group"><h2>Related posts</h2><div><article class="card"><h3>Other story one</h3>
        <a href="/b"><div>Other story</div><div>Learn more</div></a></article></div></div></article>""", "Story title", ["Part3"], ["Related posts", "Other story"]),
    "scripts": (f"""<div class="site"><div class="single-post comments-open"><h1>Story title</h1>{THREE}</div></div>[[JS]]""",
                "Story title", ["Part1", "Part2", "Part3"], ["var a"]),
    "short with scripts": ("""<div class="site"><div class="post-content social-story"><h1>Story title</h1><p>[[180]]</p><p>[[190]]</p></div>
        <p>[[60]]</p></div>[[JS]]""", "Story title", ["Part1", "Part2"], []),
    "cards and signup": (f"""<main><section><h1>Story title</h1></section><div>{THREE}{THREE}</div><div><div class="ssr-variant">
        <a class="framer-x" href="./other-1"><div><img src="https://img.example.org/1.webp"></div><div><p>News</p></div><div><p>Partnering with other 1</p></div>
        <div><p>By Some Person</p></div><div><p>Read</p></div></a></div></div><div style="width:100%;display:none"><div><p>Join our mailing list</p>
        <h2>[[48]]</h2></div></div></main>[[JS]]""", "Story title", ["Part1", "Part6"], ["Partnering", "Join our"]),
    "button link": (f"""<main><div class="cover"><h1>Story title</h1><div class="button-group"><div class="button-group__buttons">
        <a class="button button--primary" href="https://papers.example.org/v1"><div class="button__label">Read the paper</div></a>
        <a class="button" href="/join"><div>Subscribe now</div></a></div></div></div>{THREE}</main>""",
                    "Story title", ["Read the paper", "Part3"], ["Subscribe now"]),
    "site name": ("""<div><div id="smallhead"><h1><a href="/">My Weblog Name</a></h1></div><div class="entry entryPage"><div class="beat-row1">
        <a href="/r">Release</a> <a href="https://example.org/r">tool 0.5</a></div><div class="beat-note"><p>[[250]]</p><p>[[300]]</p></div></div></div>""",
                  "Release: tool 0.5", ["tool 0.5", "Part2"], ["My Weblog"]),
    "byline": (f"""<article><h1>Story title</h1><aside><div><address><a href="/profile/x">Pat Example</a></address><details><summary>Sat 28 Nov 2026</summary>
        </details></div></aside>{THREE}</article>""", "Story title", ["Pat Example", "28 Nov"], []),
    "code": (f"""<article><h1>Story title</h1>{THREE}<pre><code>client = Tool(
    base="x",
)
</code></pre></article>""", "Story title", ['client = Tool(\n    base="x",\n)'], []),
    "ordered list": (f"""<article><h1>Story title</h1>{THREE}<ol><li><p>First step here</p></li><li>Second step here<ul><li>Nested point</li></ul></li>
        <li>Third step here</li></ol></article>""", "Story title", ["1. First step", "2. Second step", "Nested point", "3. Third step"], []),
    "menu": (f"""<div class="content"><div class="links-bar"><div class="links-bar-link dropdown">Blogroll</div><div class="dropdown-content"><ul>
        {"".join(f'<li><a href="https://blog{i}.example.org/">Friend blog {i}</a></li>' for i in range(40))}</ul></div><div class="dropdown-content"><ul>
        {"".join(f'<li><a href="/2025/{i}/">Month {i} 2025</a> ({i})</li>' for i in range(1, 13))}</ul></div></div><h2>Story title</h2>{THREE}</div>""",
             "Story title", ["Part1", "Part3"], ["Blogroll", "Friend blog", "Month 2"]),
    "same text twice": (f"""<main><section><h1>Story title</h1><div class="hidden-a"><p>[[=152]]</p></div><div class="hidden-b"><p>[[=152]]</p></div></section>
        <div>{THREE}</div></main>""", "Story title", ["Part0", "Part1"], []),
    "embedded card": (f"""<article class="post"><h1>Story title</h1><div class="body markup">{THREE}<div data-component-name="DigestPostEmbed">
        <a href="https://example.org/p/o"><h4>Other post headline</h4></a><div><a href="/@a">Some Person</a></div><a href="https://example.org/p/o">Read full story</a>
        </div><p>[[300]]</p></div></article>""", "Story title", ["Part4"], ["Other post", "Read full story", "Some Person"]),
    "related cards": (f"""<main><h1>Story title</h1>{THREE}<div class="news-group"><h2>Related posts</h2><div class="grid"><div><article class="card">
        <h3>Other story one</h3><time>November 2025</time><a href="/b/1"><div>Learn more</div></a></article></div><div><article class="card"><h3>Other story two</h3>
        <a href="/b/2"><div>Learn more</div></a></article></div></div></div></main>""", "Story title", ["Part3"], ["Related posts", "Other story", "Learn more"]),
    "sponsors": (f"""<main><article class="article"><h1>Story title</h1><div class="article__data">{THREE}{THREE}</div><div class="widget prsp nocontent">
        <h3>Related Sponsors</h3><ul><li><h4><a href="https://example.org/v">Sponsor webinar one</a></h4><p>[[257]]</p></li></ul></div></article></main>""",
                 "Story title", ["Part6"], ["Sponsor", "Part7"]),
    "actions": (f"""<article class="post"><div class="entry-content"><h1>Story title</h1><div>{THREE}</div><div class="feed-actions not-prose">
        <a href="/c">Comment</a><a href="/l">Copy link</a><a href="/s">Share</a></div><div class="feed-thread not-prose"><div><span>Earlier coverage</span>
        <a href="/older"><time>May 30, 2026</time> <strong>Older story headline goes here and runs on for a while</strong></a></div></div></div></article>""",
                "Story title", ["Part3"], ["Copy link", "Older story"]),
    "topics": (f"""<article><h1>Story title</h1><div><div>{THREE}</div><div class="dcr-s"><div>Explore more on these topics</div><div><ul>
        {"".join(f'<li><a href="/t/{i}">Topic-{i}-with-a-long-name</a></li>' for i in range(4))}</ul></div><div><div>Share</div>
        <div><a href="https://s.example.org/">Reuse this content</a></div></div></div></div></article>""", "Story title", ["Part3"], ["Topic-", "Reuse this"]),
    "rich link": (f"""<article><h1>Story title</h1><div>{THREE}<figure data-spacefinder-role="richLink"><div><a href="https://example.org/other">
        <div>Other story headline here</div><div>Read more</div></a></div></figure><p>[[300]]</p></div></article>""", "Story title", ["Part4"], ["Other story"]),
    "author box": (f"""<article><h1>Story title</h1><div>{THREE}<div class="aii-author"><div><div>About the author</div><a href="/author/x/">Pat Example</a>
        <p>[[186]]</p></div></div></div></article>""", "Story title", ["Part3"], ["About the author", "Part4"]),
    "preview": (f"""<main><article><h1>Story title</h1><section>{THREE}{THREE}</section><blockquote><p>Other post headline?</p><p>[[330]]</p>
        <a href="/o">Continue reading...</a></blockquote></article></main>""", "Story title", ["Part6"], ["Other post", "Part7"]),
    "quotes and link cards": (f"""<article><h1>Story title</h1>{THREE}<blockquote><p>[[200]]</p><p><a href="/source">The speech</a></p></blockquote>
        <a href="https://example.org/tool"><h3>A useful tool</h3><p>It converts tables.</p></a><p>[[300]]</p></article>""",
                              "Story title", ["Part4", "The speech", "A useful tool", "It converts tables", "Part5"], []),
}


def document(name):
    title = PAGES[name][1]
    return (f"<!DOCTYPE html><html><head><meta charset='utf-8'><title>{title}</title></head><body>" + fill(PAGES[name][0]) + "</body></html>")
