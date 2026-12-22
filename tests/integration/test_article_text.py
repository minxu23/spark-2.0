"""Main text extraction from synthetic pages. No network."""
import time
import unittest

from article_pages import PAGES, document, fill
from packages.foundation.article_text import article, article_text

ONE = "电网公司在十一月公布了新的并网规则，要求所有新建的数据中心提前两年提交负载预测。"
TWO = "研究人员比较了三个地区的记录，发现实际用电量比最初的估计低了大约百分之十五。"
THREE = "报告最后建议，每个季度重新核对一次预测，并把结果向公众公开，方便其他地区参考。"
BODY = [ONE, TWO, THREE]


def paragraphs(source):
    return article_text(source).split("\n\n")


def tags(texts, tag="p"):
    return "".join(f"<{tag}>{text}</{tag}>" for text in texts)


class ArticleTextTests(unittest.TestCase):
    def test_clutter_around_and_inside_the_article(self):
        page = f"""<body class="has-sidebar ads-enabled"><div class="top-menu"><a href="/">首页</a><a href="/n">新闻</a></div>
        <div class="wrap"><div class="col"><h1>新的并网规则</h1><p>{ONE}</p>
          <div class="ad-slot"><p>广告</p><a href="/buy">限时优惠，立即购买</a></div>
          <p>{TWO}</p><p>ADVERTISEMENT</p><div class="social-share"><a href="/w">微博</a> <a href="/x">微信</a></div><p>{THREE}</p>
          <div><h3>相关阅读</h3><ul><li><a href="/1">另一篇文章的标题</a></li><li><a href="/2">还有一篇文章的标题</a></li></ul></div>
        </div><div id="comments">{tags(["读者的看法很长，也有完整的句子，而且比正文还要多得多。" * 3] * 9)}</div>
        <div class="sidebar"><p>订阅我们的每日邮件，获取最新消息。</p></div></div><div class="footer">版权所有</div></body>"""
        self.assertEqual(paragraphs(page), ["新的并网规则"] + BODY)

    def test_marked_article_wins_over_the_rest_of_the_page(self):
        page = f"""<main><article class="post"><h1>标题</h1>{tags(BODY)}</article>
        <article class="card"><a href="/2"><h3>别的文章</h3></a><p>别的文章的摘要，只有一句话。</p></article></main>"""
        self.assertEqual(paragraphs(page), ["标题"] + BODY)

    def test_text_is_kept_when_names_mislead(self):
        long = BODY * 3
        for page in (f'<article class="post category-ads comments-open">{tags(long)}</article>',
                     f'<div class="sponsored">{tags(long)}</div>',
                     f'<div id="comments">{tags(long)}</div>',
                     f'<form class="signup">{tags(long)}</form>',
                     f'<div>{tags(long[:4])}</div><div class="promo">{tags(long[4:])}</div>',
                     f'<div class="part">{tags(long[:7])}</div><div class="part">{tags(long[7:])}</div>',
                     f'<div class="entry-content">{tags(long[:7])}</div><div class="entry-content">{tags(long[7:])}</div>'):
            with self.subTest(page=page[:40]):
                self.assertEqual(paragraphs(page), long)

    def test_sections_code_and_sources_are_kept(self):
        page = f"""<article>{tags(BODY)}<h2 id="advertising">广告收入</h2><section id="related-work"><h2>相关工作</h2>{tags(BODY[:1])}</section>
        <pre><span class="comment"># note</span>
<div class="share">x = 1</div></pre><h2>参考资料</h2><ul><li><a href="/a">论文甲</a></li><li><a href="/b">论文乙</a></li><li><a href="/c">论文丙</a></li></ul></article>"""
        self.assertEqual(paragraphs(page), BODY + ["广告收入", "相关工作", ONE, "# note", "x = 1", "参考资料", "论文甲\n论文乙\n论文丙"])

    def test_footnotes_outside_the_article_are_kept(self):
        page = f"""<article>{tags(BODY)}</article><div class="promo"><p>立即购买</p></div>
        <div class="page-footnotes"><div id="footnote-1"><p>数据截至十月。</p></div></div>"""
        self.assertEqual(paragraphs(page), BODY + ["数据截至十月。"])

    def test_random_ids_and_lines_beside_the_text_are_kept(self):
        page = f"""<article><div class="row">版本 0.5 发布</div><div class="note">{tags(BODY)}</div>
        <div class="caption" id="caption-30d32ded-091f-4e2d-bf5b-0ad21ede66e3">图注一</div><div id="x-0ad21ede">图注二</div>
        <div id="ad-300x250">立即购买</div><form class="rate"><p>给文章评分</p></form>
        <article class="card"><h3><a href="/2">别的文章</a></h3><p>摘要。</p></article></article>"""
        self.assertEqual(paragraphs(page), ["版本 0.5 发布"] + BODY + ["图注一", "图注二"])

    def test_structures_of_real_pages(self):
        for name, (_, title, kept, left) in PAGES.items():
            with self.subTest(name):
                found, text = article(document(name))
                self.assertEqual(found, title)
                self.assertEqual([part for part in kept if part not in text], [])
                self.assertEqual([part for part in left if part in text], [])
        self.assertEqual(article_text(document("same text twice")).count("Part0"), 1)

    def test_a_note_about_subscriptions_is_not_a_paywall(self):
        offer = '<div class="paywall-promo"><p>Subscribe to keep reading more like this.</p></div>'
        text = "<p>[[420]]</p><p>[[450]]</p>"
        for page in (f"<article>{text}{offer}{text}</article>", f'<article>{text}</article><div hidden>{offer}</div>'):
            self.assertNotIn("需要订阅", article_text(fill(page)))

    def test_title_from_metadata(self):
        page = f'<head><meta property="og:title" content=" Exact  title "><title>Exact title | Site</title></head><article>{tags(BODY)}</article>'
        self.assertEqual(article(page)[0], "Exact title")

    def test_pages_without_running_text_stay_whole(self):
        self.assertEqual(paragraphs("<nav>菜单</nav><div><p>短句</p></div><div><p>又一句</p></div>"), ["短句", "又一句"])
        self.assertEqual(article_text(""), "")

    def test_lists_of_articles_are_not_reduced_to_one(self):
        page = "".join(f'<article class="post"><h2>第{i}篇</h2><p>{text}</p></article>' for i, text in enumerate(BODY * 2))
        for text in BODY:
            self.assertEqual(article_text(page).count(text), 2)

    def test_broken_markup(self):
        self.assertEqual(paragraphs(f"<div><nav><a href=/>菜单</div><p>{ONE}<p>{TWO}</b><p>{THREE}"), BODY)
        self.assertEqual(paragraphs(f"<div><a href=/x>链接<div>{ONE}</div></div>{tags(BODY[1:])}"), ["链接"] + BODY)

    def test_deep_and_unclosed_pages_finish_quickly(self):
        start = time.monotonic()
        for page in ("<div>" * 200000 + ONE, "<div>" * 50000 + "</p></b>" * 50000 + ONE, "<a><p>" * 100000 + ONE,
                     "<table><tr><td>" * 50000 + ONE):
            self.assertIn(ONE, article_text(page))
        self.assertLess(time.monotonic() - start, 30)


if __name__ == "__main__":
    unittest.main()
