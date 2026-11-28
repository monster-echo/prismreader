import { suite, ok, eq } from './harness';
import { XmlNode, parseXml, parseHtml, innerText, attr, findNode, findNodes, decodeEntities } from '../entry/src/main/ets/book/XmlParser';
import { htmlToBlocks, resolveAnchors, resolveHref } from '../entry/src/main/ets/book/HtmlToBlocks';
import { Block, ImageBlock, InlineRun, TextBlock, flattenBlocks, sentenceRange, defaultStyle } from '../entry/src/main/ets/book/Blocks';

suite('decodeEntities', () => {
  eq(decodeEntities('&amp;&lt;&gt;&quot;&apos;'), '&<>"\'', 'basic named');
  eq(decodeEntities('&#20013;&#x4E2D;'), '中中', 'numeric decimal / hex');
  eq(decodeEntities('a&nbsp;b&hellip;&mdash;&ldquo;x&rdquo;'), 'a\u00A0b…—“x”', 'typographic entities');
  eq(decodeEntities('&nosuch; & 5 < 6'), '&nosuch; & 5 < 6', 'unknown entity and bare ampersand untouched');
  eq(decodeEntities('&#xD800;'), '\uFFFD', 'surrogate code point becomes replacement char');
  eq(decodeEntities('plain'), 'plain', 'no entities fast path');
});

suite('parseXml', () => {
  const opf = `<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opfc="http://www.idpf.org/2007/opf">
    <dc:identifier id="bookid">urn:uuid:abc</dc:identifier>
    <dc:title>棱镜阅读使用指南</dc:title>
    <dc:creator>棱镜阅读</dc:creator>
    <dc:description><![CDATA[第一行 <b>不是标签</b> 第二行]]></dc:description>
    <meta name="cover" content="cover-img"/>
    <!-- 注释里的 <item id="fake"/> 不算 -->
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="css" href="style.css" media-type="text/css" />
    <item id="cover-img" href="images/cover.jpg" media-type="image/jpeg" properties="cover-image"/>
    <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="nav" linear="no"/>
    <itemref idref="ch1"/>
  </spine>
</package>`;
  const root = parseXml(opf) as XmlNode;
  ok(root !== null, 'parse returns a tree');
  const items = findNodes(root, 'item');
  eq(items.length, 4, 'manifest items (comment ignored)');
  eq(attr(items[0], 'properties'), 'nav', 'attribute value');
  eq(attr(findNode(root, 'identifier') as XmlNode, 'id'), 'bookid', 'namespaced element local name + attr');
  eq(innerText(findNode(root, 'title') as XmlNode), '棱镜阅读使用指南', 'dc:title via namespace stripping');
  eq(innerText(findNode(root, 'description') as XmlNode), '第一行 <b>不是标签</b> 第二行', 'CDATA kept verbatim');
  const refs = findNodes(root, 'itemref');
  eq(refs.map((n) => attr(n, 'idref')), ['nav', 'ch1'], 'spine order');
  eq(attr(refs[0], 'linear'), 'no', 'linear attribute');
  eq(findNode(root, 'nonexistent'), null, 'missing node is null');
  ok(parseXml('not xml at all <<<') !== null, 'garbage does not throw');
});

suite('parseHtml', () => {
  const doc = parseHtml(`<html><body>
    <p class="a">Hello <b>world</b>! 你好<em>世界</em>。</p>
    <img src="a.png" alt="pic">
    <p>未闭合的段落
    <p>第二段<br>换行后
    <ul><li>一<ul><li>嵌套</li></ul></li></ul>
    <script>var x = "</p>";</script><style>p{}</style>
    <TABLE><TR><TD>甲</TD><TD>乙</TD></TR></TABLE>
    </body></html>`);
  const p = doc.children.filter((c) => c.name === 'p');
  eq(p.length, 3, 'all three p elements present (unclosed ones auto-closed by next block)');
  const first = p[0];
  const seq: string[] = [];
  for (const c of first.children) seq.push(c.name + ':' + (c.name === '#text' ? c.text.trim() : innerText(c)));
  eq(seq, ['#text:Hello', 'b:world', '#text:! 你好', 'em:世界', '#text:。'], 'text and inline children keep document order');
  ok(findNode(doc, 'img') !== null, 'void img element present');
  eq(attr(findNode(doc, 'img') as XmlNode, 'src'), 'a.png', 'img src');
  eq((findNode(doc, 'script') as XmlNode).raw.trim(), 'var x = "</p>";', 'script raw text not parsed as markup');
  const lis = findNodes(doc, 'li');
  eq(lis.length, 2, 'nested list items');
  eq(doc.children.some((c) => c.name === 'table'), true, 'uppercase tag lowercased');
});

suite('resolveHref', () => {
  eq(resolveHref('OEBPS/text', '../images/cover.jpg'), 'OEBPS/images/cover.jpg', 'parent dir');
  eq(resolveHref('OEBPS', 'text/ch1.xhtml#part2'), 'OEBPS/text/ch1.xhtml', 'fragment stripped');
  eq(resolveHref('', 'a%20b.xhtml'), 'a b.xhtml', 'percent-decoded');
  eq(resolveHref('OEBPS', 'http://x/y.png'), '', 'absolute url rejected');
  eq(resolveHref('OEBPS', ''), '', 'empty rejected');
  eq(resolveHref('OEBPS/text', './../../z.xhtml'), 'z.xhtml', 'does not escape root');
});

const CH1 = `<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>x</title><link href="style.css"/></head>
<body>
<section epub:type="chapter">
  <h1 id="ch1">欢迎使用<span epub:type="pagebreak" id="p1">&nbsp;</span>棱镜阅读</h1>
  <p>棱镜阅读是一款<em>纯粹、专业</em>的本地阅读器。<strong>没有书城</strong>，也没有广告。
     这里有一行被源码换行拆开的<strong>加粗</strong>中文。</p>
  <blockquote><p>好的工具应当退居幕后。</p></blockquote>
  <h2>它能做什么</h2>
  <ul><li>流畅阅读 EPUB；</li><li>字号、行距随你调整；</li></ul>
  <ol><li>第一项</li><li>第二项</li></ol>
  <p></p>
  <p><br/></p>
  <p><img src="../images/prism.png" alt="三棱镜"/></p>
  <p style="text-align:center;font-weight:bold;font-size:1.2em">居中加粗放大的段落</p>
  <hr/>
  <pre>
  第一行
    第二行
  </pre>
  <table><tr><th>列一</th><th>列二</th></tr><tr><td>甲<p>甲二</p></td><td>乙</td></tr></table>
  <p><span epub:type="pagebreak" id="pagebreak-3"></span>正文继续</p>
  <p><ruby>漢字<rt>かんじ</rt></ruby>注音</p>
  <p><a href="ch2.xhtml">下一章</a></p>
</section>
</body></html>`;

suite('htmlToBlocks', () => {
  const r = htmlToBlocks(CH1, 'OEBPS/text');
  const flat = flattenBlocks(r.blocks);
  const anchors = resolveAnchors(r);
  const texts = r.blocks.filter((b): b is TextBlock => b.kind === 'text');
  const roles = r.blocks.map((b) => b.kind === 'text' ? b.style.role : b.kind);
  eq(roles[0], 'h1', 'first block is h1');
  const h1 = texts[0];
  eq(h1.text, '欢迎使用棱镜阅读', 'pagebreak span with nbsp removed from heading');
  eq(texts[1].text, '棱镜阅读是一款纯粹、专业的本地阅读器。没有书城，也没有广告。这里有一行被源码换行拆开的加粗中文。',
    'whitespace collapsed, no stray spaces between CJK around inline tags');
  const runs = texts[1].runs;
  const boldRun = runs.find((x: InlineRun) => x.bold && x.start === texts[1].text.indexOf('没有书城'));
  ok(boldRun !== undefined, 'strong run detected at right offset');
  eq(boldRun ? texts[1].text.substring(boldRun.start, boldRun.end) : '', '没有书城', 'bold run text');
  const emRun = runs.find((x: InlineRun) => x.italic);
  eq(emRun ? texts[1].text.substring(emRun.start, emRun.end) : '', '纯粹、专业', 'em run text');
  eq(roles.includes('quote'), true, 'blockquote role');
  eq(roles.includes('li'), true, 'list items role');
  const li = texts.filter((b) => b.style.role === 'li');
  eq(li.map((b) => b.text), ['• 流畅阅读 EPUB；', '• 字号、行距随你调整；', '1. 第一项', '2. 第二项'], 'bullet / ordered markers');
  let consecutiveGaps = 0;
  for (let i = 1; i < r.blocks.length; i++) {
    if (r.blocks[i].kind === 'gap' && r.blocks[i - 1].kind === 'gap') consecutiveGaps++;
  }
  eq(consecutiveGaps, 0, 'empty paragraphs collapse into a single gap');
  const img = r.blocks.find((b) => b.kind === 'image');
  eq(img ? (img as ImageBlock).src : '', 'OEBPS/images/prism.png', 'image src resolved relative to text dir');
  const styled = texts.filter((b) => b.text.indexOf('居中加粗放大') >= 0)[0];
  eq(styled.style.align, 'center', 'css text-align');
  eq(styled.style.bold, true, 'css font-weight');
  eq(Math.round(styled.style.sizeScale * 100) / 100, 1.2, 'css font-size em → sizeScale');
  eq(r.blocks.some((b) => b.kind === 'rule'), true, 'hr → rule');
  eq(r.blocks.some((b) => b.kind === 'text' && b.text === '第一行'), true, 'pre keeps line breaks as separate blocks');
  eq(r.blocks.some((b) => b.kind === 'text' && b.text === '  第二行'), true, 'pre dedents common indentation but keeps relative indent');
  eq(r.blocks.some((b) => b.kind === 'text' && b.text === '列一 ｜ 列二'), true, 'table header row joined');
  eq(r.blocks.some((b) => b.kind === 'text' && b.text === '甲 甲二 ｜ 乙'), true, 'table cell with nested p joined');
  eq(texts.some((b) => b.text === '正文继续'), true, 'pagebreak marker span skipped, text kept');
  eq(texts.some((b) => b.text === '漢字注音'), true, 'ruby: base text kept, rt dropped');
  const link = texts.filter((b) => b.text === '下一章')[0];
  eq(link.runs.length > 0 ? link.runs[0].link : '', 'ch2.xhtml', 'link href recorded on run');
  eq(anchors['ch1'], 0, 'anchor id maps to first block offset');
  ok(anchors['pagebreak-3'] !== undefined && anchors['pagebreak-3'] > 0, 'later anchor maps into flow');
  // start 偏移必须与扁平文本一致
  let cursor = 0;
  let consistent = true;
  for (const b of r.blocks) {
    if (b.kind !== 'text') continue;
    if (b.start !== cursor) consistent = false;
    if (flat.substring(b.start, b.start + (b as TextBlock).text.length) !== (b as TextBlock).text) consistent = false;
    cursor = b.start + (b as TextBlock).text.length + 1;
  }
  ok(consistent, 'block.start offsets agree with flat text');
  eq(defaultStyle('h2').bold, true, 'default heading is bold');
  eq(defaultStyle('para').indentFirst, true, 'default paragraph has first-line indent');
});

suite('sentenceRange', () => {
  const t = '今天天气很好。我们去公园吧！你觉得呢？好吧。';
  eq(sentenceRange(t, 8, 9), [7, 14], 'expands to the enclosing sentence (with closing punct)');
  eq(sentenceRange(t, 0, 1), [0, 7], 'first sentence');
  eq(sentenceRange(t, 16, 17), [14, 19], 'last sentence ends at text end');
  const long = '没有句号的很长一段文字'.repeat(20) + '。';
  const r = sentenceRange(long, 150, 151);
  ok(r[1] - r[0] <= 30, 'over-long sentence degrades to a short phrase');
  eq(sentenceRange('', 0, 0), [0, 0], 'empty text safe');
});
