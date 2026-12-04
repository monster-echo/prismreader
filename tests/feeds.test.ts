import { suite, eq, ok } from './harness';
import { parseFeed, parseFeedDate, resolveUrl, discoverFeeds, plainText } from '../entry/src/main/ets/feeds/FeedParser';
import { parseOpml, buildOpml } from '../entry/src/main/ets/feeds/Opml';
import { extractArticle } from '../entry/src/main/ets/feeds/ArticleExtract';
import { htmlToBlocks } from '../entry/src/main/ets/book/HtmlToBlocks';
import { ImageBlock } from '../entry/src/main/ets/book/Blocks';
import { FeedRecord, ParsedFeed } from '../entry/src/main/ets/feeds/FeedModel';

const RSS = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>少数派</title>
    <link>https://sspai.com</link>
    <description>高效工作，品质生活</description>
    <item>
      <title>ArcZip：更关心下一步</title>
      <link>https://sspai.com/post/119133</link>
      <guid isPermaLink="false">sspai-119133</guid>
      <dc:creator>Mac张</dc:creator>
      <pubDate>Sun, 29 Nov 2026 15:54:33 +0800</pubDate>
      <description><![CDATA[<p>摘要里的 <b>第一段</b>。</p>]]></description>
      <content:encoded><![CDATA[<p>正文第一段。</p><img src="https://cdn.example.com/a.png">]]></content:encoded>
      <enclosure url="https://cdn.example.com/cover.jpg" type="image/jpeg" length="10" />
    </item>
    <item>
      <title>第二篇</title>
      <link>/post/2</link>
      <pubDate>Mon, 30 Nov 2026 10:00:00 +0800</pubDate>
      <description>纯文本摘要</description>
    </item>
  </channel>
</rss>`;

const ATOM = `<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>阮一峰的网络日志</title>
  <link href="https://www.ruanyifeng.com/blog/"/>
  <subtitle>每周分享</subtitle>
  <entry>
    <title>科技爱好者周刊</title>
    <id>tag:example.com,2026:1</id>
    <link rel="alternate" href="https://www.ruanyifeng.com/blog/2026/11/weekly.html"/>
    <published>2026-11-29T08:00:00+08:00</published>
    <author><name>阮一峰</name></author>
    <summary>本周值得一看的内容。</summary>
    <content type="html">&lt;p&gt;正文&lt;/p&gt;</content>
  </entry>
</feed>`;

const JSONFEED = `{
  "version": "https://jsonfeed.org/version/1.1",
  "title": "Example Feed",
  "home_page_url": "https://example.com/",
  "items": [
    {
      "id": "1",
      "url": "https://example.com/posts/1",
      "title": "第一篇",
      "content_html": "<p>正文</p><img src=\\"/img/a.jpg\\">",
      "date_published": "2026-11-30T09:00:00Z",
      "authors": [{"name": "Alice"}]
    }
  ]
}`;

suite('feed parser: RSS', () => {
  const feed = parseFeed(RSS, 'https://sspai.com/feed') as ParsedFeed;
  ok(feed !== null, 'parses');
  eq(feed.format, 'rss', 'format');
  eq(feed.title, '少数派', 'channel title');
  eq(feed.siteUrl, 'https://sspai.com', 'site url');
  eq(feed.items.length, 2, 'item count');
  eq(feed.items[0].title, 'ArcZip：更关心下一步', 'item title');
  eq(feed.items[0].link, 'https://sspai.com/post/119133', 'item link (XML link is not void)');
  eq(feed.items[0].author, 'Mac张', 'dc:creator');
  eq(feed.items[0].guid, 'sspai-119133', 'guid');
  ok(feed.items[0].publishedAt > 0, 'pubDate parsed');
  ok(feed.items[0].contentHtml.indexOf('<p>正文第一段。</p>') >= 0, 'content:encoded kept');
  eq(feed.items[0].imageUrl, 'https://cdn.example.com/cover.jpg', 'enclosure image');
  eq(feed.items[1].link, 'https://sspai.com/post/2', 'relative link resolved');
  eq(feed.items[1].summary, '纯文本摘要', 'plain summary');
});

suite('feed parser: Atom', () => {
  const feed = parseFeed(ATOM, 'https://www.ruanyifeng.com/blog/atom.xml') as ParsedFeed;
  eq(feed.format, 'atom', 'format');
  eq(feed.title, '阮一峰的网络日志', 'title');
  eq(feed.items.length, 1, 'entry count');
  eq(feed.items[0].link, 'https://www.ruanyifeng.com/blog/2026/11/weekly.html', 'alternate link');
  eq(feed.items[0].author, '阮一峰', 'author');
  eq(feed.items[0].guid, 'tag:example.com,2026:1', 'entry id');
  ok(feed.items[0].publishedAt > 0, 'published parsed');
  ok(feed.items[0].contentHtml.indexOf('<p>正文</p>') >= 0, 'escaped html content decoded');
});

suite('feed parser: JSON Feed', () => {
  const feed = parseFeed(JSONFEED, 'https://example.com/feed.json') as ParsedFeed;
  eq(feed.format, 'json', 'format');
  eq(feed.title, 'Example Feed', 'title');
  eq(feed.items[0].link, 'https://example.com/posts/1', 'item url');
  eq(feed.items[0].author, 'Alice', 'author');
  eq(feed.items[0].imageUrl, 'https://example.com/img/a.jpg', 'relative image resolved');
  ok(feed.items[0].publishedAt > 0, 'date parsed');
});

suite('feed parser: utilities', () => {
  eq(resolveUrl('https://a.com/x/y', '/z'), 'https://a.com/z', 'root relative');
  eq(resolveUrl('https://a.com/x/y', 'z'), 'https://a.com/x/z', 'path relative');
  eq(resolveUrl('https://a.com/x/y', '//cdn.a.com/i.png'), 'https://cdn.a.com/i.png', 'protocol relative');
  eq(resolveUrl('https://a.com/x/y', 'https://b.com/i'), 'https://b.com/i', 'absolute untouched');
  eq(plainText('<p>a &amp; b</p>'), 'a & b', 'html to plain');
  ok(parseFeedDate('2026-11-30T09:00:00Z') > 0, 'iso date');
  ok(parseFeedDate('Sun, 29 Nov 2026 15:54:33 +0800') > 0, 'rfc822 date');
  ok(parseFeedDate('2026年3月12日 15:08') > 0, 'chinese date');
  const links = discoverFeeds('<html><head><link rel="alternate" type="application/rss+xml" href="/feed"></head></html>',
    'https://a.com/post');
  eq(links, ['https://a.com/feed'], 'discover alternate feed');
});

suite('OPML', () => {
  const doc = parseOpml(`<?xml version="1.0"?>
<opml version="2.0"><head><title>我的订阅</title></head><body>
  <outline text="技术">
    <outline type="rss" text="少数派" xmlUrl="https://sspai.com/feed" htmlUrl="https://sspai.com"/>
    <outline type="rss" title="阮一峰" xmlUrl="https://www.ruanyifeng.com/blog/atom.xml"/>
  </outline>
</body></opml>`);
  eq(doc.title, '我的订阅', 'title');
  eq(doc.feeds.length, 2, 'nested outlines');
  eq(doc.feeds[0].title, '少数派', 'text attr');
  eq(doc.feeds[1].title, '阮一峰', 'title attr');
  const feeds: FeedRecord[] = [{
    id: '1', url: 'https://sspai.com/feed', title: '少数派', siteUrl: 'https://sspai.com', description: '',
    error: '', lastFetchedAt: 0, etag: '', lastModified: '', createdAt: 0, sortOrder: 0
  }];
  const xml = buildOpml(feeds);
  const roundtrip = parseOpml(xml);
  eq(roundtrip.feeds.length, 1, 'roundtrip count');
  eq(roundtrip.feeds[0].url, 'https://sspai.com/feed', 'roundtrip url');
  ok(xml.indexOf('&amp;') < 0, 'no stray escaping');
});

suite('article extract', () => {
  const page = `<html><head>
    <title>页面标题 - 某站</title>
    <meta property="og:site_name" content="某站"/>
    <meta name="author" content="作者甲"/>
    <meta property="article:published_time" content="2026-11-30T08:00:00+08:00"/>
  </head><body>
    <header><nav><a href="/">首页</a><a href="/hot">热门</a></nav></header>
    <div class="article-content">
      <h1>真正的标题</h1>
      <p>第一段正文，足够长，用来参与打分。这里再补一些字，让候选容器胜出。</p>
      <p>第二段 <b>加粗</b>，还有一张图。</p>
      <img data-src="//cdn.example.com/a.jpg" src="data:image/gif;base64,R0lGOD">
      <div class="share-bar">分享到微信</div>
      <div class="related">相关推荐</div>
    </div>
    <footer>版权所有</footer>
  </body></html>`;
  const r = extractArticle(page, 'https://example.com/post/1');
  eq(r.title, '真正的标题', 'h1 title wins');
  eq(r.author, '作者甲', 'meta author');
  ok(r.publishedAt > 0, 'published time');
  ok(r.html.indexOf('第一段正文') >= 0, 'content kept');
  ok(r.html.indexOf('<#text>') < 0, 'text nodes serialized without markers');
  ok(r.html.indexOf('分享到微信') < 0, 'share bar removed');
  ok(r.html.indexOf('相关推荐') < 0, 'related removed');
  ok(r.html.indexOf('首页') < 0, 'nav removed');
  ok(r.html.indexOf('https://cdn.example.com/a.jpg') >= 0, 'lazy image absolutized');
  ok(r.html.indexOf('data:image') < 0, 'placeholder image replaced');

  const conv = htmlToBlocks(r.html, '', true);
  const imgs = conv.blocks.filter((b): boolean => b.kind === 'image') as ImageBlock[];
  eq(imgs.length, 1, 'one image block');
  eq(imgs[0].src, 'https://cdn.example.com/a.jpg', 'remote image allowed');
  const local = htmlToBlocks('<img src="https://cdn.example.com/a.jpg">', '', false);
  eq(local.blocks.length, 0, 'remote image dropped without flag');
});

suite('article extract: WeChat', () => {
  const page = `<html><head><title>公众号文章</title></head><body>
    <h1 id="activity-name"> 白泽 RSS 2月进度 </h1>
    <span id="js_name">泼墨</span>
    <em id="publish_time">2026年3月12日 15:08</em>
    <div id="js_content">
      <p>大家好，我是泼墨。这是一段足够长的正文，用来确认正文容器被选中。</p>
      <p>第二段。</p>
      <img data-src="https://mmbiz.qpic.cn/mmbiz_png/abc/640?wx_fmt=png" />
    </div>
    <div id="js_pc_qr_code">扫码关注</div>
  </body></html>`;
  const r = extractArticle(page, 'https://mp.weixin.qq.com/s/abc');
  eq(r.title, '白泽 RSS 2月进度', 'activity-name');
  eq(r.author, '泼墨', 'js_name');
  ok(r.publishedAt > 0, 'publish_time');
  ok(r.html.indexOf('大家好') >= 0, 'js_content kept');
  ok(r.html.indexOf('扫码关注') < 0, 'qr removed');
  ok(r.html.indexOf('mmbiz.qpic.cn') >= 0, 'wechat image kept');
});
