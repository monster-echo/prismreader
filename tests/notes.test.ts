import { suite, ok, eq } from './harness';
import { bookNotesToMarkdown, countAnnotations, groupByChapter } from '../entry/src/main/ets/book/NotesExport';
import { buildBackup, parseBackup, previewBackup, mergeBackup, BackupData, BackupBundle } from '../entry/src/main/ets/book/BackupFormat';
import { searchInText } from '../entry/src/main/ets/book/TextSearch';
import { AnnotationRecord, BookRecord, newLocator, formatDuration, formatBytes, estimateRemainMinutes, formatRemainEta } from '../entry/src/main/ets/book/Model';

function ann(id: string, book: string, chapter: number, start: number, type: string, quote: string, note: string = ''): AnnotationRecord {
  return { id: id, bookId: book, type: type as AnnotationRecord['type'], chapter: chapter, start: start, end: start + quote.length,
    quoteText: quote, noteText: note, color: 'yellow', createdAt: 1000 + start };
}

function book(id: string, lastReadAt: number, groups: string[] = []): BookRecord {
  return { id: id, title: '书 ' + id, author: '作者', format: 'epub', uri: 'file://docs/' + id, localPath: '/data/' + id,
    fileHash: id, fileSize: 10, coverPath: '/c/' + id, description: '简介', subjects: [], groupIds: groups, progress: 0.4,
    locator: newLocator(2, 300), chapterTitle: '第三章', totalReadMs: 5000, lastReadAt: lastReadAt, addedAt: 1,
    finished: false, fromFolder: false, missing: false };
}

suite('Markdown export', () => {
  const list = [
    ann('a2', 'b', 0, 20, 'highlight', '第二句原文'),
    ann('a1', 'b', 0, 0, 'highlight', '第一句原文', '这是批注'),
    ann('a3', 'b', 2, 0, 'note', '另一章的引用', '带批注的'),
    ann('m1', 'b', 1, 0, 'bookmark', '')
  ];
  const md = bookNotesToMarkdown({ id: 'b', title: '设计心理学', author: '诺曼' }, list, (c: number): string => ['第一章', '第二章', '第三章'][c], 1795823879560);
  const lines = md.split('\n');
  eq(lines[0], '# 《设计心理学》阅读笔记', 'title heading');
  ok(md.indexOf('> 作者：诺曼') >= 0, 'author quote');
  ok(md.indexOf('## 第一章') >= 0 && md.indexOf('## 第三章') >= 0 && md.indexOf('## 第二章') < 0, 'only chapters with notes');
  const i1 = md.indexOf('> 第一句原文');
  const i2 = md.indexOf('> 第二句原文');
  ok(i1 >= 0 && i2 > i1, 'quotes ordered by position');
  ok(md.indexOf('**批注**：这是批注') > i1 && md.indexOf('**批注**：这是批注') < i2, 'note follows its quote');
  ok(md.indexOf('## 书签') >= 0 && md.indexOf('- 第二章') >= 0, 'bookmarks listed at the end');
  const stats = countAnnotations(list);
  eq(stats, { highlights: 1, notes: 2, bookmarks: 1 }, 'stats count');
  eq(groupByChapter(list).length, 3, 'group buckets up to max chapter');
});

suite('backup roundtrip', () => {
  const categorized = book('A', 100, ['g1']);
  categorized.subjects = ['历史', '技术'];
  const data: BackupData = {
    groups: [{ id: 'g1', name: '技术', createdAt: 5 }],
    books: [categorized, book('B', 200)],
    annotations: [ann('a1', 'A', 0, 0, 'highlight', '原文'), ann('a2', 'B', 1, 5, 'note', 'x', 'n')],
    readStats: [{ day: '2026-11-28', ms: 60000 }]
  };
  const json = buildBackup(data, '{"fontSizeVp":20}');
  const parsed = parseBackup(json);
  ok(parsed.ok, 'parse ok');
  const b = parsed.bundle as BackupBundle;
  eq(b.app, 'prism-reader', 'app tag');
  eq(b.schema, 1, 'schema');
  eq(b.books.length, 2, 'books');
  eq(b.books[0].localPath, '', 'sandbox path not carried');
  eq(b.books[0].missing, true, 'restored books start as missing until relinked');
  eq(b.books[0].subjects, ['历史', '技术'], 'subjects survive backup');
  eq(b.annotations.length, 2, 'annotations');
  eq(b.settings, '{"fontSizeVp":20}', 'settings json preserved');
  eq(previewBackup(b), { books: 2, annotations: 2, groups: 1, statDays: 1, exportedAt: b.exportedAt }, 'preview');
  ok(parseBackup('{"app":"other"}').ok === false, 'foreign file rejected');
  ok(parseBackup('{broken').ok === false, 'broken json rejected');
  ok(parseBackup('{"app":"prism-reader","schema":99}').ok === false, 'newer schema rejected');
  const dirty = parseBackup('{"app":"prism-reader","schema":1,"books":[null,{"title":"no id"},{"id":"ok","format":"txt"}],"annotations":[{"id":""}],"groups":"x","readStats":[{"day":"bad"},{"day":"2026-01-02","ms":5}]}');
  const d = dirty.bundle as BackupBundle;
  ok(dirty.ok && d.books.length === 1 && d.annotations.length === 0 && d.groups.length === 0 && d.readStats.length === 1, 'invalid entries dropped individually');
});

suite('backup merge', () => {
  const local: BackupData = {
    groups: [{ id: 'g1', name: '本地组', createdAt: 1 }],
    books: [book('A', 100, ['g1']), book('L', 50)],
    annotations: [ann('a1', 'A', 0, 0, 'highlight', '本地原文')],
    readStats: [{ day: '2026-11-28', ms: 60000 }]
  };
  const incoming: BackupData = {
    groups: [{ id: 'g2', name: '云端组', createdAt: 2 }],
    books: [book('A', 300, ['g2']), book('N', 10)],
    annotations: [ann('a2', 'A', 1, 0, 'note', '云端原文', '批注'), ann('a1', 'A', 0, 0, 'highlight', '本地原文')],
    readStats: [{ day: '2026-11-28', ms: 30000 }, { day: '2026-11-27', ms: 1000 }]
  };
  const merged = mergeBackup(local, incoming);
  eq(merged.books.map((x) => x.id), ['A', 'L', 'N'], 'union of books, most recently read first');
  const a = merged.books[0];
  eq(a.lastReadAt, 300, 'newer progress wins');
  eq(a.localPath, '/data/A', 'local file location kept');
  eq(a.missing, false, 'book present locally is not missing');
  eq(a.groupIds.sort(), ['g1', 'g2'], 'groups union');
  eq(merged.annotations.map((x) => x.id).sort(), ['a1', 'a2'], 'annotations union by id');
  eq(merged.groups.map((g) => g.id).sort(), ['g1', 'g2'], 'groups union');
  eq(merged.readStats, [{ day: '2026-11-27', ms: 1000 }, { day: '2026-11-28', ms: 60000 }], 'per-day max, sorted');
});

suite('searchInText', () => {
  const text = '山谷里的风从北面吹来。\n风带着松脂的气味。Wind, wind, WIND.';
  const hits = searchInText(text, '风', 3);
  eq(hits.map((h) => h.start), [4, 12], 'all occurrences');
  eq(hits[0].chapter, 3, 'chapter tagged');
  eq(hits[1].before, '', 'no context before at line start');
  eq(hits[1].after, '带着松脂的气味。Wind, wind', 'context after (up to 18 chars)');
  const en = searchInText(text, 'wind', 0);
  eq(en.length, 3, 'case-insensitive for latin');
  eq(en[2].match, 'WIND', 'original casing kept in match');
  eq(searchInText(text, '', 0).length, 0, 'empty query → no hits');
  eq(searchInText('aaa', 'aa', 0).length, 1, 'non-overlapping advance');
});

suite('formatters', () => {
  eq(formatDuration(0), '0 分钟', 'zero');
  eq(formatDuration(30000), '<1 分钟', 'under a minute');
  eq(formatDuration(5 * 60000), '5 分钟', 'minutes');
  eq(formatDuration(90 * 60000), '1 小时 30 分钟', 'hours + minutes');
  eq(formatBytes(512), '512 B', 'bytes');
  eq(formatBytes(2048), '2 KB', 'KB');
  eq(formatBytes(3 * 1024 * 1024), '3.0 MB', 'MB');
  eq(estimateRemainMinutes(0.25, 10 * 60000, 99), 30, 'eta by reading speed');
  eq(estimateRemainMinutes(0.01, 1000, 18), 18, 'eta fallback when early');
  eq(estimateRemainMinutes(0.996, 10 * 60000, 5), 0, 'eta zero when finished');
  eq(formatRemainEta(75), '预计还需 1 小时 15 分钟', 'eta hours+mins');
});
