/**
 * 订阅源状态：源列表 / 文章列表 / 刷新 / 正文抓取 / OPML。
 *
 * 所有网络与解析都走这里，页面只读 @Trace 字段。
 * 文章正文在第一次打开时抓取并落盘（blocks JSON + 图片），之后离线可读。
 */
import { fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Block, ImageBlock } from '../book/Blocks';
import { htmlToBlocks } from '../book/HtmlToBlocks';
import { AppStore } from '../services/AppStore';
import { FeedItemRecord, FeedRecord, OpmlFeed, ParsedFeed, ParsedFeedItem, feedItemKey } from './FeedModel';
import { discoverFeeds, parseFeed } from './FeedParser';
import { buildOpml, parseOpml } from './Opml';
import { extractArticle } from './ArticleExtract';
import { FeedFetcher } from './FeedFetcher';
import { FeedArticleSource } from './FeedArticleSource';

const TAG = 'PrismFeedStore';
/** 每个源最多留多少篇；再多对阅读器没有意义。 */
const KEEP_PER_FEED = 200;
/** 一篇文章最多下载多少张图；防止图文长文把手机塞满。 */
const MAX_ART_IMAGES = 12;

export interface OpenedArticle {
  source: FeedArticleSource | null;
  error: string;
  item: FeedItemRecord | null;
}

export interface AddFeedResult {
  ok: boolean;
  message: string;
  feed: FeedRecord | null;
}

export interface OpmlImportResult {
  added: number;
  skipped: number;
}

interface ImageDownload {
  name: string;
  width: number;
  height: number;
  size: number;
}

function log(msg: string, e?: Object): void {
  if (e) {
    hilog.warn(0x0001, TAG, '%{public}s %{public}s', msg, e instanceof Error ? e.message : JSON.stringify(e));
  } else {
    hilog.info(0x0001, TAG, '%{public}s', msg);
  }
}

function exists(path: string): boolean {
  if (!path) return false;
  try {
    return fs.accessSync(path);
  } catch (_e) {
    return false;
  }
}

function normalizeUrl(raw: string): string {
  let url = (raw || '').trim();
  if (!url) return '';
  if (url.indexOf('://') < 0) url = 'https://' + url;
  // 只走 HTTPS：明文 HTTP 在部分 API / ArkWeb 上会被系统策略拦截
  if (/^http:\/\//i.test(url)) url = 'https://' + url.substring(7);
  if (!/^https:\/\//i.test(url)) return '';
  // 去掉首尾空白与换行，保留查询参数
  return url.replace(/\s+/g, '');
}

function feedIdOf(url: string): string {
  return 'f_' + feedItemKey(url, '', '');
}

function itemIdOf(feedId: string, parsed: ParsedFeedItem): string {
  return `${feedId}:${feedItemKey(parsed.guid, parsed.link, parsed.title)}`;
}

function extOf(url: string): string {
  const m = /\.(jpe?g|png|gif|webp|avif|bmp)(?:[?#]|$)/i.exec(url || '');
  if (m) {
    const e = m[1].toLowerCase();
    return e === 'jpeg' ? 'jpg' : e;
  }
  const wx = /[?&]wx_fmt=([a-z0-9]+)/i.exec(url || '');
  if (wx) return wx[1].toLowerCase();
  return 'jpg';
}

@ObservedV2
export class FeedStore {
  private static instance: FeedStore | null = null;

  static getInstance(): FeedStore {
    if (!FeedStore.instance) FeedStore.instance = new FeedStore();
    return FeedStore.instance;
  }

  @Trace ready: boolean = false;
  @Trace loading: boolean = false;
  @Trace refreshing: boolean = false;
  @Trace message: string = '';
  @Trace feeds: FeedRecord[] = [];
  @Trace items: FeedItemRecord[] = [];

  private store: AppStore | null = null;
  private boot: Promise<void> | null = null;
  private progressTimer: number = -1;
  private autoRefreshed: boolean = false;
  private dirtyProgress: Map<string, FeedItemRecord> = new Map();

  async init(app: AppStore): Promise<void> {
    this.store = app;
    if (this.ready) return;
    if (!this.boot) {
      this.boot = this.load();
    }
    await this.boot;
  }

  private async load(): Promise<void> {
    const app = this.store;
    const ctx = app ? app.getContext() : null;
    if (!app || !ctx) return;
    this.loading = true;
    try {
      await app.database.init(ctx);
      await this.reload();
      this.ready = true;
    } catch (e) {
      log('load failed', e);
      this.message = '订阅数据读取失败';
    } finally {
      this.loading = false;
    }
  }

  /** 首次进入订阅页：超过 30 分钟没更新就自动刷一次。 */
  async refreshIfStale(): Promise<void> {
    if (this.autoRefreshed || this.feeds.length === 0) return;
    this.autoRefreshed = true;
    let newest = 0;
    for (let i = 0; i < this.feeds.length; i++) {
      if (this.feeds[i].lastFetchedAt > newest) newest = this.feeds[i].lastFetchedAt;
    }
    if (Date.now() - newest > 30 * 60 * 1000) {
      await this.refreshAll();
    }
  }

  async reload(): Promise<void> {
    const app = this.store;
    if (!app) return;
    this.feeds = await app.database.listFeeds();
    this.items = await app.database.listFeedItems();
  }

  findFeed(id: string): FeedRecord | null {
    for (let i = 0; i < this.feeds.length; i++) {
      if (this.feeds[i].id === id) return this.feeds[i];
    }
    return null;
  }

  findItem(id: string): FeedItemRecord | null {
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].id === id) return this.items[i];
    }
    return null;
  }

  itemsOf(feedId: string): FeedItemRecord[] {
    return this.items.filter((i: FeedItemRecord): boolean => i.feedId === feedId);
  }

  unreadOf(feedId: string): number {
    let n = 0;
    for (let i = 0; i < this.items.length; i++) {
      if (this.items[i].feedId === feedId && !this.items[i].read) n++;
    }
    return n;
  }

  totalUnread(): number {
    let n = 0;
    for (let i = 0; i < this.items.length; i++) {
      if (!this.items[i].read) n++;
    }
    return n;
  }

  // ------------------------------------------------------------------ 添加 / 导入

  async addFeed(rawUrl: string): Promise<AddFeedResult> {
    const app = this.store;
    if (!app) return { ok: false, message: '应用还没初始化', feed: null };
    const url = normalizeUrl(rawUrl);
    if (!url) return { ok: false, message: '请输入有效的 http(s) 地址', feed: null };
    for (let i = 0; i < this.feeds.length; i++) {
      if (this.feeds[i].url === url) return { ok: false, message: '这个订阅源已经添加过', feed: this.feeds[i] };
    }
    const res = await FeedFetcher.fetchText(url, '', '');
    if (!res.ok) return { ok: false, message: res.error || '抓取失败', feed: null };
    let finalUrl = url;
    let parsed = parseFeed(res.body, url);
    if (!parsed) {
      const candidates = discoverFeeds(res.body, url);
      if (candidates.length > 0) {
        const res2 = await FeedFetcher.fetchText(candidates[0], '', '');
        if (res2.ok) {
          parsed = parseFeed(res2.body, candidates[0]);
          if (parsed) finalUrl = candidates[0];
        }
      }
    }
    if (!parsed) {
      return { ok: false, message: '这个地址不是 RSS / Atom 订阅源；可以填站点首页，我会尝试自动发现', feed: null };
    }
    for (let i = 0; i < this.feeds.length; i++) {
      if (this.feeds[i].url === finalUrl) return { ok: false, message: '这个订阅源已经添加过', feed: this.feeds[i] };
    }
    const now = Date.now();
    const feed: FeedRecord = {
      id: feedIdOf(finalUrl),
      url: finalUrl,
      title: parsed.title || finalUrl,
      siteUrl: parsed.siteUrl,
      description: parsed.description,
      error: '',
      lastFetchedAt: now,
      etag: res.etag,
      lastModified: res.lastModified,
      createdAt: now,
      sortOrder: this.feeds.length
    };
    const incoming = this.toItems(feed, parsed, [], now);
    try {
      await app.database.upsertFeed(feed);
      await app.database.upsertFeedItems(incoming);
      await app.database.pruneFeedItems(feed.id, KEEP_PER_FEED);
      await this.reload();
      this.message = incoming.length > 0 ? `已订阅，抓到 ${incoming.length} 篇` : '已订阅，等待更新';
      return { ok: true, message: this.message, feed: feed };
    } catch (e) {
      log('addFeed save failed', e);
      return { ok: false, message: '保存订阅失败', feed: null };
    }
  }

  /** OPML 只负责建源，抓取放到后台，避免 100 个源卡住界面。 */
  async importOpml(text: string): Promise<OpmlImportResult> {
    const app = this.store;
    if (!app) return { added: 0, skipped: 0 };
    const doc = parseOpml(text);
    let added = 0;
    let skipped = 0;
    const now = Date.now();
    for (let i = 0; i < doc.feeds.length; i++) {
      const f: OpmlFeed = doc.feeds[i];
      const url = normalizeUrl(f.url);
      if (!url) {
        skipped++;
        continue;
      }
      let dup = false;
      for (let k = 0; k < this.feeds.length; k++) {
        if (this.feeds[k].url === url) dup = true;
      }
      if (dup) {
        skipped++;
        continue;
      }
      const rec: FeedRecord = {
        id: feedIdOf(url), url: url, title: f.title || url, siteUrl: '', description: '', error: '',
        lastFetchedAt: 0, etag: '', lastModified: '', createdAt: now + i, sortOrder: this.feeds.length + added
      };
      await app.database.upsertFeed(rec);
      this.feeds = this.feeds.concat([rec]);
      added++;
    }
    if (added > 0) {
      this.message = `已导入 ${added} 个订阅，正在更新…`;
      this.refreshAll().catch((e: Error): void => log('opml refresh failed', e));
    } else {
      this.message = skipped > 0 ? '这些订阅都已经存在' : 'OPML 里没有找到订阅';
    }
    return { added: added, skipped: skipped };
  }

  exportOpml(): string {
    return buildOpml(this.feeds);
  }

  // ------------------------------------------------------------------ 刷新

  async refreshAll(): Promise<void> {
    if (this.refreshing || this.feeds.length === 0) return;
    this.refreshing = true;
    let added = 0;
    let failed = 0;
    const queue = this.feeds.slice();
    const worker = async (): Promise<void> => {
      while (queue.length > 0) {
        const feed = queue.shift() as FeedRecord;
        const r = await this.refreshOne(feed);
        added += r.added;
        if (r.error) failed++;
      }
    };
    const workers: Promise<void>[] = [];
    for (let i = 0; i < 3; i++) workers.push(worker());
    try {
      await Promise.all(workers);
    } catch (e) {
      log('refreshAll failed', e);
    } finally {
      this.refreshing = false;
      await this.reload();
    }
    if (added > 0) {
      this.message = `更新了 ${added} 篇`;
    } else if (failed > 0) {
      this.message = '部分订阅刷新失败';
    } else {
      this.message = '已是最新';
    }
  }

  async refreshFeed(id: string): Promise<void> {
    const feed = this.findFeed(id);
    if (!feed || this.refreshing) return;
    this.refreshing = true;
    try {
      const r = await this.refreshOne(feed);
      this.message = r.error ? r.error : (r.added > 0 ? `更新了 ${r.added} 篇` : '已是最新');
      await this.reload();
    } finally {
      this.refreshing = false;
    }
  }

  private async refreshOne(feed: FeedRecord): Promise<RefreshOneResult> {
    const app = this.store;
    const out: RefreshOneResult = { added: 0, error: '' };
    if (!app) return out;
    const res = await FeedFetcher.fetchText(feed.url, feed.etag, feed.lastModified);
    if (res.notModified) {
      feed.lastFetchedAt = Date.now();
      feed.error = '';
      await app.database.upsertFeed(feed);
      return out;
    }
    if (!res.ok) {
      feed.error = res.error || '刷新失败';
      await app.database.upsertFeed(feed);
      out.error = feed.error;
      return out;
    }
    let parsed: ParsedFeed | null = parseFeed(res.body, feed.url);
    let etag = res.etag;
    let lastModified = res.lastModified;
    if (!parsed) {
      const candidates = discoverFeeds(res.body, feed.url);
      if (candidates.length > 0) {
        const res2 = await FeedFetcher.fetchText(candidates[0], '', '');
        if (res2.ok) {
          parsed = parseFeed(res2.body, candidates[0]);
          if (parsed) {
            feed.url = candidates[0];
            etag = res2.etag;
            lastModified = res2.lastModified;
          }
        }
      }
    }
    if (!parsed) {
      feed.error = '这个地址不是有效的 RSS / Atom 源';
      await app.database.upsertFeed(feed);
      out.error = feed.error;
      return out;
    }
    const existing = this.itemsOf(feed.id);
    const now = Date.now();
    const incoming = this.toItems(feed, parsed, existing, now);
    let added = 0;
    for (let i = 0; i < incoming.length; i++) {
      let hit = false;
      for (let k = 0; k < existing.length; k++) {
        if (existing[k].id === incoming[i].id) hit = true;
      }
      if (!hit) added++;
    }
    feed.title = parsed.title || feed.title;
    feed.siteUrl = parsed.siteUrl || feed.siteUrl;
    feed.description = parsed.description || feed.description;
    feed.etag = etag;
    feed.lastModified = lastModified;
    feed.lastFetchedAt = now;
    feed.error = '';
    await app.database.upsertFeed(feed);
    await app.database.upsertFeedItems(incoming);
    await app.database.pruneFeedItems(feed.id, KEEP_PER_FEED);
    out.added = added;
    return out;
  }

  /** 解析结果 → 本地记录；已读 / 收藏 / 正文缓存按 id 继承。 */
  private toItems(feed: FeedRecord, parsed: ParsedFeed, existing: FeedItemRecord[], now: number): FeedItemRecord[] {
    const byId = new Map<string, FeedItemRecord>();
    for (let i = 0; i < existing.length; i++) byId.set(existing[i].id, existing[i]);
    const out: FeedItemRecord[] = [];
    for (let i = 0; i < parsed.items.length; i++) {
      const p = parsed.items[i];
      if (!p.link) continue;
      const id = itemIdOf(feed.id, p);
      const old = byId.get(id);
      out.push({
        id: id,
        feedId: feed.id,
        guid: p.guid,
        title: p.title,
        author: p.author || (old ? old.author : ''),
        link: p.link || (old ? old.link : ''),
        publishedAt: p.publishedAt > 0 ? p.publishedAt : (old ? old.publishedAt : now),
        summary: p.summary,
        imageUrl: p.imageUrl || (old ? old.imageUrl : ''),
        contentPath: old ? old.contentPath : '',
        read: old ? old.read : false,
        starred: old ? old.starred : false,
        fetchedAt: now,
        position: old ? old.position : 0,
        progress: old ? old.progress : 0
      });
    }
    return out;
  }

  // ------------------------------------------------------------------ 阅读 / 状态

  async markRead(id: string, read: boolean): Promise<void> {
    const app = this.store;
    const item = this.findItem(id);
    if (!app || !item) return;
    item.read = read;
    this.items = this.items.map((i: FeedItemRecord): FeedItemRecord => i.id === id ? item : i);
    await app.database.updateFeedItemFlags(id, read, item.starred);
  }

  async markAllRead(feedId: string): Promise<void> {
    const app = this.store;
    if (!app) return;
    const changed: FeedItemRecord[] = [];
    this.items = this.items.map((i: FeedItemRecord): FeedItemRecord => {
      if ((feedId !== '' && i.feedId !== feedId) || i.read) return i;
      const next: FeedItemRecord = {
        id: i.id, feedId: i.feedId, guid: i.guid, title: i.title, author: i.author, link: i.link,
        publishedAt: i.publishedAt, summary: i.summary, imageUrl: i.imageUrl, contentPath: i.contentPath,
        read: true, starred: i.starred, fetchedAt: i.fetchedAt, position: i.position, progress: i.progress
      };
      changed.push(next);
      return next;
    });
    for (let i = 0; i < changed.length; i++) {
      await app.database.updateFeedItemFlags(changed[i].id, true, changed[i].starred);
    }
  }

  async toggleStar(id: string): Promise<void> {
    const app = this.store;
    const item = this.findItem(id);
    if (!app || !item) return;
    item.starred = !item.starred;
    this.items = this.items.map((i: FeedItemRecord): FeedItemRecord => i.id === id ? item : i);
    await app.database.updateFeedItemFlags(id, item.read, item.starred);
  }

  async deleteItem(id: string): Promise<void> {
    const app = this.store;
    if (!app) return;
    this.items = this.items.filter((i: FeedItemRecord): boolean => i.id !== id);
    await app.database.deleteFeedItem(id);
  }

  async removeFeed(id: string): Promise<void> {
    const app = this.store;
    if (!app) return;
    const gone = this.items.filter((i: FeedItemRecord): boolean => i.feedId === id);
    this.feeds = this.feeds.filter((f: FeedRecord): boolean => f.id !== id);
    this.items = this.items.filter((i: FeedItemRecord): boolean => i.feedId !== id);
    await app.database.deleteFeed(id);
    // 文章划线的 book_id 是 feed:<itemId>；删源时一并清掉，避免笔记页留下孤儿
    for (let i = 0; i < gone.length; i++) {
      await app.database.deleteBook('feed:' + gone[i].id);
    }
    this.removeFeedCache(id);
    this.message = '已移除订阅';
  }

  /** 删掉这个源的正文与图片缓存；删不干净也不影响订阅移除。 */
  private removeFeedCache(feedId: string): void {
    const ctx = this.store ? this.store.getContext() : null;
    if (!ctx) return;
    const root = `${ctx.filesDir}/feeds`;
    const dirs = [`${root}/articles`, `${root}/media`];
    for (let i = 0; i < dirs.length; i++) {
      try {
        const names = fs.listFileSync(dirs[i]);
        for (let k = 0; k < names.length; k++) {
          const name = names[k];
          if (name.indexOf(feedId) < 0) continue;
          const path = `${dirs[i]}/${name}`;
          try {
            const stat = fs.statSync(path);
            if (stat.isDirectory()) FeedStore.removeTree(path);
            else fs.unlinkSync(path);
          } catch (_e) {
            // ignore
          }
        }
      } catch (_e) {
        // 目录不存在
      }
    }
  }

  private static removeTree(dir: string): void {
    try {
      const names = fs.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        const path = `${dir}/${names[i]}`;
        try {
          const stat = fs.statSync(path);
          if (stat.isDirectory()) FeedStore.removeTree(path);
          else fs.unlinkSync(path);
        } catch (_e) {
          // ignore
        }
      }
      fs.rmdirSync(dir);
    } catch (_e) {
      // ignore
    }
  }

  /** 阅读页翻页时调用；合并 1.2s 内的多次写入。 */
  saveProgress(id: string, position: number, progress: number): void {
    const item = this.findItem(id);
    if (!item) return;
    item.position = position;
    item.progress = progress;
    item.read = true;
    this.items = this.items.map((i: FeedItemRecord): FeedItemRecord => i.id === id ? item : i);
    this.dirtyProgress.set(id, item);
    if (this.progressTimer < 0) {
      this.progressTimer = setTimeout((): void => {
        this.progressTimer = -1;
        this.flushProgress().catch((e: Error): void => log('flush progress failed', e));
      }, 1200);
    }
  }

  async flushProgress(): Promise<void> {
    const app = this.store;
    if (!app) return;
    const dirty: FeedItemRecord[] = [];
    this.dirtyProgress.forEach((item: FeedItemRecord): void => {
      dirty.push(item);
    });
    this.dirtyProgress.clear();
    for (let i = 0; i < dirty.length; i++) {
      const d = dirty[i];
      await app.database.updateFeedItemProgress(d.id, d.position, d.progress);
    }
  }

  // ------------------------------------------------------------------ 正文

  async openArticle(id: string): Promise<OpenedArticle> {
    const app = this.store;
    const item = this.findItem(id);
    if (!app || !item) return { source: null, error: '这篇文章不在订阅列表里', item: null };
    const feed = this.findFeed(item.feedId);
    const ctx = app.getContext();
    if (!feed || !ctx) return { source: null, error: '订阅源不存在', item: item };
    const mediaDir = `${ctx.filesDir}/feeds/media/${item.id}`;
    const contentPath = `${ctx.filesDir}/feeds/articles/${item.id}.json`;
    let blocks: Block[] | null = null;
    if (item.contentPath && exists(item.contentPath)) {
      blocks = FeedStore.readBlocks(item.contentPath);
      if (blocks && blocks.length === 0) blocks = null;
    }
    if (!blocks) {
      if (!item.link) return { source: null, error: '这篇文章没有原文链接', item: item };
      const res = await FeedFetcher.fetchPage(item.link);
      if (!res.ok) {
        return { source: null, error: res.error || '原文抓取失败，可以用浏览器打开', item: item };
      }
      const ext = extractArticle(res.body, item.link);
      const conv = htmlToBlocks(ext.html, '', true);
      blocks = await this.prepareImages(conv.blocks, mediaDir, item.id, item.link);
      if (blocks.length === 0) {
        return { source: null, error: '没能从这篇网页里提取出正文，可以用浏览器打开原文', item: item };
      }
      FeedStore.writeBlocks(contentPath, blocks);
      item.contentPath = contentPath;
      // 列表标题跟源保持一致；提取出的网页标题常常带站点后缀，不覆盖
      if (!item.title) item.title = ext.title;
      if (ext.author) item.author = ext.author;
      if (ext.publishedAt > 0) item.publishedAt = ext.publishedAt;
      this.items = this.items.map((i: FeedItemRecord): FeedItemRecord => i.id === id ? item : i);
      await app.database.updateFeedItemContent(id, contentPath, item.title, item.author, item.publishedAt);
    }
    if (!blocks) return { source: null, error: '正文为空', item: item };
    const source = new FeedArticleSource(item.title, item.author || feed.title, feed.title, blocks, mediaDir);
    this.markRead(id, true).catch((e: Error): void => log('mark read failed', e));
    return { source: source, error: '', item: item };
  }

  private async prepareImages(blocks: Block[], mediaDir: string, itemId: string, referer: string): Promise<Block[]> {
    const out: Block[] = [];
    const seen = new Map<string, string>();
    let count = 0;
    let totalBytes = 0;
    for (let i = 0; i < blocks.length; i++) {
      const b = blocks[i];
      if (b.kind !== 'image') {
        out.push(b);
        continue;
      }
      const ib = b as ImageBlock;
      if (!/^https?:\/\//i.test(ib.src)) {
        out.push(b);
        continue;
      }
      let local = seen.get(ib.src);
      if (!local) {
        if (count >= MAX_ART_IMAGES) continue;
        const got = await this.downloadImage(ib.src, mediaDir, count, referer);
        if (!got) continue;
        if (totalBytes + got.size > 12 * 1024 * 1024) {
          try {
            fs.unlinkSync(`${mediaDir}/${got.name}`);
          } catch (_e) {
            // ignore
          }
          continue;
        }
        totalBytes += got.size;
        local = got.name;
        seen.set(ib.src, local);
        ib.width = got.width;
        ib.height = got.height;
        count++;
      }
      ib.src = local;
      out.push(ib);
    }
    if (out.length === 0) log(`no blocks after images ${itemId}`);
    return out;
  }

  private async downloadImage(url: string, dir: string, index: number, referer: string): Promise<ImageDownload | null> {
    const name = `img-${index}.${extOf(url)}`;
    const path = `${dir}/${name}`;
    if (!exists(path)) {
      try {
        fs.mkdirSync(dir, true);
      } catch (_e) {
        // 目录已存在
      }
      const bytes = await FeedFetcher.fetchBytes(url, referer);
      if (!bytes || bytes.byteLength === 0) {
        return null;
      }
      try {
        const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        try {
          fs.writeSync(file.fd, bytes);
        } finally {
          fs.closeSync(file.fd);
        }
      } catch (e) {
        log('write image failed', e);
        return null;
      }
    }
    const dim = await FeedStore.imageSize(path);
    if (dim[0] <= 0 || dim[1] <= 0) {
      try {
        fs.unlinkSync(path);
      } catch (_e) {
        // 删不掉就留着，下次覆盖
      }
      return null;
    }
    let bytes = 0;
    try {
      bytes = fs.statSync(path).size;
    } catch (_e) {
      bytes = 0;
    }
    return { name: name, width: dim[0], height: dim[1], size: bytes };
  }

  private static async imageSize(path: string): Promise<number[]> {
    const size: number[] = [0, 0];
    try {
      const src = image.createImageSource(path);
      const info = await src.getImageInfo();
      if (info.size.width > 0 && info.size.height > 0) {
        size[0] = info.size.width;
        size[1] = info.size.height;
      }
    } catch (_e) {
      // 取不到尺寸时排版给占位
    }
    return size;
  }

  private static readBlocks(path: string): Block[] | null {
    try {
      const text = fs.readTextSync(path);
      const blocks = JSON.parse(text) as Block[];
      return blocks instanceof Array ? blocks : null;
    } catch (e) {
      log('read blocks failed', e);
      return null;
    }
  }

  private static writeBlocks(path: string, blocks: Block[]): void {
    const dir = path.substring(0, path.lastIndexOf('/'));
    try {
      fs.mkdirSync(dir, true);
    } catch (_e) {
      // 已存在
    }
    const text = JSON.stringify(blocks);
    try {
      const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, text);
      } finally {
        fs.closeSync(file.fd);
      }
    } catch (e) {
      log('write blocks failed', e);
    }
  }
}

interface RefreshOneResult {
  added: number;
  error: string;
}
