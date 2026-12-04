/**
 * RSS 2.0 / RSS 1.0 / Atom / JSON Feed 解析。纯 TypeScript，可在宿主机单测。
 *
 * 源站的 HTML 五花八门：这里只负责把「一篇有什么」抽出来，正文清洗交给 ArticleExtract，
 * 排版交给 HtmlToBlocks。解析失败返回 null，由调用方决定是提示还是保留旧内容。
 */
import { XmlNode, attr, decodeEntities, innerText, parseHtml, parseXml } from '../book/XmlParser';
import { FeedFormat, ParsedFeed, ParsedFeedItem, feedItemKey } from './FeedModel';

interface JsonFeedAuthor {
  name?: string;
}

interface JsonFeedItem {
  id?: string;
  url?: string;
  external_url?: string;
  title?: string;
  content_html?: string;
  content_text?: string;
  summary?: string;
  image?: string;
  date_published?: string;
  date_modified?: string;
  authors?: JsonFeedAuthor[];
  author?: JsonFeedAuthor;
}

interface JsonFeedDoc {
  version?: string;
  title?: string;
  home_page_url?: string;
  description?: string;
  items?: JsonFeedItem[];
}

function rawText(node: XmlNode | null): string {
  if (!node) return '';
  const parts: string[] = [];
  const walk = (n: XmlNode): void => {
    if (n.text) parts.push(n.text);
    for (let i = 0; i < n.children.length; i++) walk(n.children[i]);
  };
  walk(node);
  return parts.join('');
}

function cleanText(s: string): string {
  return s.replace(/\s+/g, ' ').trim();
}

function direct(node: XmlNode | null, name: string): XmlNode | null {
  if (!node) return null;
  for (let i = 0; i < node.children.length; i++) {
    if (node.children[i].name === name) return node.children[i];
  }
  return null;
}

function nodeAttr(node: XmlNode | null, name: string): string {
  return node ? attr(node, name) : '';
}

function directText(node: XmlNode | null, names: string[]): string {
  for (let i = 0; i < names.length; i++) {
    const hit = direct(node, names[i]);
    if (hit) {
      const t = cleanText(rawText(hit));
      if (t) return t;
    }
  }
  return '';
}

/** 在整棵子树里找第一个指定名字的节点（用于 RSS 1.0 与不规范嵌套）。 */
function deep(node: XmlNode | null, name: string): XmlNode | null {
  if (!node) return null;
  if (node.name === name) return node;
  for (let i = 0; i < node.children.length; i++) {
    const hit = deep(node.children[i], name);
    if (hit) return hit;
  }
  return null;
}

function all(node: XmlNode | null, name: string): XmlNode[] {
  const out: XmlNode[] = [];
  const walk = (n: XmlNode): void => {
    if (n.name === name) out.push(n);
    for (let i = 0; i < n.children.length; i++) walk(n.children[i]);
  };
  if (node) walk(node);
  return out;
}

function firstElement(root: XmlNode): XmlNode | null {
  for (let i = 0; i < root.children.length; i++) {
    if (root.children[i].name !== '#root') return root.children[i];
  }
  return null;
}

/** 源站日期：RFC 822、ISO 8601、中文「2026年3月12日 15:08」。取不到返回 0。 */
export function parseFeedDate(input: string): number {
  const s = cleanText(input);
  if (!s) return 0;
  const directMs = Date.parse(s);
  if (!isNaN(directMs)) return directMs;
  let m = /^(\d{4})年(\d{1,2})月(\d{1,2})日\s*(\d{1,2}):(\d{2})/.exec(s);
  if (m) {
    const ms = new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]), Number(m[4]), Number(m[5])).getTime();
    return isNaN(ms) ? 0 : ms;
  }
  m = /^(\d{4})[-/](\d{1,2})[-/](\d{1,2})[ T](\d{1,2}):(\d{2})(?::(\d{2}))?/.exec(s);
  if (m) {
    const ms = new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]), Number(m[4]), Number(m[5]),
      m[6] ? Number(m[6]) : 0).getTime();
    return isNaN(ms) ? 0 : ms;
  }
  return 0;
}

/** 相对地址 → 绝对地址。不依赖 URL 类，宿主机与 ArkTS 都能跑。 */
export function resolveUrl(base: string, rel: string): string {
  const href = (rel || '').trim();
  if (!href) return '';
  if (/^[a-z][a-z0-9+.-]*:/i.test(href)) return href;
  const b = (base || '').trim();
  const schemeAt = b.indexOf('://');
  if (schemeAt < 0) return href;
  const scheme = b.substring(0, schemeAt);
  if (href.indexOf('//') === 0) return scheme + ':' + href;
  const slash = b.indexOf('/', schemeAt + 3);
  const origin = slash < 0 ? b : b.substring(0, slash);
  if (href.charAt(0) === '/') return normalPath(origin + href);
  if (href.charAt(0) === '#') return b;
  if (href.charAt(0) === '?') return b;
  const baseDir = slash < 0 ? '/' : b.substring(0, b.lastIndexOf('/') + 1);
  return normalPath(baseDir + href);
}

function normalPath(url: string): string {
  const schemeAt = url.indexOf('://');
  if (schemeAt < 0) return url;
  const pathAt = url.indexOf('/', schemeAt + 3);
  if (pathAt < 0) return url;
  const origin = url.substring(0, pathAt);
  const segs = url.substring(pathAt).split('/');
  const out: string[] = [];
  for (let i = 0; i < segs.length; i++) {
    const s = segs[i];
    if (s === '.' || s === '') {
      if (i === segs.length - 1) out.push('');
      continue;
    }
    if (s === '..') {
      if (out.length > 0) out.pop();
      continue;
    }
    out.push(s);
  }
  return origin + '/' + out.join('/');
}

/** 去标签取纯文本，用于列表摘要。 */
export function plainText(html: string): string {
  const s = (html || '').trim();
  if (!s) return '';
  if (s.indexOf('<') < 0) return cleanText(decodeEntities(s));
  const body = parseHtml(s);
  return cleanText(innerText(body));
}

export function firstImageInHtml(html: string): string {
  const m = /<img[^>]+(?:data-src|data-original|src)\s*=\s*["']([^"']+)["']/i.exec(html || '');
  return m ? decodeEntities(m[1]).trim() : '';
}

function itemImage(node: XmlNode, contentHtml: string, base: string): string {
  const enclosure = direct(node, 'enclosure');
  if (enclosure) {
    const type = attr(enclosure, 'type');
    const url = attr(enclosure, 'url');
    if (url && (!type || type.indexOf('image') >= 0)) return resolveUrl(base, url);
  }
  const media = direct(node, 'content') || direct(node, 'thumbnail');
  if (media) {
    const url = attr(media, 'url');
    if (url) return resolveUrl(base, url);
  }
  const inHtml = firstImageInHtml(contentHtml);
  return inHtml ? resolveUrl(base, inHtml) : '';
}

function fallbackTitle(item: ParsedFeedItem): string {
  return item.title || plainText(item.summary).substring(0, 40) || '无标题';
}

function guidOf(node: XmlNode, link: string, title: string): string {
  const guidNode = direct(node, 'guid') || direct(node, 'id');
  const guid = guidNode ? cleanText(rawText(guidNode)) : '';
  return guid || link || feedItemKey('', '', title);
}

function parseRss(root: XmlNode, base: string, format: FeedFormat): ParsedFeed {
  const channel = deep(root, 'channel') || root;
  const items = all(root, 'item');
  const out: ParsedFeedItem[] = [];
  for (let i = 0; i < items.length; i++) {
    const node = items[i];
    const title = directText(node, ['title']);
    let link = directText(node, ['link']);
    if (!link) {
      const atomLink = direct(node, 'link');
      link = atomLink ? attr(atomLink, 'href') : '';
    }
    if (!link) {
      // 少数解析器会把 <link> 的文本留给父节点；这里兜底
      const t = cleanText(node.text);
      if (isHttpLink(t)) link = t;
    }
    link = resolveUrl(base, link);
    const description = rawText(direct(node, 'description'));
    const encoded = rawText(direct(node, 'encoded')) || rawText(direct(node, 'content'));
    const contentHtml = encoded || description;
    const item: ParsedFeedItem = {
      guid: guidOf(node, link, title),
      title: cleanText(title),
      link: link,
      author: directText(node, ['creator', 'author', 'managingeditor']),
      publishedAt: parseFeedDate(directText(node, ['pubdate', 'date', 'updated', 'published'])),
      summary: plainText(description || contentHtml).substring(0, 240),
      contentHtml: contentHtml,
      imageUrl: itemImage(node, contentHtml, base)
    };
    item.title = fallbackTitle(item);
    out.push(item);
  }
  return {
    format: format,
    title: cleanText(directText(channel, ['title'])) || '未命名订阅',
    siteUrl: resolveUrl(base, directText(channel, ['link']) || nodeAttr(direct(channel, 'link'), 'href')),
    description: plainText(directText(channel, ['description', 'subtitle'])).substring(0, 240),
    items: out
  };
}

function isHttpLink(s: string): boolean {
  return /^https?:\/\//i.test(s);
}

function atomLink(node: XmlNode): string {
  const links = node.children.filter((n: XmlNode): boolean => n.name === 'link');
  let alternate = '';
  for (let i = 0; i < links.length; i++) {
    const href = attr(links[i], 'href');
    if (!href) continue;
    const rel = attr(links[i], 'rel');
    if (!rel || rel === 'alternate') {
      if (!alternate) alternate = href;
    }
  }
  return alternate || (links.length > 0 ? attr(links[0], 'href') : '');
}

function atomEntryText(node: XmlNode, name: string): string {
  const hit = direct(node, name);
  if (!hit) return '';
  return rawText(hit);
}

function parseAtom(root: XmlNode, base: string): ParsedFeed {
  const entries = root.children.filter((n: XmlNode): boolean => n.name === 'entry');
  const out: ParsedFeedItem[] = [];
  for (let i = 0; i < entries.length; i++) {
    const node = entries[i];
    const title = cleanText(atomEntryText(node, 'title'));
    const link = resolveUrl(base, atomLink(node));
    const content = atomEntryText(node, 'content') || atomEntryText(node, 'summary');
    const summary = atomEntryText(node, 'summary') || content;
    const authorNode = direct(node, 'author');
    const item: ParsedFeedItem = {
      guid: guidOf(node, link, title),
      title: title,
      link: link,
      author: authorNode ? cleanText(directText(authorNode, ['name'])) : '',
      publishedAt: parseFeedDate(atomEntryText(node, 'published') || atomEntryText(node, 'updated')),
      summary: plainText(summary).substring(0, 240),
      contentHtml: content,
      imageUrl: itemImage(node, content, base)
    };
    item.title = fallbackTitle(item);
    out.push(item);
  }
  return {
    format: 'atom',
    title: cleanText(atomEntryText(root, 'title')) || '未命名订阅',
    siteUrl: resolveUrl(base, atomLink(root)),
    description: plainText(atomEntryText(root, 'subtitle')).substring(0, 240),
    items: out
  };
}

function parseJsonFeed(text: string, base: string): ParsedFeed | null {
  let doc: JsonFeedDoc;
  try {
    doc = JSON.parse(text) as JsonFeedDoc;
  } catch (_e) {
    return null;
  }
  if (!doc || !doc.items || !(doc.items instanceof Array)) return null;
  const out: ParsedFeedItem[] = [];
  for (let i = 0; i < doc.items.length; i++) {
    const raw = doc.items[i];
    if (!raw) continue;
    const link = resolveUrl(base, raw.url || raw.external_url || '');
    const title = cleanText(raw.title || '');
    const content = raw.content_html || raw.content_text || '';
    const authors = raw.authors && raw.authors.length > 0 ? raw.authors[0] : raw.author;
    const item: ParsedFeedItem = {
      guid: raw.id || link || feedItemKey('', '', title),
      title: title,
      link: link,
      author: authors && authors.name ? cleanText(authors.name) : '',
      publishedAt: parseFeedDate(raw.date_published || raw.date_modified || ''),
      summary: plainText(raw.summary || content).substring(0, 240),
      contentHtml: content,
      imageUrl: raw.image ? resolveUrl(base, raw.image) : resolveUrl(base, firstImageInHtml(content))
    };
    item.title = fallbackTitle(item);
    out.push(item);
  }
  return {
    format: 'json',
    title: cleanText(doc.title || '') || '未命名订阅',
    siteUrl: resolveUrl(base, doc.home_page_url || ''),
    description: plainText(doc.description || '').substring(0, 240),
    items: out
  };
}

/** 主入口：text 可以是 XML 或 JSON Feed，baseUrl 用于补全相对地址。 */
export function parseFeed(text: string, baseUrl: string): ParsedFeed | null {
  const body = (text || '').replace(/^\uFEFF/, '').trim();
  if (!body) return null;
  if (body.charAt(0) === '{') {
    return parseJsonFeed(body, baseUrl);
  }
  const root = parseXml(body);
  if (!root) return null;
  const el = firstElement(root);
  if (!el) return null;
  if (el.name === 'feed') return parseAtom(el, baseUrl);
  if (el.name === 'rss' || el.name === 'rdf') return parseRss(el, baseUrl, 'rss');
  // 有些源直接给一个 <channel>
  if (el.name === 'channel') return parseRss(el, baseUrl, 'rss');
  return null;
}

/** 从网页 <link rel="alternate"> 里发现订阅地址。 */
export function discoverFeeds(html: string, pageUrl: string): string[] {
  const body = parseHtml(html || '');
  const links = all(body, 'link');
  const out: string[] = [];
  for (let i = 0; i < links.length; i++) {
    const rel = attr(links[i], 'rel').toLowerCase();
    const type = attr(links[i], 'type').toLowerCase();
    const href = attr(links[i], 'href');
    if (!href || rel.indexOf('alternate') < 0) continue;
    if (type.indexOf('rss') < 0 && type.indexOf('atom') < 0 && type.indexOf('json') < 0) continue;
    const abs = resolveUrl(pageUrl, href);
    if (abs && out.indexOf(abs) < 0) out.push(abs);
  }
  return out;
}
