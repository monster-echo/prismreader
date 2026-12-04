/**
 * 订阅源领域模型（纯 TypeScript，平台无关）。
 * 解析器、OPML、正文提取、宿主机单测都只认这一份。
 */

export type FeedFormat = 'rss' | 'atom' | 'json';

export interface ParsedFeedItem {
  /** 源站给的稳定 id；没有时用 link / 标题哈希兜底 */
  guid: string;
  title: string;
  link: string;
  author: string;
  /** 毫秒时间戳；0 = 源里没有日期 */
  publishedAt: number;
  /** 纯文本摘要，已去标签、截断 */
  summary: string;
  /** 原始正文 HTML（RSS content:encoded / Atom content / JSON content_html） */
  contentHtml: string;
  /** 列表里可直接显示的缩略图 */
  imageUrl: string;
}

export interface ParsedFeed {
  format: FeedFormat;
  title: string;
  siteUrl: string;
  description: string;
  items: ParsedFeedItem[];
}

/** 一条订阅源。 */
export interface FeedRecord {
  id: string;
  url: string;
  title: string;
  siteUrl: string;
  description: string;
  error: string;
  lastFetchedAt: number;
  etag: string;
  lastModified: string;
  createdAt: number;
  sortOrder: number;
}

/** 一篇文章的列表项。正文在打开时按需抓取，存到 contentPath。 */
export interface FeedItemRecord {
  id: string;
  feedId: string;
  guid: string;
  title: string;
  author: string;
  link: string;
  publishedAt: number;
  summary: string;
  imageUrl: string;
  contentPath: string;
  read: boolean;
  starred: boolean;
  fetchedAt: number;
  /** 章内扁平偏移，用于恢复阅读位置 */
  position: number;
  progress: number;
}

/** OPML 里的一条源。 */
export interface OpmlFeed {
  title: string;
  url: string;
}

export interface OpmlDocument {
  title: string;
  feeds: OpmlFeed[];
}

/** 正文抓取结果：清洗后的正文 + 页面元信息。 */
export interface ArticleExtractResult {
  title: string;
  author: string;
  publishedAt: number;
  /** 已在正文容器内清洗、补全图片的 HTML */
  html: string;
}

export function feedItemKey(guid: string, link: string, title: string): string {
  const base = (guid || link || title || '').trim();
  let h = 2166136261;
  for (let i = 0; i < base.length; i++) {
    h ^= base.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return (h >>> 0).toString(16) + '-' + base.length.toString(16);
}

export function isHttpUrl(s: string): boolean {
  return /^https?:\/\//i.test(s.trim());
}
