/** 书架的排序 / 筛选 / 搜索。纯 TypeScript，可在宿主机单测。 */
import { BookRecord, ShelfFilter, ShelfSort } from './Model';

export function sortBooks(books: BookRecord[], sort: ShelfSort): BookRecord[] {
  const out = books.slice();
  if (sort === 'title') {
    out.sort((a: BookRecord, b: BookRecord): number => a.title.localeCompare(b.title, 'zh-CN'));
  } else if (sort === 'added') {
    out.sort((a: BookRecord, b: BookRecord): number => b.addedAt - a.addedAt);
  } else {
    // 最近阅读：读过的按 lastReadAt 倒序，没读过的排在后面按加入时间
    out.sort((a: BookRecord, b: BookRecord): number => {
      const la = a.lastReadAt > 0 ? a.lastReadAt : 0;
      const lb = b.lastReadAt > 0 ? b.lastReadAt : 0;
      if (la !== lb) return lb - la;
      return b.addedAt - a.addedAt;
    });
  }
  return out;
}

export const GROUP_FILTER_PREFIX = 'g:';

/** filter：'all' | 'reading' | 'finished' | 'epub' | 'txt' | 'pdf' | 'g:<groupId>' */
export function filterBooks(books: BookRecord[], filter: string): BookRecord[] {
  if (!filter || filter === 'all') return books.slice();
  if (filter.indexOf(GROUP_FILTER_PREFIX) === 0) {
    const gid = filter.substring(GROUP_FILTER_PREFIX.length);
    return books.filter((b: BookRecord): boolean => b.groupIds.indexOf(gid) >= 0);
  }
  const f = filter as ShelfFilter;
  return books.filter((b: BookRecord): boolean => {
    if (f === 'reading') return b.lastReadAt > 0 && !b.finished && b.progress < 0.995;
    if (f === 'finished') return b.finished || b.progress >= 0.995;
    return b.format === f;
  });
}

export function searchBooks(books: BookRecord[], query: string): BookRecord[] {
  const q = (query || '').trim().toLowerCase();
  if (!q) return books;
  const terms = q.split(/\s+/).filter((s: string): boolean => s.length > 0);
  return books.filter((b: BookRecord): boolean => {
    const hay = `${b.title}\n${b.author}`.toLowerCase();
    for (let i = 0; i < terms.length; i++) {
      if (hay.indexOf(terms[i]) < 0) return false;
    }
    return true;
  });
}

/** 「继续阅读」卡片：最近读过、还没读完的那本。 */
export function continueCandidate(books: BookRecord[]): BookRecord | null {
  let best: BookRecord | null = null;
  for (let i = 0; i < books.length; i++) {
    const b = books[i];
    if (b.lastReadAt <= 0 || b.missing || b.finished || b.progress >= 0.995) continue;
    if (!best || b.lastReadAt > best.lastReadAt) best = b;
  }
  return best;
}

export function formatLabel(format: string): string {
  if (format === 'epub') return 'EPUB';
  if (format === 'pdf') return 'PDF';
  return 'TXT';
}

/** 书架卡片上的副标题：优先显示阅读进度，没读过显示作者 / 文件大小。 */
export function shelfSubtitle(book: BookRecord): string {
  if (book.missing) return '文件已失效';
  if (book.lastReadAt > 0 && book.progress > 0) {
    if (book.finished || book.progress >= 0.995) return '已读完';
    return `已读 ${Math.round(book.progress * 100)}%`;
  }
  if (book.author) return book.author;
  return book.fileSize > 0 ? formatSize(book.fileSize) : '未读';
}

export function formatSize(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  const kb = bytes / 1024;
  if (kb < 1024) return `${kb.toFixed(0)} KB`;
  const mb = kb / 1024;
  if (mb < 1024) return `${mb.toFixed(1)} MB`;
  return `${(mb / 1024).toFixed(2)} GB`;
}
