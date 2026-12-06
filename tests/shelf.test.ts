import { suite, ok, eq } from './harness';
import {
  GROUP_FILTER_PREFIX,
  SUBJECT_FILTER_PREFIX,
  UNCATEGORIZED_FILTER,
  continueCandidate,
  filterBooks,
  formatLabel,
  formatSize,
  searchBooks,
  shelfSubtitle,
  sortBooks,
  subjectCounts,
  uncategorizedCount
} from '../entry/src/main/ets/book/ShelfLogic';
import { BookRecord, newLocator } from '../entry/src/main/ets/book/Model';

function book(id: string, title: string, author: string, format: string, addedAt: number, lastReadAt: number,
  progress: number, extra: Partial<BookRecord> = {}): BookRecord {
  const b: BookRecord = {
    id: id, title: title, author: author, format: format as BookRecord['format'], uri: 'file://docs/' + id,
    localPath: '/data/' + id, fileHash: id, fileSize: 1024, coverPath: '', description: '', subjects: [], groupIds: [],
    progress: progress, locator: newLocator(0, 0), chapterTitle: '', totalReadMs: 0, lastReadAt: lastReadAt,
    addedAt: addedAt, finished: false, fromFolder: false, missing: false
  };
  return Object.assign(b, extra) as BookRecord;
}

const books: BookRecord[] = [
  book('a', '设计心理学', '诺曼', 'epub', 100, 900, 0.42, { subjects: ['历史', '设计'] }),
  book('b', '深入理解计算机系统', 'Bryant', 'pdf', 200, 0, 0, { subjects: ['技术'] }),
  book('c', '三体全集', '刘慈欣', 'txt', 300, 1200, 0.78, { groupIds: ['g1'], subjects: ['科幻'] }),
  book('d', '人类简史', '赫拉利', 'epub', 400, 500, 1, { finished: true, subjects: ['历史'] }),
  book('e', '旧书', '作者', 'txt', 500, 0, 0, { missing: true })
];

const extraBooks: BookRecord[] = [
  book('f', '设计笔记', '李雷', 'md', 600, 0, 0),
  book('g', '七龙珠', '鸟山明', 'cbz', 700, 0, 0),
  book('h', '基地', '阿西莫夫', 'mobi', 800, 0, 0)
];

suite('shelf sort', () => {
  eq(sortBooks(books, 'recent').map((b: BookRecord): string => b.id), ['c', 'a', 'd', 'e', 'b'], 'recent first, unread by added');
  eq(sortBooks(books, 'added').map((b: BookRecord): string => b.id), ['e', 'd', 'c', 'b', 'a'], 'added desc');
  eq(sortBooks(books, 'title').map((b: BookRecord): string => b.id), ['e', 'd', 'c', 'a', 'b'], 'title localeCompare');
});

suite('shelf filter', () => {
  eq(filterBooks(books, 'all').length, 5, 'all');
  eq(filterBooks(books, 'reading').map((b: BookRecord): string => b.id), ['a', 'c'], 'in progress excludes finished/unread');
  eq(filterBooks(books, 'finished').map((b: BookRecord): string => b.id), ['d'], 'finished');
  eq(filterBooks(books, 'epub').map((b: BookRecord): string => b.id), ['a', 'd'], 'format epub');
  eq(filterBooks(books, 'pdf').map((b: BookRecord): string => b.id), ['b'], 'format pdf');
  eq(filterBooks(books, GROUP_FILTER_PREFIX + 'g1').map((b: BookRecord): string => b.id), ['c'], 'custom group');
  eq(filterBooks(books, SUBJECT_FILTER_PREFIX + '历史').map((b: BookRecord): string => b.id), ['a', 'd'], 'subject');
  eq(filterBooks(books, UNCATEGORIZED_FILTER).map((b: BookRecord): string => b.id), ['e'], 'uncategorized');
  eq(subjectCounts(books).map((s): string => `${s.name}:${s.count}`), ['历史:2', '技术:1', '科幻:1', '设计:1'], 'counts');
  eq(uncategorizedCount(books), 1, 'uncategorized count');
});

suite('shelf search', () => {
  eq(searchBooks(books, '诺曼').map((b: BookRecord): string => b.id), ['a'], 'by author');
  eq(searchBooks(books, '设计').map((b: BookRecord): string => b.id), ['a'], 'by title');
  eq(searchBooks(books, '刘 三体').map((b: BookRecord): string => b.id), ['c'], 'all terms must match');
  eq(searchBooks(books, '历史').map((b: BookRecord): string => b.id), ['a', 'd'], 'by subject');
  eq(searchBooks(books, '  ').length, 5, 'blank returns all');
});

suite('continue card', () => {
  eq(continueCandidate(books)?.id, 'c', 'latest unfinished read');
  eq(continueCandidate([]), null, 'empty shelf');
  eq(continueCandidate([book('x', 'x', '', 'epub', 1, 10, 1, { finished: true })]), null, 'finished skipped');
  eq(continueCandidate([book('y', 'y', '', 'epub', 1, 10, 0.3, { missing: true })]), null, 'missing skipped');
});

suite('shelf labels', () => {
  eq(formatLabel('epub'), 'EPUB', 'epub label');
  eq(formatLabel('pdf'), 'PDF', 'pdf label');
  eq(formatLabel('txt'), 'TXT', 'txt label');
  eq(formatLabel('md'), 'MD', 'md label');
  eq(formatLabel('cbz'), 'CBZ', 'cbz label');
  eq(formatLabel('mobi'), 'MOBI', 'mobi label');
  eq(filterBooks(extraBooks, 'md').map((b: BookRecord): string => b.id), ['f'], 'format md');
  eq(filterBooks(extraBooks, 'cbz').map((b: BookRecord): string => b.id), ['g'], 'format cbz');
  eq(filterBooks(extraBooks, 'mobi').map((b: BookRecord): string => b.id), ['h'], 'format mobi');
  eq(shelfSubtitle(books[0]), '已读 42%', 'progress subtitle');
  eq(shelfSubtitle(books[3]), '已读完', 'finished subtitle');
  eq(shelfSubtitle(books[1]), 'Bryant', 'author for unread');
  eq(shelfSubtitle(books[4]), '文件已失效', 'missing subtitle');
  eq(formatSize(1536), '2 KB', 'size kb');
  eq(formatSize(3 * 1024 * 1024), '3.0 MB', 'size mb');
  ok(formatSize(0) === '0 B', 'size zero');
});
