import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppConstants } from '../common/Constants';
import {
  AnnotationColor,
  AnnotationRecord,
  AnnotationType,
  BookFormat,
  BookRecord,
  ReadingLocator,
  ShelfGroup,
  newLocator
} from '../book/Model';
import { FeedItemRecord, FeedRecord } from '../feeds/FeedModel';

const TAG = 'PrismDb';

function errText(e: Object): string {
  return e instanceof Error ? e.message : JSON.stringify(e);
}

/**
 * 本地数据库：书架、划线批注、分组、阅读时长、设置。
 * 数据量小（几千条量级），全部读进内存（AppStore）再用；RDB 只负责持久化与按书查询。
 */
export class ReaderDatabase {
  private rdb: relationalStore.RdbStore | null = null;

  async init(context: common.Context): Promise<void> {
    if (this.rdb) return;
    const config: relationalStore.StoreConfig = {
      name: AppConstants.DB_NAME,
      securityLevel: relationalStore.SecurityLevel.S1
    };
    this.rdb = await relationalStore.getRdbStore(context, config);
    await this.createTables();
  }

  private async createTables(): Promise<void> {
    const db = this.rdb;
    if (!db) return;
    await db.executeSql(`
      CREATE TABLE IF NOT EXISTS book (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        author TEXT NOT NULL DEFAULT '',
        format TEXT NOT NULL,
        uri TEXT NOT NULL DEFAULT '',
        local_path TEXT NOT NULL DEFAULT '',
        file_hash TEXT NOT NULL DEFAULT '',
        file_size INTEGER NOT NULL DEFAULT 0,
        cover_path TEXT NOT NULL DEFAULT '',
        description TEXT NOT NULL DEFAULT '',
        subjects TEXT NOT NULL DEFAULT '[]',
        group_ids TEXT NOT NULL DEFAULT '[]',
        progress REAL NOT NULL DEFAULT 0,
        locator TEXT NOT NULL DEFAULT '{}',
        chapter_title TEXT NOT NULL DEFAULT '',
        total_read_ms INTEGER NOT NULL DEFAULT 0,
        last_read_at INTEGER NOT NULL DEFAULT 0,
        added_at INTEGER NOT NULL,
        finished INTEGER NOT NULL DEFAULT 0,
        from_folder INTEGER NOT NULL DEFAULT 0,
        missing INTEGER NOT NULL DEFAULT 0
      )
    `);
    // 老库补列：subjects 是 v1.1 新增的内容分类。先查 PRAGMA，再决定是否 ALTER。
    try {
      const cols = await db.querySql(`PRAGMA table_info('book')`);
      let hasSubjects = false;
      try {
        if (cols.goToFirstRow()) {
          do {
            const nameIdx = cols.getColumnIndex('name');
            if (nameIdx >= 0 && cols.getString(nameIdx) === 'subjects') hasSubjects = true;
          } while (cols.goToNextRow());
        }
      } finally {
        cols.close();
      }
      if (!hasSubjects) {
        await db.executeSql(`ALTER TABLE book ADD COLUMN subjects TEXT DEFAULT '[]'`);
        hilog.info(0x0001, TAG, 'migrated book.subjects');
      }
    } catch (e) {
      hilog.warn(0x0001, TAG, 'migrate subjects failed: %{public}s', errText(e));
    }
    await db.executeSql(`
      CREATE TABLE IF NOT EXISTS annotation (
        id TEXT PRIMARY KEY,
        book_id TEXT NOT NULL,
        type TEXT NOT NULL,
        chapter INTEGER NOT NULL,
        start INTEGER NOT NULL,
        end INTEGER NOT NULL,
        quote_text TEXT NOT NULL DEFAULT '',
        note_text TEXT NOT NULL DEFAULT '',
        color TEXT NOT NULL DEFAULT 'yellow',
        created_at INTEGER NOT NULL
      )
    `);
    await db.executeSql(`CREATE INDEX IF NOT EXISTS idx_annotation_book ON annotation(book_id, chapter, start)`);
    await db.executeSql(`CREATE TABLE IF NOT EXISTS shelf_group (
        id TEXT PRIMARY KEY, name TEXT NOT NULL, created_at INTEGER NOT NULL)`);
    await db.executeSql(`CREATE TABLE IF NOT EXISTS read_stat (day TEXT PRIMARY KEY, ms INTEGER NOT NULL DEFAULT 0)`);
    await db.executeSql(`CREATE TABLE IF NOT EXISTS setting (key TEXT PRIMARY KEY, value TEXT NOT NULL)`);
    await db.executeSql(`CREATE TABLE IF NOT EXISTS feed (
        id TEXT PRIMARY KEY,
        url TEXT NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        site_url TEXT NOT NULL DEFAULT '',
        description TEXT NOT NULL DEFAULT '',
        error TEXT NOT NULL DEFAULT '',
        last_fetched_at INTEGER NOT NULL DEFAULT 0,
        etag TEXT NOT NULL DEFAULT '',
        last_modified TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0
      )`);
    await db.executeSql(`CREATE TABLE IF NOT EXISTS feed_item (
        id TEXT PRIMARY KEY,
        feed_id TEXT NOT NULL,
        guid TEXT NOT NULL DEFAULT '',
        title TEXT NOT NULL DEFAULT '',
        author TEXT NOT NULL DEFAULT '',
        link TEXT NOT NULL DEFAULT '',
        published_at INTEGER NOT NULL DEFAULT 0,
        summary TEXT NOT NULL DEFAULT '',
        image_url TEXT NOT NULL DEFAULT '',
        content_path TEXT NOT NULL DEFAULT '',
        is_read INTEGER NOT NULL DEFAULT 0,
        is_starred INTEGER NOT NULL DEFAULT 0,
        fetched_at INTEGER NOT NULL,
        position INTEGER NOT NULL DEFAULT 0,
        progress REAL NOT NULL DEFAULT 0
      )`);
    await db.executeSql(`CREATE INDEX IF NOT EXISTS idx_feed_item_feed ON feed_item(feed_id, published_at)`);
  }

  private static parseLocator(raw: string): ReadingLocator {
    if (!raw) return newLocator();
    try {
      const o = JSON.parse(raw) as Record<string, number>;
      const loc: ReadingLocator = {
        chapter: typeof o['chapter'] === 'number' ? o['chapter'] : 0,
        start: typeof o['start'] === 'number' ? o['start'] : 0,
        page: typeof o['page'] === 'number' ? o['page'] : 0,
        excerpt: ''
      };
      return loc;
    } catch (_e) {
      return newLocator();
    }
  }

  private static parseStrings(raw: string): string[] {
    if (!raw) return [];
    try {
      const o = JSON.parse(raw) as string[];
      return Array.isArray(o) ? o.filter((s: string): boolean => typeof s === 'string') : [];
    } catch (_e) {
      return [];
    }
  }

  private static rowToBook(rs: relationalStore.ResultSet): BookRecord {
    const col = (name: string): number => rs.getColumnIndex(name);
    const subjectIdx = rs.getColumnIndex('subjects');
    const book: BookRecord = {
      id: rs.getString(col('id')),
      title: rs.getString(col('title')),
      author: rs.getString(col('author')),
      format: rs.getString(col('format')) as BookFormat,
      uri: rs.getString(col('uri')),
      localPath: rs.getString(col('local_path')),
      fileHash: rs.getString(col('file_hash')),
      fileSize: rs.getLong(col('file_size')),
      coverPath: rs.getString(col('cover_path')),
      description: rs.getString(col('description')),
      subjects: subjectIdx >= 0 ? ReaderDatabase.parseStrings(rs.getString(subjectIdx)) : [],
      groupIds: ReaderDatabase.parseStrings(rs.getString(col('group_ids'))),
      progress: rs.getDouble(col('progress')),
      locator: ReaderDatabase.parseLocator(rs.getString(col('locator'))),
      chapterTitle: rs.getString(col('chapter_title')),
      totalReadMs: rs.getLong(col('total_read_ms')),
      lastReadAt: rs.getLong(col('last_read_at')),
      addedAt: rs.getLong(col('added_at')),
      finished: rs.getLong(col('finished')) === 1,
      fromFolder: rs.getLong(col('from_folder')) === 1,
      missing: rs.getLong(col('missing')) === 1
    };
    return book;
  }

  private static rowToAnnotation(rs: relationalStore.ResultSet): AnnotationRecord {
    const col = (name: string): number => rs.getColumnIndex(name);
    const ann: AnnotationRecord = {
      id: rs.getString(col('id')),
      bookId: rs.getString(col('book_id')),
      type: rs.getString(col('type')) as AnnotationType,
      chapter: rs.getLong(col('chapter')),
      start: rs.getLong(col('start')),
      end: rs.getLong(col('end')),
      quoteText: rs.getString(col('quote_text')),
      noteText: rs.getString(col('note_text')),
      color: rs.getString(col('color')) as AnnotationColor,
      createdAt: rs.getLong(col('created_at'))
    };
    return ann;
  }

  private static bucketOf(book: BookRecord): relationalStore.ValuesBucket {
    const bucket: relationalStore.ValuesBucket = {
      'id': book.id,
      'title': book.title,
      'author': book.author,
      'format': book.format,
      'uri': book.uri,
      'local_path': book.localPath,
      'file_hash': book.fileHash,
      'file_size': book.fileSize,
      'cover_path': book.coverPath,
      'description': book.description,
      'subjects': JSON.stringify(book.subjects),
      'group_ids': JSON.stringify(book.groupIds),
      'progress': book.progress,
      'locator': JSON.stringify(book.locator),
      'chapter_title': book.chapterTitle,
      'total_read_ms': book.totalReadMs,
      'last_read_at': book.lastReadAt,
      'added_at': book.addedAt,
      'finished': book.finished ? 1 : 0,
      'from_folder': book.fromFolder ? 1 : 0,
      'missing': book.missing ? 1 : 0
    };
    return bucket;
  }

  private static bucketOfAnnotation(a: AnnotationRecord): relationalStore.ValuesBucket {
    const bucket: relationalStore.ValuesBucket = {
      'id': a.id,
      'book_id': a.bookId,
      'type': a.type,
      'chapter': a.chapter,
      'start': a.start,
      'end': a.end,
      'quote_text': a.quoteText,
      'note_text': a.noteText,
      'color': a.color,
      'created_at': a.createdAt
    };
    return bucket;
  }

  async listBooks(): Promise<BookRecord[]> {
    const db = this.rdb;
    const out: BookRecord[] = [];
    if (!db) return out;
    const predicates = new relationalStore.RdbPredicates('book');
    const rs = await db.query(predicates);
    try {
      if (rs.goToFirstRow()) {
        do {
          out.push(ReaderDatabase.rowToBook(rs));
        } while (rs.goToNextRow());
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async upsertBook(book: BookRecord): Promise<void> {
    const db = this.rdb;
    if (!db) return;
    await db.insert('book', ReaderDatabase.bucketOf(book), relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
  }

  async deleteBook(id: string): Promise<void> {
    const db = this.rdb;
    if (!db) return;
    const p1 = new relationalStore.RdbPredicates('book');
    p1.equalTo('id', id);
    await db.delete(p1);
    const p2 = new relationalStore.RdbPredicates('annotation');
    p2.equalTo('book_id', id);
    await db.delete(p2);
  }

  async listAnnotations(bookId: string): Promise<AnnotationRecord[]> {
    const db = this.rdb;
    const out: AnnotationRecord[] = [];
    if (!db) return out;
    const predicates = new relationalStore.RdbPredicates('annotation');
    if (bookId) {
      predicates.equalTo('book_id', bookId);
    }
    predicates.orderByAsc('created_at');
    const rs = await db.query(predicates);
    try {
      if (rs.goToFirstRow()) {
        do {
          out.push(ReaderDatabase.rowToAnnotation(rs));
        } while (rs.goToNextRow());
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async upsertAnnotation(a: AnnotationRecord): Promise<void> {
    const db = this.rdb;
    if (!db) return;
    await db.insert('annotation', ReaderDatabase.bucketOfAnnotation(a), relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
  }

  async deleteAnnotation(id: string): Promise<void> {
    const db = this.rdb;
    if (!db) return;
    const p = new relationalStore.RdbPredicates('annotation');
    p.equalTo('id', id);
    await db.delete(p);
  }

  async listGroups(): Promise<ShelfGroup[]> {
    const db = this.rdb;
    const out: ShelfGroup[] = [];
    if (!db) return out;
    const predicates = new relationalStore.RdbPredicates('shelf_group');
    predicates.orderByAsc('created_at');
    const rs = await db.query(predicates);
    try {
      if (rs.goToFirstRow()) {
        do {
          const g: ShelfGroup = {
            id: rs.getString(rs.getColumnIndex('id')),
            name: rs.getString(rs.getColumnIndex('name')),
            createdAt: rs.getLong(rs.getColumnIndex('created_at'))
          };
          out.push(g);
        } while (rs.goToNextRow());
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async upsertGroup(g: ShelfGroup): Promise<void> {
    const db = this.rdb;
    if (!db) return;
    const bucket: relationalStore.ValuesBucket = { 'id': g.id, 'name': g.name, 'created_at': g.createdAt };
    await db.insert('shelf_group', bucket, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
  }

  async deleteGroup(id: string): Promise<void> {
    const db = this.rdb;
    if (!db) return;
    const p = new relationalStore.RdbPredicates('shelf_group');
    p.equalTo('id', id);
    await db.delete(p);
  }

  async listReadStats(): Promise<ReadStatRow[]> {
    const db = this.rdb;
    const out: ReadStatRow[] = [];
    if (!db) return out;
    const predicates = new relationalStore.RdbPredicates('read_stat');
    predicates.orderByAsc('day');
    const rs = await db.query(predicates);
    try {
      if (rs.goToFirstRow()) {
        do {
          const row: ReadStatRow = { day: rs.getString(rs.getColumnIndex('day')), ms: rs.getLong(rs.getColumnIndex('ms')) };
          out.push(row);
        } while (rs.goToNextRow());
      }
    } finally {
      rs.close();
    }
    return out;
  }

  /** 累加某天的阅读时长；覆盖恢复时 overwrite=true 直接写入。 */
  async addReadTime(day: string, ms: number, overwrite: boolean): Promise<void> {
    const db = this.rdb;
    if (!db || ms <= 0) return;
    try {
      await db.executeSql(
        `INSERT INTO read_stat(day, ms) VALUES(?, ?)
         ON CONFLICT(day) DO UPDATE SET ms = ${overwrite ? 'excluded.ms' : 'ms + excluded.ms'}`, [day, Math.round(ms)]);
    } catch (e) {
      hilog.warn(0x0001, TAG, 'addReadTime failed: %{public}s', errText(e));
    }
  }


  // ------------------------------------------------------------------ 订阅

  private static rowToFeed(rs: relationalStore.ResultSet): FeedRecord {
    const col = (name: string): number => rs.getColumnIndex(name);
    return {
      id: rs.getString(col('id')),
      url: rs.getString(col('url')),
      title: rs.getString(col('title')),
      siteUrl: rs.getString(col('site_url')),
      description: rs.getString(col('description')),
      error: rs.getString(col('error')),
      lastFetchedAt: rs.getLong(col('last_fetched_at')),
      etag: rs.getString(col('etag')),
      lastModified: rs.getString(col('last_modified')),
      createdAt: rs.getLong(col('created_at')),
      sortOrder: rs.getLong(col('sort_order'))
    };
  }

  private static rowToFeedItem(rs: relationalStore.ResultSet): FeedItemRecord {
    const col = (name: string): number => rs.getColumnIndex(name);
    return {
      id: rs.getString(col('id')),
      feedId: rs.getString(col('feed_id')),
      guid: rs.getString(col('guid')),
      title: rs.getString(col('title')),
      author: rs.getString(col('author')),
      link: rs.getString(col('link')),
      publishedAt: rs.getLong(col('published_at')),
      summary: rs.getString(col('summary')),
      imageUrl: rs.getString(col('image_url')),
      contentPath: rs.getString(col('content_path')),
      read: rs.getLong(col('is_read')) === 1,
      starred: rs.getLong(col('is_starred')) === 1,
      fetchedAt: rs.getLong(col('fetched_at')),
      position: rs.getLong(col('position')),
      progress: rs.getDouble(col('progress'))
    };
  }

  private static bucketOfFeed(f: FeedRecord): relationalStore.ValuesBucket {
    return {
      'id': f.id,
      'url': f.url,
      'title': f.title,
      'site_url': f.siteUrl,
      'description': f.description,
      'error': f.error,
      'last_fetched_at': f.lastFetchedAt,
      'etag': f.etag,
      'last_modified': f.lastModified,
      'created_at': f.createdAt,
      'sort_order': f.sortOrder
    };
  }

  private static bucketOfFeedItem(i: FeedItemRecord): relationalStore.ValuesBucket {
    return {
      'id': i.id,
      'feed_id': i.feedId,
      'guid': i.guid,
      'title': i.title,
      'author': i.author,
      'link': i.link,
      'published_at': i.publishedAt,
      'summary': i.summary,
      'image_url': i.imageUrl,
      'content_path': i.contentPath,
      'is_read': i.read ? 1 : 0,
      'is_starred': i.starred ? 1 : 0,
      'fetched_at': i.fetchedAt,
      'position': i.position,
      'progress': i.progress
    };
  }

  async listFeeds(): Promise<FeedRecord[]> {
    const db = this.rdb;
    const out: FeedRecord[] = [];
    if (!db) return out;
    const p = new relationalStore.RdbPredicates('feed');
    p.orderByAsc('sort_order');
    p.orderByAsc('created_at');
    const rs = await db.query(p);
    try {
      if (rs.goToFirstRow()) {
        do {
          out.push(ReaderDatabase.rowToFeed(rs));
        } while (rs.goToNextRow());
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async listFeedItems(): Promise<FeedItemRecord[]> {
    const db = this.rdb;
    const out: FeedItemRecord[] = [];
    if (!db) return out;
    const p = new relationalStore.RdbPredicates('feed_item');
    p.orderByDesc('published_at');
    const rs = await db.query(p);
    try {
      if (rs.goToFirstRow()) {
        do {
          out.push(ReaderDatabase.rowToFeedItem(rs));
        } while (rs.goToNextRow());
      }
    } finally {
      rs.close();
    }
    return out;
  }

  async upsertFeed(f: FeedRecord): Promise<void> {
    const db = this.rdb;
    if (!db) return;
    await db.insert('feed', ReaderDatabase.bucketOfFeed(f), relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
  }

  async deleteFeed(id: string): Promise<void> {
    const db = this.rdb;
    if (!db) return;
    const p1 = new relationalStore.RdbPredicates('feed');
    p1.equalTo('id', id);
    await db.delete(p1);
    const p2 = new relationalStore.RdbPredicates('feed_item');
    p2.equalTo('feed_id', id);
    await db.delete(p2);
  }

  async upsertFeedItems(items: FeedItemRecord[]): Promise<void> {
    const db = this.rdb;
    if (!db || items.length === 0) return;
    for (let i = 0; i < items.length; i++) {
      await db.insert('feed_item', ReaderDatabase.bucketOfFeedItem(items[i]),
        relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
    }
  }

  async updateFeedItemFlags(id: string, read: boolean, starred: boolean): Promise<void> {
    const db = this.rdb;
    if (!db) return;
    await db.executeSql(`UPDATE feed_item SET is_read = ?, is_starred = ? WHERE id = ?`,
      [read ? 1 : 0, starred ? 1 : 0, id]);
  }

  async updateFeedItemContent(id: string, path: string, title: string, author: string,
    publishedAt: number): Promise<void> {
    const db = this.rdb;
    if (!db) return;
    await db.executeSql(`UPDATE feed_item SET content_path = ?, title = ?, author = ?, published_at = ? WHERE id = ?`,
      [path, title, author, publishedAt, id]);
  }

  async updateFeedItemProgress(id: string, position: number, progress: number): Promise<void> {
    const db = this.rdb;
    if (!db) return;
    await db.executeSql(`UPDATE feed_item SET position = ?, progress = ?, is_read = 1 WHERE id = ?`,
      [position, progress, id]);
  }

  async deleteFeedItem(id: string): Promise<void> {
    const db = this.rdb;
    if (!db) return;
    const p = new relationalStore.RdbPredicates('feed_item');
    p.equalTo('id', id);
    await db.delete(p);
  }

  async pruneFeedItems(feedId: string, keep: number): Promise<void> {
    const db = this.rdb;
    if (!db || keep <= 0) return;
    await db.executeSql(
      `DELETE FROM feed_item WHERE feed_id = ? AND id NOT IN (
         SELECT id FROM feed_item WHERE feed_id = ? ORDER BY published_at DESC LIMIT ?)`,
      [feedId, feedId, keep]);
  }

  async clearFeeds(): Promise<void> {
    const db = this.rdb;
    if (!db) return;
    await db.executeSql('DELETE FROM feed_item');
    await db.executeSql('DELETE FROM feed');
  }

  async getSetting(key: string): Promise<string> {
    const db = this.rdb;
    if (!db) return '';
    const p = new relationalStore.RdbPredicates('setting');
    p.equalTo('key', key);
    const rs = await db.query(p);
    try {
      if (rs.goToFirstRow()) {
        return rs.getString(rs.getColumnIndex('value'));
      }
    } finally {
      rs.close();
    }
    return '';
  }

  async setSetting(key: string, value: string): Promise<void> {
    const db = this.rdb;
    if (!db) return;
    const bucket: relationalStore.ValuesBucket = { 'key': key, 'value': value };
    await db.insert('setting', bucket, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
  }
}

export interface ReadStatRow {
  day: string;
  ms: number;
}
