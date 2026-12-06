/**
 * 领域模型（纯 TypeScript，平台无关）。数据层、备份、导出、单测都认这一份；
 * ArkTS 侧（Types.ets）从这里导入类型，带装饰器的设置类仍在 Types.ets。
 */

export type BookFormat = 'epub' | 'txt' | 'pdf' | 'md' | 'cbz' | 'mobi';
export type ProTier = 'free' | 'pro';
export type AnnotationType = 'bookmark' | 'highlight' | 'note';
export type AnnotationColor = 'yellow' | 'green' | 'blue' | 'pink';
export type PageMode = 'cover' | 'slide' | 'curl' | 'scroll';
export type TextAlignMode = 'justify' | 'left';
export type ShelfSort = 'recent' | 'added' | 'title';
export type ShelfFilter = 'all' | 'reading' | 'finished' | 'epub' | 'txt' | 'pdf' | 'md' | 'cbz' | 'mobi';
export type PdfDirection = 'vertical' | 'horizontal';
export type ThemeMode = 'light' | 'dark' | 'system';

/**
 * 阅读位置锚点：与排版无关，字号 / 行距 / 窗口变了仍然有效。
 * chapter = 章节序号；start = 章内扁平文本的 UTF-16 偏移（PDF 用 page）。
 * excerpt 是锚点处原文片段，万一章节内容变化（换了修订版）可用它在附近重新吸附。
 */
export interface ReadingLocator {
  chapter: number;
  start: number;
  page: number;
  excerpt: string;
}

export interface BookRecord {
  id: string;
  title: string;
  author: string;
  format: BookFormat;
  /** 授权 URI（file://docs/...）；文件夹索引的书靠它原地读取 */
  uri: string;
  /** 沙盒内可直接打开的路径；为空表示只能通过 uri 读取 */
  localPath: string;
  fileHash: string;
  fileSize: number;
  coverPath: string;
  description: string;
  /** 内容分类：EPUB dc:subject / PDF subject+keywords / 用户手动编辑；空数组 = 未分类 */
  subjects: string[];
  groupIds: string[];
  progress: number;
  locator: ReadingLocator;
  chapterTitle: string;
  totalReadMs: number;
  lastReadAt: number;
  addedAt: number;
  finished: boolean;
  /** 来自「授权文件夹」索引：原地读取，不占额外空间，但文件可能被用户移动 / 删除 */
  fromFolder: boolean;
  /** 最近一次打开时文件已不可达（授权失效或被移动） */
  missing: boolean;
}

export interface AnnotationRecord {
  id: string;
  bookId: string;
  type: AnnotationType;
  chapter: number;
  /** 章内扁平文本的 UTF-16 偏移，[start, end)；书签 start === end */
  start: number;
  end: number;
  quoteText: string;
  noteText: string;
  color: AnnotationColor;
  createdAt: number;
}

export interface ShelfGroup {
  id: string;
  name: string;
  createdAt: number;
}

/** 用户导入的自定义字体（Pro）。family 是注册到排版引擎里的名字。 */
export interface CustomFont {
  id: string;
  displayName: string;
  /** 恒为空串占位：实际用 Typeface.makeFromFile(path) 直接指定文件 */
  family: string;
  /** 沙盒内路径 */
  path: string;
}

export interface SearchHit {
  chapter: number;
  start: number;
  end: number;
  /** 命中前的文字 */
  before: string;
  /** 命中的文字 */
  match: string;
  after: string;
}

export interface ReadStatDay {
  day: string;
  ms: number;
}

export function newLocator(chapter: number = 0, start: number = 0, page: number = 0): ReadingLocator {
  return { chapter: chapter, start: start, page: page, excerpt: '' };
}

export function cloneLocator(l: ReadingLocator): ReadingLocator {
  return { chapter: l.chapter, start: l.start, page: l.page, excerpt: l.excerpt };
}

/** 深拷贝一条书记录（分组列表与阅读位置都复制，互不影响）。 */
export function cloneBook(b: BookRecord): BookRecord {
  return {
    id: b.id, title: b.title, author: b.author, format: b.format, uri: b.uri, localPath: b.localPath,
    fileHash: b.fileHash, fileSize: b.fileSize, coverPath: b.coverPath, description: b.description,
    subjects: b.subjects.slice(), groupIds: b.groupIds.slice(), progress: b.progress, locator: cloneLocator(b.locator),
    chapterTitle: b.chapterTitle, totalReadMs: b.totalReadMs, lastReadAt: b.lastReadAt, addedAt: b.addedAt,
    finished: b.finished, fromFolder: b.fromFolder, missing: b.missing
  };
}

export function cloneAnnotation(a: AnnotationRecord): AnnotationRecord {
  return {
    id: a.id, bookId: a.bookId, type: a.type, chapter: a.chapter, start: a.start, end: a.end,
    quoteText: a.quoteText, noteText: a.noteText, color: a.color, createdAt: a.createdAt
  };
}

export function formatPercent(progress: number): string {
  const p = Math.round(Math.min(1, Math.max(0, progress)) * 100);
  return `${p}%`;
}

export function formatDuration(ms: number): string {
  if (ms < 60000) return ms > 0 ? '<1 分钟' : '0 分钟';
  const minutes = Math.round(ms / 60000);
  if (minutes < 60) return `${minutes} 分钟`;
  const hours = Math.floor(minutes / 60);
  const rest = minutes % 60;
  return rest > 0 ? `${hours} 小时 ${rest} 分钟` : `${hours} 小时`;
}

export function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  const kb = bytes / 1024;
  if (kb < 1024) return `${kb.toFixed(0)} KB`;
  const mb = kb / 1024;
  if (mb < 1024) return `${mb.toFixed(1)} MB`;
  return `${(mb / 1024).toFixed(2)} GB`;
}

/** 把时间戳格式化成 2026-11-28 / 11-28 14:05 这类本地展示串。 */
export function formatDate(ts: number, withTime: boolean = false): string {
  if (ts <= 0) return '';
  const d = new Date(ts);
  const pad = (n: number): string => (n < 10 ? `0${n}` : `${n}`);
  const date = `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
  if (!withTime) return date;
  return `${date.slice(5)} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

/** 时间戳 → 本地日期键（阅读时长按天聚合用）。 */
export function dayKey(ts: number): string {
  return formatDate(ts, false);
}

export function formatBookSize(bytes: number): string {
  return bytes > 0 ? formatBytes(bytes) : '';
}

/**
 * 估算本书预计剩余阅读时间（分钟）。
 * 优先按本人历史阅读速度（totalReadMs / progress）估算；进度/时长不足时按剩余内容量兜底。
 */
export function estimateRemainMinutes(progress: number, totalReadMs: number, remainFallbackMin: number): number {
  const p = Math.min(1, Math.max(0, progress));
  if (p >= 0.995) return 0;
  if (totalReadMs >= 60000 && p >= 0.02) {
    const totalEstMs = totalReadMs / p;
    const remainMs = Math.max(0, totalEstMs * (1 - p));
    return Math.max(1, Math.round(remainMs / 60000));
  }
  return Math.max(0, Math.round(remainFallbackMin));
}

export function formatRemainEta(minutes: number): string {
  if (minutes <= 0) return '';
  if (minutes < 60) return `预计还需 ${minutes} 分钟`;
  const h = Math.floor(minutes / 60);
  const m = minutes % 60;
  return m > 0 ? `预计还需 ${h} 小时 ${m} 分钟` : `预计还需 ${h} 小时`;
}
