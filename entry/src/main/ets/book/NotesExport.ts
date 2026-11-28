/**
 * 划线与批注 → Markdown。纯 TypeScript。
 * 输出是「标准 Markdown」：章节用二级标题、原文用引用块、批注单独一行，
 * Obsidian / Notion / Typora 打开即用。
 */
import { AnnotationRecord, formatDate } from './Model';

export interface ExportBookInfo {
  id: string;
  title: string;
  author: string;
}

export interface ExportStats {
  highlights: number;
  notes: number;
  bookmarks: number;
}

function escapeHeading(text: string): string {
  return text.replace(/[\r\n]+/g, ' ').trim();
}

function quoteBlock(text: string): string {
  const lines = text.replace(/\s+/g, ' ').trim().split('\n');
  return lines.map((l: string): string => `> ${l.trim()}`).join('\n\n');
}

/**
 * 一本书的笔记 → Markdown。chapterTitle 把章序号换成章名（拿不到时回退「第 N 章」）。
 */
export function bookNotesToMarkdown(book: ExportBookInfo, annotations: AnnotationRecord[],
  chapterTitle: (chapter: number) => string, exportedAt: number = Date.now()): string {
  const stats = countAnnotations(annotations);
  const byChapter = groupByChapter(annotations);
  const out: string[] = [];
  out.push(`# 《${escapeHeading(book.title)}》阅读笔记`);
  out.push('');
  if (book.author) {
    out.push(`> 作者：${escapeHeading(book.author)}`);
    out.push('>');
  }
  out.push(`> 导出时间：${formatDate(exportedAt, true).replace('T', ' ')}　·　${stats.highlights} 条划线 · ${stats.notes} 条批注`);
  out.push('');
  out.push('---');
  out.push('');
  for (let c = 0; c < byChapter.length; c++) {
    const list = byChapter[c];
    if (!list.some((a: AnnotationRecord): boolean => a.type !== 'bookmark')) continue;
    out.push(`## ${escapeHeading(chapterTitle(c))}`);
    out.push('');
    list.sort((a: AnnotationRecord, b: AnnotationRecord): number => a.start - b.start);
    for (let i = 0; i < list.length; i++) {
      const a = list[i];
      if (a.type === 'bookmark') continue;
      if (a.quoteText) {
        out.push(quoteBlock(a.quoteText));
        out.push('');
      }
      if (a.noteText) {
        out.push(`**批注**：${a.noteText.replace(/\s+/g, ' ').trim()}`);
        out.push('');
      }
    }
    out.push('---');
    out.push('');
  }
  if (stats.bookmarks > 0) {
    const marks = annotations.filter((a: AnnotationRecord): boolean => a.type === 'bookmark');
    out.push('## 书签');
    out.push('');
    for (let i = 0; i < marks.length; i++) {
      out.push(`- ${escapeHeading(chapterTitle(marks[i].chapter))}${marks[i].quoteText ? '：' + escapeHeading(marks[i].quoteText) : ''}`);
    }
    out.push('');
  }
  return out.join('\n');
}

export function countAnnotations(annotations: AnnotationRecord[]): ExportStats {
  const stats: ExportStats = { highlights: 0, notes: 0, bookmarks: 0 };
  for (let i = 0; i < annotations.length; i++) {
    const a = annotations[i];
    if (a.type === 'bookmark') stats.bookmarks++;
    else if (a.noteText) stats.notes++;
    else stats.highlights++;
  }
  return stats;
}

/** 按章序号分桶；返回数组的下标就是章序号（中间的空章也是空数组）。 */
export function groupByChapter(annotations: AnnotationRecord[]): AnnotationRecord[][] {
  let max = -1;
  for (let i = 0; i < annotations.length; i++) {
    if (annotations[i].chapter > max) max = annotations[i].chapter;
  }
  const out: AnnotationRecord[][] = [];
  for (let c = 0; c <= max; c++) out.push([]);
  for (let i = 0; i < annotations.length; i++) {
    const a = annotations[i];
    if (a.chapter >= 0 && a.chapter < out.length) out[a.chapter].push(a);
  }
  return out;
}
