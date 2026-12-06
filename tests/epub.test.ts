import { suite, ok, eq } from './harness';
import { readZip } from './zip';
import { EpubPackage, parseContainerXml, parseOpf, relativizePackage, parseNavToc, parseNcxToc, matchTocToSpine, flattenToc, isReadableSpineItem, parseLinkHref } from '../entry/src/main/ets/book/EpubParser';
import { htmlToBlocks, resolveAnchors } from '../entry/src/main/ets/book/HtmlToBlocks';
import { flattenBlocks } from '../entry/src/main/ets/book/Blocks';

declare const require: any;
declare const __dirname: string;

const EPUB = __dirname + '/../../entry/src/main/resources/rawfile/books/prism_reader_guide.epub';

suite('EPUB fixture (generated guide)', () => {
  const entries = readZip(EPUB);
  const map: Record<string, string> = {};
  for (const e of entries) map[e.name] = e.data.toString('utf8');
  eq(entries.length > 10, true, 'entries readable');
  eq(map['mimetype'], 'application/epub+zip', 'mimetype first entry');

  const opfPath = parseContainerXml(map['META-INF/container.xml']);
  eq(opfPath, 'OEBPS/content.opf', 'container → opf path');
  const pkg = parseOpf(map[opfPath]) as EpubPackage | null;
  ok(pkg !== null, 'opf parsed');
  relativizePackage(pkg as EpubPackage, opfPath);
  const p = pkg as EpubPackage;
  eq(p.metadata.title, '棱镜阅读器使用指南', 'title');
  eq(p.metadata.author, '棱镜阅读器', 'author');
  eq(p.metadata.description.indexOf('官方使用指南') >= 0, true, 'description');
  eq(p.spine.length, 6, 'spine count');
  eq(p.spine.map((s: { href: string }) => s.href), ['OEBPS/ch1.xhtml', 'OEBPS/ch2.xhtml', 'OEBPS/ch3.xhtml', 'OEBPS/ch4.xhtml', 'OEBPS/ch5.xhtml', 'OEBPS/ch6.xhtml'], 'spine hrefs relative to root');
  eq(p.cover, 'OEBPS/images/cover.jpg', 'cover via properties=cover-image');
  eq(p.navHref, 'OEBPS/nav.xhtml', 'nav doc');
  eq(p.ncxHref, 'OEBPS/toc.ncx', 'ncx via spine@toc');
  eq(p.spine.every(isReadableSpineItem), true, 'all spine items readable');

  const nav = parseNavToc(map['OEBPS/nav.xhtml'], 'OEBPS');
  matchTocToSpine(nav, p);
  eq(nav.length, 6, 'nav toc entries');
  eq(nav.map((e: { title: string; chapter: number }) => `${e.title}@${e.chapter}`),
    ['欢迎使用棱镜阅读器@0', '导入你的第一本书@1', '阅读与排版@2', '划线、批注与导出@3', '文件夹书库与备份@4', '常见问题@5'], 'nav toc mapped to spine index');

  const ncx = parseNcxToc(map['OEBPS/toc.ncx'], 'OEBPS');
  matchTocToSpine(ncx, p);
  eq(ncx.length, 6, 'ncx toc entries');
  eq(ncx.length > 2 ? ncx[2].chapter : -99, 2, 'ncx entry mapped');
  eq(flattenToc(nav).length, 6, 'flatten');

  // 每一章都能转成块，且图片路径能在包里找到
  for (let i = 0; i < p.spine.length; i++) {
    const href = p.spine[i].href;
    const dir = href.substring(0, href.lastIndexOf('/'));
    const r = htmlToBlocks(map[href], dir);
    flattenBlocks(r.blocks);
    ok(r.blocks.length >= 3, `chapter ${i + 1} has blocks`);
    for (const src of r.images) {
      ok(map[src] !== undefined, `image ${src} exists in package`);
    }
  }
  const ch1 = htmlToBlocks(map['OEBPS/ch1.xhtml'], 'OEBPS');
  eq(ch1.blocks[0].kind === 'text' ? ch1.blocks[0].style.role : '', 'h1', 'chapter heading role');
  eq(ch1.images, ['OEBPS/images/prism.png'], 'inline image collected for prefetch');
  resolveAnchors(ch1);
});

suite('parseOpf edge cases', () => {
  const fallback = `<package xmlns="http://www.idpf.org/2007/opf" version="2.0">
    <metadata><meta name="cover" content="img1"/>
      <dc:subject>历史</dc:subject><dc:subject>技术</dc:subject><dc:subject>历史</dc:subject>
    </metadata>
    <manifest>
      <item id="img1" href="cOVER.PNG" media-type="image/png"/>
      <item id="a" href="a.html" media-type="application/xhtml+xml"/>
    </manifest>
    <spine><itemref idref="missing"/><itemref idref="a"/></spine>
  </package>`;
  const pkg = parseOpf(fallback) as EpubPackage;
  eq(pkg.spine.length, 1, 'dangling itemref skipped');
  eq(pkg.metadata.title, '未命名', 'missing title fallback');
  eq(pkg.metadata.subjects, ['历史', '技术', '历史'], 'dc:subject collected (clean later at import)');
  eq(pkg.cover, 'cOVER.PNG', 'cover via meta name=cover');
  relativizePackage(pkg, 'content.opf');
  eq(pkg.opfDir, '', 'opf at root');
  eq(parseOpf('<html></html>'), null, 'non-package → null');
  const nameOnly = `<package><manifest>
      <item id="i" href="pics/book_cover.jpeg" media-type="image/jpeg"/>
      <item id="a" href="a.html" media-type="application/xhtml+xml"/></manifest>
    <spine><itemref idref="a"/></spine></package>`;
  const p2 = parseOpf(nameOnly) as EpubPackage;
  eq(p2.cover, 'pics/book_cover.jpeg', 'cover fallback by file name');
});

suite('NCX labels survive XML name lowercasing', () => {
  const ncx = '<?xml version="1.0"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap><navPoint id="n1"><navLabel><text>第一卷</text></navLabel><content src="Text/one.xhtml"/></navPoint></navMap></ncx>';
  const toc = parseNcxToc(ncx, 'OEBPS');
  eq(toc.length, 1, 'one nav point');
  eq(toc[0].title, '第一卷', 'NCX label is not 未命名');
});

suite('parseLinkHref', () => {
  eq(parseLinkHref('OEBPS/Text', '#fn1'), { path: '', fragment: 'fn1', external: false, url: '' }, 'same-chapter anchor');
  eq(parseLinkHref('OEBPS/Text', '../Notes/notes.xhtml#n%201'), { path: 'OEBPS/Notes/notes.xhtml', fragment: 'n 1', external: false, url: '' }, 'relative path + decoded fragment');
  eq(parseLinkHref('OEBPS', 'ch2.xhtml'), { path: 'OEBPS/ch2.xhtml', fragment: '', external: false, url: '' }, 'chapter without fragment');
  eq(parseLinkHref('OEBPS', 'https://example.com/a'), { path: '', fragment: '', external: true, url: 'https://example.com/a' }, 'external https');
});
