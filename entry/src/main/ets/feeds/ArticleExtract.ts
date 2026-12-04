/**
 * 网页正文提取（阅读模式）。纯 TypeScript。
 *
 * 只做「把一篇文章从页面里拿出来」这一件事：
 * 选主容器 → 去掉导航 / 评论 / 推荐 / 广告 → 补全懒加载图片 → 输出干净 HTML。
 * 不追求像素级还原；拿不准时宁可多留文字，也不要把正文删掉。
 */
import { XmlNode, XmlAttr, attr, decodeEntities, parseHtml } from '../book/XmlParser';
import { ArticleExtractResult } from './FeedModel';
import { parseFeedDate, resolveUrl } from './FeedParser';

const BAD_TAGS: Record<string, boolean> = {
  script: true, style: true, nav: true, aside: true, footer: true, header: true, form: true,
  button: true, input: true, select: true, textarea: true, iframe: true, svg: true, canvas: true,
  video: true, audio: true, noscript: true, template: true, dialog: true
};

const VOID_TAGS: Record<string, boolean> = {
  img: true, br: true, hr: true, source: true, track: true, wbr: true, col: true, embed: true,
  param: true, input: true, meta: true, link: true, area: true, base: true
};

const BAD_ATTR_RE = /(^|[\s_-])(comment|share|related|recommend|sidebar|footer|header|nav|advert|ads?|banner|toolbar|social|subscribe|newsletter|copyright|breadcrumb|qrcode|qr|reward|praise|tags?|popup|modal)([\s_-]|$)/i;

const CONTENT_ID_RE = /(js_content|article[-_]?content|post[-_]?content|entry[-_]?content|article[-_]?body|main[-_]?content|content[-_]?body|rich_media_content)/i;

function textLength(node: XmlNode): number {
  let n = node.text ? node.text.length : 0;
  for (let i = 0; i < node.children.length; i++) n += textLength(node.children[i]);
  return n;
}

function linkTextLength(node: XmlNode): number {
  let n = node.name === 'a' ? textLength(node) : 0;
  for (let i = 0; i < node.children.length; i++) n += linkTextLength(node.children[i]);
  return n;
}

function countTags(node: XmlNode, name: string): number {
  let n = node.name === name ? 1 : 0;
  for (let i = 0; i < node.children.length; i++) n += countTags(node.children[i], name);
  return n;
}

function classAndId(node: XmlNode): string {
  return `${attr(node, 'id')} ${attr(node, 'class')}`;
}

function isBad(node: XmlNode): boolean {
  if (BAD_TAGS[node.name]) return true;
  const mark = classAndId(node);
  return mark.trim().length > 0 && BAD_ATTR_RE.test(mark);
}

function findByIdOrClass(root: XmlNode, id: string, cls: string): XmlNode | null {
  if (id && attr(root, 'id') === id) return root;
  if (cls) {
    const c = attr(root, 'class');
    if (c && c.split(/\s+/).indexOf(cls) >= 0) return root;
  }
  for (let i = 0; i < root.children.length; i++) {
    const hit = findByIdOrClass(root.children[i], id, cls);
    if (hit) return hit;
  }
  return null;
}

function findMeta(root: XmlNode, key: string): string {
  const metas = findAll(root, 'meta');
  for (let i = 0; i < metas.length; i++) {
    const name = (attr(metas[i], 'name') || attr(metas[i], 'property')).toLowerCase();
    if (name === key) {
      const content = attr(metas[i], 'content');
      if (content) return content.trim();
    }
  }
  return '';
}

function findAll(node: XmlNode, name: string): XmlNode[] {
  const out: XmlNode[] = [];
  const walk = (n: XmlNode): void => {
    if (n.name === name) out.push(n);
    for (let i = 0; i < n.children.length; i++) walk(n.children[i]);
  };
  walk(node);
  return out;
}

function firstText(node: XmlNode | null): string {
  if (!node) return '';
  const parts: string[] = [];
  const walk = (n: XmlNode): void => {
    if (n.text) parts.push(n.text);
    for (let i = 0; i < n.children.length; i++) walk(n.children[i]);
  };
  walk(node);
  return parts.join('').replace(/\s+/g, ' ').trim();
}

function setAttr(node: XmlNode, name: string, value: string): void {
  for (let i = 0; i < node.attrs.length; i++) {
    if (node.attrs[i].name === name) {
      node.attrs[i].value = value;
      return;
    }
  }
  const a: XmlAttr = { name: name, value: value };
  node.attrs.push(a);
}

function removeAttr(node: XmlNode, name: string): void {
  node.attrs = node.attrs.filter((a: XmlAttr): boolean => a.name !== name);
}

function pickImageSrc(node: XmlNode): string {
  const names = ['data-src', 'data-original', 'data-lazy-src', 'data-actualsrc', 'src'];
  let src = '';
  for (let i = 0; i < names.length; i++) {
    const v = attr(node, names[i]).trim();
    if (v && v.indexOf('data:') !== 0) {
      src = v;
      break;
    }
  }
  if (!src) return '';
  const srcset = attr(node, 'srcset');
  if (srcset) {
    const first = srcset.split(',')[0].trim().split(/\s+/)[0];
    if (first) src = first;
  }
  return decodeEntities(src);
}

function normalizeImages(node: XmlNode, pageUrl: string): void {
  const kept: XmlNode[] = [];
  for (let i = 0; i < node.children.length; i++) {
    const child = node.children[i];
    if (child.name === 'img') {
      const src = pickImageSrc(child);
      const abs = src ? resolveUrl(pageUrl, src) : '';
      const w = parseInt(attr(child, 'width'), 10);
      const h = parseInt(attr(child, 'height'), 10);
      const tiny = (w > 0 && w <= 2) || (h > 0 && h <= 2);
      if (!abs || !/^https?:\/\//i.test(abs) || tiny) continue;
      setAttr(child, 'src', abs);
      removeAttr(child, 'data-src');
      removeAttr(child, 'data-original');
      removeAttr(child, 'srcset');
      removeAttr(child, 'loading');
      kept.push(child);
    } else {
      normalizeImages(child, pageUrl);
      kept.push(child);
    }
  }
  node.children = kept;
}

function prune(node: XmlNode, pageUrl: string, root: boolean): void {
  const kept: XmlNode[] = [];
  for (let i = 0; i < node.children.length; i++) {
    const child = node.children[i];
    if (!root && isBad(child)) continue;
    if (child.name === 'img') {
      // 图片在 normalizeImages 里统一补全
      kept.push(child);
    } else {
      prune(child, pageUrl, false);
      kept.push(child);
    }
  }
  node.children = kept;
}

interface Candidate {
  node: XmlNode;
  score: number;
  length: number;
}

function bestCandidate(root: XmlNode): XmlNode {
  const all: XmlNode[] = [];
  const walk = (n: XmlNode): void => {
    all.push(n);
    for (let i = 0; i < n.children.length; i++) walk(n.children[i]);
  };
  walk(root);
  let best: Candidate = { node: root, score: 0, length: 0 };
  for (let i = 0; i < all.length; i++) {
    const node = all[i];
    if (node.name === '#root' || node.name === 'html' || node.name === 'body') continue;
    if (isBad(node)) continue;
    const len = textLength(node);
    if (len < 120) continue;
    const marks = classAndId(node);
    let score = len + countTags(node, 'p') * 80 - linkTextLength(node) * 1.2;
    if (node.name === 'article') score += 4000;
    if (CONTENT_ID_RE.test(marks)) score += 60000;
    if (score > best.score) best = { node: node, score: score, length: len };
  }
  return best.node;
}

function escText(s: string): string {
  return (s || '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}

function escAttr(s: string): string {
  return escText(s).replace(/"/g, '&quot;');
}

function serialize(node: XmlNode): string {
  if (node.name === '#text') return escText(node.text);
  if (node.name === '#root') {
    let out = '';
    for (let i = 0; i < node.children.length; i++) out += serialize(node.children[i]);
    return out;
  }
  let attrs = '';
  for (let i = 0; i < node.attrs.length; i++) {
    attrs += ` ${node.attrs[i].name}="${escAttr(node.attrs[i].value)}"`;
  }
  if (VOID_TAGS[node.name]) return `<${node.name}${attrs}>`;
  let inner = escText(node.text);
  for (let i = 0; i < node.children.length; i++) inner += serialize(node.children[i]);
  return `<${node.name}${attrs}>${inner}</${node.name}>`;
}

function stripSiteSuffix(title: string, siteName: string): string {
  let t = title.trim();
  const s = siteName.trim();
  if (!s || !t) return t;
  const seps = [' - ', ' | ', ' _ ', ' — '];
  for (let i = 0; i < seps.length; i++) {
    const tail = seps[i] + s;
    if (t.length > tail.length && t.substring(t.length - tail.length) === tail) {
      t = t.substring(0, t.length - tail.length);
      break;
    }
  }
  return t.trim();
}

function titleOf(root: XmlNode, candidate: XmlNode, pageUrl: string): string {
  const byId = findByIdOrClass(root, 'activity-name', 'activity-name');
  if (byId) {
    const t = firstText(byId);
    if (t) return t;
  }
  const og = findMeta(root, 'og:title');
  const h1 = findAll(candidate, 'h1')[0];
  const site = findMeta(root, 'og:site_name');
  const titleNode = findAll(root, 'title')[0];
  const docTitle = titleNode ? firstText(titleNode) : '';
  const raw = og || (h1 ? firstText(h1) : '') || docTitle;
  return stripSiteSuffix(raw, site) || '无标题';
}

function authorOf(root: XmlNode): string {
  const meta = findMeta(root, 'author');
  if (meta) return meta;
  const byId = findByIdOrClass(root, 'js_name', 'js_name') || findByIdOrClass(root, '', 'author');
  if (byId) {
    const t = firstText(byId);
    if (t) return t;
  }
  return '';
}

function publishedOf(root: XmlNode): number {
  const meta = findMeta(root, 'article:published_time') || findMeta(root, 'og:article:published_time');
  if (meta) {
    const ms = parseFeedDate(meta);
    if (ms > 0) return ms;
  }
  const byId = findByIdOrClass(root, 'publish_time', 'publish_time');
  if (byId) {
    const ms = parseFeedDate(firstText(byId));
    if (ms > 0) return ms;
  }
  const times = findAll(root, 'time');
  for (let i = 0; i < times.length; i++) {
    const ms = parseFeedDate(attr(times[i], 'datetime') || firstText(times[i]));
    if (ms > 0) return ms;
  }
  return 0;
}

/** 主入口。页面结构太怪时仍会返回 body 文本，调用方可自行判断长度。 */
export function extractArticle(html: string, pageUrl: string): ArticleExtractResult {
  const root = parseHtml(html || '', true);
  const title = titleOf(root, root, pageUrl);
  const author = authorOf(root);
  const publishedAt = publishedOf(root);
  const candidate = bestCandidate(root);
  prune(candidate, pageUrl, true);
  normalizeImages(candidate, pageUrl);
  return {
    title: title,
    author: author,
    publishedAt: publishedAt,
    html: serialize(candidate)
  };
}
