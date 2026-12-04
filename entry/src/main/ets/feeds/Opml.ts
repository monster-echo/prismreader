/**
 * OPML 2.0 导入 / 导出。纯 TypeScript。
 * 导入只做一件事：把 outline 里的 xmlUrl + text/title 抓出来；嵌套分组递归展开。
 */
import { XmlNode, attr, parseXml } from '../book/XmlParser';
import { FeedRecord, OpmlDocument, OpmlFeed } from './FeedModel';

function directText(node: XmlNode, names: string[]): string {
  for (let i = 0; i < names.length; i++) {
    const v = attr(node, names[i]);
    if (v && v.trim()) return v.trim();
  }
  return '';
}

function walkOutline(node: XmlNode, out: OpmlFeed[]): void {
  for (let i = 0; i < node.children.length; i++) {
    const child = node.children[i];
    if (child.name === 'outline') {
      const url = directText(child, ['xmlUrl', 'xmlurl']);
      if (url) {
        const title = directText(child, ['text', 'title']) || url;
        out.push({ title: title, url: url });
      }
      walkOutline(child, out);
    } else {
      walkOutline(child, out);
    }
  }
}

export function parseOpml(text: string): OpmlDocument {
  const empty: OpmlDocument = { title: '', feeds: [] };
  const root = parseXml((text || '').replace(/^\uFEFF/, ''));
  if (!root) return empty;
  const body = findFirst(root, 'body');
  if (!body) return empty;
  const head = findFirst(root, 'head');
  const title = head ? findText(head, 'title') : '';
  const feeds: OpmlFeed[] = [];
  walkOutline(body, feeds);
  return { title: title, feeds: feeds };
}

function findFirst(node: XmlNode, name: string): XmlNode | null {
  if (node.name === name) return node;
  for (let i = 0; i < node.children.length; i++) {
    const hit = findFirst(node.children[i], name);
    if (hit) return hit;
  }
  return null;
}

function findText(node: XmlNode, name: string): string {
  const hit = findFirst(node, name);
  if (!hit) return '';
  return hit.text.trim();
}

function esc(s: string): string {
  return (s || '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

/** 导出为可被 Feedly / Inoreader / NetNewsWire 接受的 OPML 2.0。 */
export function buildOpml(feeds: FeedRecord[], title: string = '棱镜阅读器订阅'): string {
  const lines: string[] = [];
  lines.push('<?xml version="1.0" encoding="UTF-8"?>');
  lines.push('<opml version="2.0">');
  lines.push('  <head>');
  lines.push(`    <title>${esc(title)}</title>`);
  lines.push('  </head>');
  lines.push('  <body>');
  for (let i = 0; i < feeds.length; i++) {
    const f = feeds[i];
    lines.push(`    <outline type="rss" text="${esc(f.title || f.url)}" title="${esc(f.title || f.url)}" xmlUrl="${esc(f.url)}"` +
      (f.siteUrl ? ` htmlUrl="${esc(f.siteUrl)}"` : '') + ' />');
  }
  lines.push('  </body>');
  lines.push('</opml>');
  return lines.join('\n');
}
