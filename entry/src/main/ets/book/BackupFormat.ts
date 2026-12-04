/**
 * 备份文件的编解码与合并。纯 TypeScript。
 *
 * 备份是一个很小的 JSON：进度、书签、划线、批注、分组、阅读时长，外加设置。
 * 不包含书籍文件本身，所以无论书库多大都能秒级完成；换机后重新导入同一份文件，
 * 按文件哈希把记录接回去。
 */
import { AnnotationRecord, BookRecord, ReadStatDay, ShelfGroup } from './Model';

export const BACKUP_APP = 'prism-reader';
export const BACKUP_SCHEMA = 1;

export interface BackupBundle {
  app: string;
  schema: number;
  exportedAt: number;
  /** ReaderSettings 的原始 JSON（可选） */
  settings: string;
  groups: ShelfGroup[];
  books: BookRecord[];
  annotations: AnnotationRecord[];
  readStats: ReadStatDay[];
}

export interface BackupData {
  groups: ShelfGroup[];
  books: BookRecord[];
  annotations: AnnotationRecord[];
  readStats: ReadStatDay[];
}

export interface BackupPreview {
  books: number;
  annotations: number;
  groups: number;
  statDays: number;
  exportedAt: number;
}

export interface ParseResult {
  ok: boolean;
  error: string;
  bundle: BackupBundle | null;
}

export function buildBackup(data: BackupData, settingsJson: string, exportedAt: number = Date.now()): string {
  const bundle: BackupBundle = {
    app: BACKUP_APP,
    schema: BACKUP_SCHEMA,
    exportedAt: exportedAt,
    settings: settingsJson,
    groups: data.groups,
    books: data.books.map((b: BookRecord): BookRecord => {
      // 沙盒路径在别的设备上没有意义，不带走
      const copy = Object.assign({}, b) as BookRecord;
      copy.localPath = '';
      copy.coverPath = '';
      copy.missing = true;
      return copy;
    }),
    annotations: data.annotations,
    readStats: data.readStats
  };
  return JSON.stringify(bundle);
}

function asNumber(v: unknown, def: number): number {
  return typeof v === 'number' && isFinite(v) ? v : def;
}

function asString(v: unknown, def: string = ''): string {
  return typeof v === 'string' ? v : def;
}

function asStringArray(v: unknown): string[] {
  if (!Array.isArray(v)) return [];
  return v.filter((x: unknown): boolean => typeof x === 'string') as string[];
}

/** 解析并逐条校验；任何一条不合法就丢弃那一条，而不是让整份备份失效。 */
export function parseBackup(json: string): ParseResult {
  let raw: unknown = null;
  try {
    raw = JSON.parse(json);
  } catch (_e) {
    return { ok: false, error: '不是有效的备份文件（JSON 解析失败）', bundle: null };
  }
  if (!raw || typeof raw !== 'object') {
    return { ok: false, error: '不是有效的备份文件', bundle: null };
  }
  const o = raw as Record<string, unknown>;
  if (o['app'] !== BACKUP_APP) {
    return { ok: false, error: '这不是棱镜阅读器的备份文件', bundle: null };
  }
  const schema = asNumber(o['schema'], 0);
  if (schema > BACKUP_SCHEMA) {
    return { ok: false, error: '备份来自更新的版本，请先升级应用', bundle: null };
  }
  const books: BookRecord[] = [];
  const rawBooks = Array.isArray(o['books']) ? (o['books'] as unknown[]) : [];
  for (let i = 0; i < rawBooks.length; i++) {
    const b = rawBooks[i] as Record<string, unknown>;
    if (!b || typeof b !== 'object') continue;
    const id = asString(b['id']);
    if (!id) continue;
    const loc = (b['locator'] && typeof b['locator'] === 'object' ? b['locator'] : {}) as Record<string, unknown>;
    books.push({
      id: id,
      title: asString(b['title'], '未命名'),
      author: asString(b['author']),
      format: asString(b['format'], 'epub') as BookRecord['format'],
      uri: asString(b['uri']),
      localPath: '',
      fileHash: asString(b['fileHash'], id),
      fileSize: asNumber(b['fileSize'], 0),
      coverPath: '',
      description: asString(b['description']),
      subjects: asStringArray(b['subjects']),
      groupIds: asStringArray(b['groupIds']),
      progress: asNumber(b['progress'], 0),
      locator: {
        chapter: asNumber(loc['chapter'], 0),
        start: asNumber(loc['start'], 0),
        page: asNumber(loc['page'], 0),
        excerpt: asString(loc['excerpt'])
      },
      chapterTitle: asString(b['chapterTitle']),
      totalReadMs: asNumber(b['totalReadMs'], 0),
      lastReadAt: asNumber(b['lastReadAt'], 0),
      addedAt: asNumber(b['addedAt'], 0),
      finished: b['finished'] === true,
      fromFolder: b['fromFolder'] === true,
      missing: true
    });
  }
  const annotations: AnnotationRecord[] = [];
  const rawAnn = Array.isArray(o['annotations']) ? (o['annotations'] as unknown[]) : [];
  for (let i = 0; i < rawAnn.length; i++) {
    const a = rawAnn[i] as Record<string, unknown>;
    if (!a || typeof a !== 'object') continue;
    const id = asString(a['id']);
    const bookId = asString(a['bookId']);
    if (!id || !bookId) continue;
    const type = asString(a['type'], 'highlight');
    annotations.push({
      id: id,
      bookId: bookId,
      type: (type === 'bookmark' || type === 'note' ? type : 'highlight') as AnnotationRecord['type'],
      chapter: asNumber(a['chapter'], 0),
      start: asNumber(a['start'], 0),
      end: asNumber(a['end'], 0),
      quoteText: asString(a['quoteText']),
      noteText: asString(a['noteText']),
      color: asString(a['color'], 'yellow') as AnnotationRecord['color'],
      createdAt: asNumber(a['createdAt'], 0)
    });
  }
  const groups: ShelfGroup[] = [];
  const rawGroups = Array.isArray(o['groups']) ? (o['groups'] as unknown[]) : [];
  for (let i = 0; i < rawGroups.length; i++) {
    const g = rawGroups[i] as Record<string, unknown>;
    if (!g || typeof g !== 'object') continue;
    const id = asString(g['id']);
    if (!id) continue;
    groups.push({ id: id, name: asString(g['name'], '未命名'), createdAt: asNumber(g['createdAt'], 0) });
  }
  const readStats: ReadStatDay[] = [];
  const rawStats = Array.isArray(o['readStats']) ? (o['readStats'] as unknown[]) : [];
  for (let i = 0; i < rawStats.length; i++) {
    const s = rawStats[i] as Record<string, unknown>;
    if (!s || typeof s !== 'object') continue;
    const day = asString(s['day']);
    if (!/^\d{4}-\d{2}-\d{2}$/.test(day)) continue;
    readStats.push({ day: day, ms: asNumber(s['ms'], 0) });
  }
  const bundle: BackupBundle = {
    app: BACKUP_APP,
    schema: schema,
    exportedAt: asNumber(o['exportedAt'], 0),
    settings: typeof o['settings'] === 'string' ? o['settings'] : '',
    groups: groups,
    books: books,
    annotations: annotations,
    readStats: readStats
  };
  return { ok: true, error: '', bundle: bundle };
}

export function previewBackup(bundle: BackupBundle): BackupPreview {
  return {
    books: bundle.books.length,
    annotations: bundle.annotations.length,
    groups: bundle.groups.length,
    statDays: bundle.readStats.length,
    exportedAt: bundle.exportedAt
  };
}

/**
 * 合并：按 id 取并集。同一本书两边都有时，保留最近阅读时间更新的那份阅读位置，
 * 分组取并集；批注 / 分组 / 时长按 id 去重（时长取较大值）。
 */
export function mergeBackup(local: BackupData, incoming: BackupData): BackupData {
  const booksById: Record<string, BookRecord> = {};
  for (let i = 0; i < local.books.length; i++) booksById[local.books[i].id] = local.books[i];
  for (let i = 0; i < incoming.books.length; i++) {
    const inc = incoming.books[i];
    const cur = booksById[inc.id];
    if (!cur) {
      booksById[inc.id] = inc;
      continue;
    }
    // 本机那份文件还在：保留文件位置，只取更新的进度
    const merged = Object.assign({}, cur) as BookRecord;
    if (inc.lastReadAt > cur.lastReadAt) {
      merged.locator = inc.locator;
      merged.progress = inc.progress;
      merged.chapterTitle = inc.chapterTitle;
      merged.finished = inc.finished;
      merged.lastReadAt = inc.lastReadAt;
    }
    merged.totalReadMs = Math.max(cur.totalReadMs, inc.totalReadMs);
    const ids = merged.groupIds.slice();
    for (let k = 0; k < inc.groupIds.length; k++) {
      if (ids.indexOf(inc.groupIds[k]) < 0) ids.push(inc.groupIds[k]);
    }
    merged.groupIds = ids;
    if (!merged.description && inc.description) merged.description = inc.description;
    if (!merged.author && inc.author) merged.author = inc.author;
    booksById[inc.id] = merged;
  }
  const annotationsById: Record<string, AnnotationRecord> = {};
  for (let i = 0; i < local.annotations.length; i++) annotationsById[local.annotations[i].id] = local.annotations[i];
  for (let i = 0; i < incoming.annotations.length; i++) {
    const a = incoming.annotations[i];
    if (!annotationsById[a.id]) annotationsById[a.id] = a;
  }
  const groupsById: Record<string, ShelfGroup> = {};
  for (let i = 0; i < local.groups.length; i++) groupsById[local.groups[i].id] = local.groups[i];
  for (let i = 0; i < incoming.groups.length; i++) {
    if (!groupsById[incoming.groups[i].id]) groupsById[incoming.groups[i].id] = incoming.groups[i];
  }
  const statsByDay: Record<string, number> = {};
  for (let i = 0; i < local.readStats.length; i++) statsByDay[local.readStats[i].day] = local.readStats[i].ms;
  for (let i = 0; i < incoming.readStats.length; i++) {
    const d = incoming.readStats[i];
    statsByDay[d.day] = Math.max(statsByDay[d.day] || 0, d.ms);
  }
  const sortDesc = (a: BookRecord, b: BookRecord): number => b.lastReadAt - a.lastReadAt;
  const dayKeys = Object.keys(statsByDay).sort();
  return {
    groups: Object.keys(groupsById).map((k: string): ShelfGroup => groupsById[k]),
    books: Object.keys(booksById).map((k: string): BookRecord => booksById[k]).sort(sortDesc),
    annotations: Object.keys(annotationsById).map((k: string): AnnotationRecord => annotationsById[k])
      .sort((a: AnnotationRecord, b: AnnotationRecord): number => b.createdAt - a.createdAt),
    readStats: dayKeys.map((k: string): ReadStatDay => ({ day: k, ms: statsByDay[k] }))
  };
}
