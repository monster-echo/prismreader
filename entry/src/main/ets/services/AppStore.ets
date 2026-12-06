import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { preferences } from '@kit.ArkData';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppConstants, BreakpointType } from '../common/Constants';
import { Layout } from '../common/Layout';
import { ThemeManager } from '../common/ThemeManager';
import { ReaderSettings } from '../common/Types';
import {
  AnnotationRecord,
  BookRecord,
  ReadStatDay,
  ReadingLocator,
  ShelfGroup,
  cloneBook,
  dayKey,
  formatDate
} from '../book/Model';
import { BackupBundle, BackupData, buildBackup, mergeBackup, parseBackup, previewBackup } from '../book/BackupFormat';
import { cleanSubjects } from '../book/Subjects';
import { ReadingCard } from './ReadingCard';
import { ReadStatRow, ReaderDatabase } from './ReaderDatabase';
import { IapService } from './IapService';
import { LocalAccess } from './LocalAccess';
import { WebDavSync } from './WebDavSync';
import { ProLicense } from './ProLicense';
import { BookImporter, ImportSink } from './BookImporter';

const TAG = 'PrismStore';

/** 备份导出结果：成功 / 取消 / 失败要说清楚，界面不能把「取消」当成功。 */
export interface ExportOutcome {
  ok: boolean;
  message: string;
}

/** 系统保存面板返回的是 URI 数组（通常只有一个），取消时为空。 */
function firstUri(list: string[]): string {
  return list && list.length > 0 && typeof list[0] === 'string' ? list[0] : '';
}
/** 进度写库的合并窗口：翻页很频繁，没必要每翻一页就落一次盘。 */
const PROGRESS_FLUSH_MS = 1500;

@ObservedV2
export class AppStore implements ImportSink {
  private static instance: AppStore | null = null;

  static getInstance(): AppStore {
    if (!AppStore.instance) {
      AppStore.instance = new AppStore();
    }
    return AppStore.instance;
  }

  private db: ReaderDatabase = new ReaderDatabase();
  private context: common.UIAbilityContext | null = null;
  /** 待落盘的进度：bookId → 记录 */
  private dirtyProgress: Map<string, BookRecord> = new Map();
  private progressTimer: number = -1;
  private dirtyStats: Map<string, number> = new Map();
  private statsTimer: number = -1;
  private pdfZooms: Map<string, number> = new Map();
  private pdfZoomTimer: number = -1;
  /** 第一次窗口尺寸：直接用断点，不做滞回（否则 1440vp 的平板会停在 sm）。 */
  private layoutReady: boolean = false;

  @Trace initialized: boolean = false;
  @Trace settings: ReaderSettings = new ReaderSettings();
  @Trace books: BookRecord[] = [];
  @Trace annotations: AnnotationRecord[] = [];
  @Trace groups: ShelfGroup[] = [];
  @Trace readStats: ReadStatDay[] = [];
  /** 正在后台解析 / 建索引的书数（书架上显示骨架进度） */
  @Trace importing: number = 0;
  @Trace importMessage: string = '';
  /** 系统文件管理器「打开方式」送进来、还没处理的书（隐私同意前先暂存） */
  @Trace pendingOpenUri: string = '';
  /** 导入完成后需要直接打开的书 ID；Index 监听它跳阅读页，读完清空 */
  @Trace openRequest: string = '';
  @Trace currentBreakpoint: BreakpointType = 'sm';
  @Trace windowWidthVp: number = 360;
  @Trace windowHeightVp: number = 780;
  @Trace statusBarVp: number = 0;
  @Trace navBarVp: number = 0;
  /** Pro 权益：来自 IAP 购买记录，不随阅读设置一起读写 */
  @Trace proActive: boolean = false;

  get isPro(): boolean {
    return this.proActive;
  }

  getContext(): common.UIAbilityContext | null {
    return this.context;
  }

  /** 订阅模块复用同一个 RDB；FeedStore 通过它读写 feed / feed_item。 */
  get database(): ReaderDatabase {
    return this.db;
  }

  async init(context: common.UIAbilityContext): Promise<void> {
    this.context = context;
    ProLicense.init(context);
    this.proActive = ProLicense.isPro();
    await this.db.init(context);
    this.settings = ReaderSettings.fromJson(await this.db.getSetting('settings'));
    this.loadPdfZooms(await this.db.getSetting('pdf_zooms'));
    this.readStats = (await this.db.listReadStats()).map((row: ReadStatRow): ReadStatDay => {
      const d: ReadStatDay = { day: row.day, ms: row.ms };
      return d;
    });
    // 隐私声明由平台隐私托管在应用启动前完成，这里直接加载书架。
    await this.bootstrap();
    this.initialized = true;
    const dav = WebDavSync.getInstance();
    dav.ensureLoaded(this.db).then((): void => {
      if (dav.config.enabled && dav.config.autoSync && dav.config.url) {
        dav.syncNow(this, true).catch((): void => {});
      }
    }).catch((): void => {});
  }

  private async bootstrap(): Promise<void> {
    await this.reloadAll();
    // 文件夹书库的持久授权每次启动都要重新激活
    const uris: string[] = [];
    for (let i = 0; i < this.books.length; i++) {
      if (this.books[i].fromFolder && this.books[i].uri) uris.push(this.books[i].uri);
    }
    await LocalAccess.activate(uris);
    // 内置《使用指南》：唯一的随包示例书
    await BookImporter.ensureGuideBook(this.context as common.UIAbilityContext, this);
  }

  async reloadAll(): Promise<void> {
    this.books = await this.db.listBooks();
    this.annotations = await this.db.listAnnotations('');
    this.groups = await this.db.listGroups();
  }

  // ------------------------------------------------------------------ 设置 / Pro

  async persistSettings(): Promise<void> {
    await this.db.setSetting('settings', this.settings.toJson());
    this.mirrorTheme();
  }

  /**
   * 把深浅色偏好镜像到 Preferences：EntryAbility 要在首帧之前同步读到它
   * （数据库只有异步接口，等它回来界面已经按系统色画了一帧）。
   */
  private mirrorTheme(): void {
    try {
      const prefs = preferences.getPreferencesSync(this.context as common.UIAbilityContext,
        { name: AppConstants.PREFS_NAME });
      prefs.putSync('themeMode', this.settings.themeMode);
      prefs.flushSync();
    } catch (e) {
      hilog.warn(0x0001, TAG, 'mirror theme failed: %{public}s', JSON.stringify(e));
    }
  }

  async setProActive(active: boolean): Promise<void> {
    if (active) {
      ProLicense.grant(AppConstants.IAP_PRO);
    } else {
      ProLicense.revoke();
    }
    this.proActive = ProLicense.isPro();
  }

  async setThemeMode(mode: 'light' | 'dark' | 'system'): Promise<void> {
    this.settings.themeMode = mode;
    await this.persistSettings();
    ThemeManager.applyMode(mode);
  }

  /** 排版等阅读设置改动后调用：统一落盘（节流由调用方掌握）。 */
  settingsChanged(): void {
    this.persistSettings().catch((e: Error): void => {
      hilog.warn(0x0001, TAG, 'persist settings failed: %{public}s', e.message);
    });
  }

  // ------------------------------------------------------------------ 断点

  updateWindowLayout(widthVp: number, heightVp: number): void {
    const bp = this.layoutReady ? Layout.resolveBreakpoint(widthVp, this.currentBreakpoint) : Layout.breakpointFor(widthVp);
    this.layoutReady = true;
    this.currentBreakpoint = bp;
    this.windowWidthVp = Math.round(widthVp);
    this.windowHeightVp = Math.round(heightVp);
    AppStorage.setOrCreate('currentBreakpoint', bp);
  }

  updateSafeArea(statusBarVp: number, navBarVp: number): void {
    this.statusBarVp = statusBarVp;
    this.navBarVp = navBarVp;
  }

  // ------------------------------------------------------------------ 书架

  findBook(id: string): BookRecord | undefined {
    for (let i = 0; i < this.books.length; i++) {
      if (this.books[i].id === id) return this.books[i];
    }
    return undefined;
  }

  private replaceBook(book: BookRecord): void {
    let replaced = false;
    for (let i = 0; i < this.books.length; i++) {
      if (this.books[i].id === book.id) {
        this.books.splice(i, 1, book);
        replaced = true;
        break;
      }
    }
    if (!replaced) {
      this.books.push(book);
    }
  }

  /** ImportSink：导入器每解析完一本书回调一次。 */
  async onBook(book: BookRecord): Promise<void> {
    this.replaceBook(book);
    await this.db.upsertBook(book);
  }

  async upsertBook(book: BookRecord): Promise<void> {
    this.replaceBook(book);
    await this.db.upsertBook(book);
  }

  async removeBook(id: string, deleteCopy: boolean): Promise<void> {
    const book = this.findBook(id);
    for (let i = 0; i < this.books.length; i++) {
      if (this.books[i].id === id) {
        this.books.splice(i, 1);
        break;
      }
    }
    const kept: AnnotationRecord[] = [];
    for (let i = 0; i < this.annotations.length; i++) {
      if (this.annotations[i].bookId !== id) kept.push(this.annotations[i]);
    }
    this.annotations = kept;
    this.dirtyProgress.delete(id);
    await this.db.deleteBook(id);
    if (deleteCopy && book && book.localPath && this.context) {
      BookImporter.deleteBookFiles(this.context, book);
    }
  }

  async markFinished(id: string, finished: boolean): Promise<void> {
    const book = this.findBook(id);
    if (!book) return;
    const next = cloneBook(book);
    next.finished = finished;
    if (finished) {
      next.progress = 1;
    } else if (next.progress >= 1) {
      next.progress = 0;
    }
    this.replaceBook(next);
    await this.db.upsertBook(next);
  }

  /** 手动改书名 / 作者 / 内容分类；分类是书架筛选的主入口。 */
  async updateBookMeta(id: string, title: string, author: string, subjects: string[]): Promise<void> {
    const book = this.findBook(id);
    if (!book) return;
    const next = cloneBook(book);
    next.title = title.trim() || book.title;
    next.author = author.trim();
    next.subjects = cleanSubjects(subjects);
    this.replaceBook(next);
    await this.db.upsertBook(next);
  }

  async setBookGroups(id: string, groupIds: string[]): Promise<void> {
    const book = this.findBook(id);
    if (!book) return;
    const next = cloneBook(book);
    next.groupIds = groupIds.slice();
    this.replaceBook(next);
    await this.db.upsertBook(next);
  }

  async markBooksFinished(ids: string[], finished: boolean): Promise<void> {
    for (let i = 0; i < ids.length; i++) {
      await this.markFinished(ids[i], finished);
    }
  }

  async addBooksToGroup(ids: string[], groupIds: string[]): Promise<void> {
    if (groupIds.length === 0) return;
    for (let i = 0; i < ids.length; i++) {
      const b = this.findBook(ids[i]);
      if (!b) continue;
      const merged = b.groupIds.slice();
      for (let g = 0; g < groupIds.length; g++) {
        if (merged.indexOf(groupIds[g]) < 0) merged.push(groupIds[g]);
      }
      await this.setBookGroups(b.id, merged);
    }
  }

  async removeBooks(ids: string[], deleteCopy: boolean = true): Promise<void> {
    for (let i = 0; i < ids.length; i++) {
      await this.removeBook(ids[i], deleteCopy);
    }
  }

  async addGroup(name: string): Promise<ShelfGroup> {
    const now = Date.now();
    const group: ShelfGroup = { id: `g_${now}`, name: name.trim(), createdAt: now };
    this.groups.push(group);
    await this.db.upsertGroup(group);
    return group;
  }

  async renameGroup(id: string, name: string): Promise<void> {
    for (let i = 0; i < this.groups.length; i++) {
      if (this.groups[i].id === id) {
        const g: ShelfGroup = { id: id, name: name.trim(), createdAt: this.groups[i].createdAt };
        this.groups.splice(i, 1, g);
        await this.db.upsertGroup(g);
        return;
      }
    }
  }

  async removeGroup(id: string): Promise<void> {
    for (let i = 0; i < this.groups.length; i++) {
      if (this.groups[i].id === id) {
        this.groups.splice(i, 1);
        break;
      }
    }
    for (let i = 0; i < this.books.length; i++) {
      if (this.books[i].groupIds.indexOf(id) >= 0) {
        const next = cloneBook(this.books[i]);
        next.groupIds = next.groupIds.filter((g: string): boolean => g !== id);
        this.replaceBook(next);
        await this.db.upsertBook(next);
      }
    }
    await this.db.deleteGroup(id);
  }

  /**
   * 阅读器上报进度：内存立即更新（书架卡片马上刷新），落盘按 1.5s 合并。
   * elapsedMs 是这次阅读会话新产生的时长。
   */
  reportProgress(bookId: string, locator: ReadingLocator, chapterTitle: string, progress: number,
    elapsedMs: number): void {
    const book = this.findBook(bookId);
    if (!book) return;
    const next = cloneBook(book);
    next.locator = { chapter: locator.chapter, start: locator.start, page: locator.page, excerpt: locator.excerpt };
    next.chapterTitle = chapterTitle;
    next.progress = Math.min(1, Math.max(book.progress, progress));
    if (next.progress >= 0.995) {
      next.finished = true;
      next.progress = 1;
    }
    if (elapsedMs > 0) {
      next.totalReadMs += elapsedMs;
      this.addReadTime(elapsedMs);
    }
    if (locator.start > 0 || locator.page > 0 || chapterTitle) {
      next.lastReadAt = Date.now();
    }
    this.replaceBook(next);
    this.dirtyProgress.set(bookId, next);
    this.scheduleProgressFlush();
    try {
      ReadingCard.publish(this.context as common.Context, next, chapterTitle, next.progress);
    } catch (_e) {
      // 卡片刷新失败不影响阅读
    }
  }

  private scheduleProgressFlush(): void {
    if (this.progressTimer >= 0) return;
    this.progressTimer = setTimeout(() => {
      this.progressTimer = -1;
      this.flushProgress().catch((e: Error): void => {
        hilog.warn(0x0001, TAG, 'flush progress failed: %{public}s', e.message);
      });
    }, PROGRESS_FLUSH_MS);
  }

  /** 退出阅读器 / 应用切后台时调用，立刻把进度写盘。 */
  async flushProgress(): Promise<void> {
    if (this.progressTimer >= 0) {
      clearTimeout(this.progressTimer);
      this.progressTimer = -1;
    }
    const pending: BookRecord[] = [];
    this.dirtyProgress.forEach((b: BookRecord) => {
      pending.push(b);
    });
    this.dirtyProgress.clear();
    for (let i = 0; i < pending.length; i++) {
      await this.db.upsertBook(pending[i]);
    }
  }

  // ------------------------------------------------------------------ 笔记

  annotationsFor(bookId: string): AnnotationRecord[] {
    return this.annotations.filter((a: AnnotationRecord): boolean => a.bookId === bookId);
  }

  async addAnnotation(a: AnnotationRecord): Promise<void> {
    this.annotations.push(a);
    await this.db.upsertAnnotation(a);
  }

  async updateAnnotation(a: AnnotationRecord): Promise<void> {
    for (let i = 0; i < this.annotations.length; i++) {
      if (this.annotations[i].id === a.id) {
        this.annotations.splice(i, 1, a);
        break;
      }
    }
    await this.db.upsertAnnotation(a);
  }

  async removeAnnotation(id: string): Promise<void> {
    for (let i = 0; i < this.annotations.length; i++) {
      if (this.annotations[i].id === id) {
        this.annotations.splice(i, 1);
        break;
      }
    }
    await this.db.deleteAnnotation(id);
  }

  private loadPdfZooms(raw: string): void {
    this.pdfZooms.clear();
    if (!raw) return;
    try {
      const obj = JSON.parse(raw) as Record<string, number>;
      const keys = Object.keys(obj);
      for (let i = 0; i < keys.length; i++) {
        const v = obj[keys[i]];
        if (typeof v === 'number' && v >= 0.1 && v <= 10) {
          this.pdfZooms.set(keys[i], v);
        }
      }
    } catch (_e) {
      // ignore
    }
  }

  getPdfZoom(bookId: string): number {
    if (!bookId) return 0;
    return this.pdfZooms.get(bookId) || 0;
  }

  setPdfZoom(bookId: string, zoom: number): void {
    if (!bookId || zoom < 0.1 || zoom > 10) return;
    const rounded = Math.round(zoom * 100) / 100;
    if (this.pdfZooms.get(bookId) === rounded) return;
    this.pdfZooms.set(bookId, rounded);
    if (this.pdfZoomTimer >= 0) clearTimeout(this.pdfZoomTimer);
    this.pdfZoomTimer = setTimeout((): void => {
      this.pdfZoomTimer = -1;
      const obj: Record<string, number> = {};
      this.pdfZooms.forEach((v: number, k: string): void => {
        obj[k] = v;
      });
      this.db.setSetting('pdf_zooms', JSON.stringify(obj)).catch((): void => {});
    }, 600);
  }

  // ------------------------------------------------------------------ 阅读时长

  addReadTime(ms: number): void {
    if (ms <= 0) return;
    const day = dayKey(Date.now());
    let found = false;
    for (let i = 0; i < this.readStats.length; i++) {
      if (this.readStats[i].day === day) {
        this.readStats.splice(i, 1, { day: day, ms: this.readStats[i].ms + ms });
        found = true;
        break;
      }
    }
    if (!found) {
      this.readStats.push({ day: day, ms: ms });
      this.readStats.sort((a: ReadStatDay, b: ReadStatDay): number => a.day.localeCompare(b.day));
    }
    this.dirtyStats.set(day, (this.dirtyStats.get(day) || 0) + ms);
    if (this.statsTimer < 0) {
      this.statsTimer = setTimeout(() => {
        this.statsTimer = -1;
        this.flushStats().catch((e: Error): void => {
          hilog.warn(0x0001, TAG, 'flush stats failed: %{public}s', e.message);
        });
      }, 5000);
    }
  }

  async flushStats(): Promise<void> {
    if (this.statsTimer >= 0) {
      clearTimeout(this.statsTimer);
      this.statsTimer = -1;
    }
    const days: string[] = [];
    this.dirtyStats.forEach((_ms: number, day: string) => {
      days.push(day);
    });
    for (let i = 0; i < days.length; i++) {
      const ms = this.dirtyStats.get(days[i]) || 0;
      await this.db.addReadTime(days[i], ms, false);
    }
    this.dirtyStats.clear();
  }

  /** 今天 / 最近 N 天的阅读时长（毫秒）。 */
  readMsOf(day: string): number {
    for (let i = 0; i < this.readStats.length; i++) {
      if (this.readStats[i].day === day) return this.readStats[i].ms;
    }
    return 0;
  }

  // ------------------------------------------------------------------ 导入

  /** 文件选择器：一次导入多本。返回成功入库的本书数。 */
  async importPickedFiles(): Promise<number> {
    if (!this.context) return 0;
    return await BookImporter.importPickedFiles(this.context, this);
  }

  /** 授权一个本机文件夹作为书库（只索引、原地读取）。 */
  async importFolder(): Promise<number> {
    if (!this.context) return 0;
    return await BookImporter.importPickedFolder(this.context, this);
  }

  /** ImportSink 进度：书架上显示 / 隐藏骨架。 */
  importStarted(): void {
    this.importing++;
  }

  importFinished(message: string): void {
    this.importing = Math.max(0, this.importing - 1);
    this.importMessage = message;
  }

  /** 系统文件管理器「打开方式」送进来的书。 */
  handleIncomingFile(uri: string): void {
    this.pendingOpenUri = uri;
  }

  /**
   * 处理「打开方式」送进来的书：导入后由 Index 监听 openRequest 跳阅读页。
   */
  async consumePendingFile(): Promise<void> {
    const uri = this.pendingOpenUri;
    if (!uri || !this.context) return;
    this.pendingOpenUri = '';
    const target = await BookImporter.importAndLocate(this.context, this, uri);
    if (target) {
      this.openRequest = target;
    }
  }

  /** Index 打开完书后调用，避免返回书架时又被跳回阅读页。 */
  clearOpenRequest(): void {
    this.openRequest = '';
  }

  // ------------------------------------------------------------------ 备份

  /** 生成备份文件并交给系统保存面板。 */
  async exportBackup(): Promise<ExportOutcome> {
    if (!this.context) return { ok: false, message: '应用尚未准备好' };
    await this.flushProgress();
    await this.flushStats();
    const data: BackupData = {
      groups: this.groups.slice(),
      books: this.books.slice(),
      annotations: this.annotations.slice(),
      readStats: this.readStats.slice()
    };
    const json = buildBackup(data, this.settings.toJson());
    try {
      const saver = new picker.DocumentViewPicker(this.context);
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [`PrismReader_备份_${formatDate(Date.now(), false).replace(/-/g, '')}.json`];
      const uri = firstUri(await saver.save(options));
      if (!uri) return { ok: false, message: '已取消' };
      const file = await fs.open(uri, fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        await fs.write(file.fd, json);
      } finally {
        fs.closeSync(file.fd);
      }
      return { ok: true, message: '备份已导出' };
    } catch (e) {
      const msg = e instanceof Error ? e.message : JSON.stringify(e);
      hilog.warn(0x0001, TAG, 'export backup failed: %{public}s', msg);
      // 用户在系统面板点了取消时也走这里：没有错误码就当作「已取消」
      const cancelled = (e as BusinessError).code === undefined || String(msg).indexOf('cancel') >= 0;
      return { ok: false, message: cancelled ? '已取消' : '导出失败，请重试' };
    }
  }

  /** 从系统文件选择器挑一份备份并解析；取消或解析失败返回 null（原因见 ImportSink 无关，这里用 message）。 */
  async pickBackup(): Promise<BackupBundle | null> {
    if (!this.context) return null;
    try {
      const docPicker = new picker.DocumentViewPicker(this.context);
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      options.fileSuffixFilters = ['备份文件|.json'];
      const uris = await docPicker.select(options);
      if (!uris || uris.length === 0) return null;
      const parsed = parseBackup(await fs.readText(uris[0]));
      if (!parsed.ok) {
        this.importMessage = parsed.error;
        return null;
      }
      return parsed.bundle;
    } catch (e) {
      hilog.info(0x0001, TAG, 'pick backup cancelled: %{public}s', JSON.stringify(e));
      return null;
    }
  }

  /** 恢复备份。overwrite=true 用备份覆盖本地书库与笔记；false 按规则合并。 */
  async restoreBackup(bundle: BackupBundle, overwrite: boolean): Promise<string> {
    const preview = previewBackup(bundle);
    if (overwrite) {
      // 覆盖：先清空本地（deleteBook 会级联删掉对应的划线批注），再整份写入备份
      const localBooks = await this.db.listBooks();
      for (let i = 0; i < localBooks.length; i++) {
        await this.db.deleteBook(localBooks[i].id);
      }
      const localGroups = await this.db.listGroups();
      for (let i = 0; i < localGroups.length; i++) {
        await this.db.deleteGroup(localGroups[i].id);
      }
    }
    const local: BackupData = {
      groups: this.groups.slice(),
      books: this.books.slice(),
      annotations: this.annotations.slice(),
      readStats: this.readStats.slice()
    };
    // 覆盖模式下本地数据已清空，merge 的结果就等于备份本身；合并模式下按规则取并集
    const data: BackupData = overwrite
      ? { groups: bundle.groups.slice(), books: bundle.books.slice(), annotations: bundle.annotations.slice(),
        readStats: bundle.readStats.slice() }
      : mergeBackup(local, bundle);
    for (let i = 0; i < data.groups.length; i++) {
      await this.db.upsertGroup(data.groups[i]);
    }
    for (let i = 0; i < data.books.length; i++) {
      await this.db.upsertBook(data.books[i]);
    }
    for (let i = 0; i < data.annotations.length; i++) {
      await this.db.upsertAnnotation(data.annotations[i]);
    }
    if (overwrite) {
      for (let i = 0; i < data.readStats.length; i++) {
        await this.db.addReadTime(data.readStats[i].day, data.readStats[i].ms, true);
      }
    } else {
      const incomingDays: string[] = [];
      for (let i = 0; i < bundle.readStats.length; i++) {
        incomingDays.push(bundle.readStats[i].day);
      }
      for (let i = 0; i < incomingDays.length; i++) {
        const inc = bundle.readStats[i].ms;
        const cur = this.readMsOf(incomingDays[i]);
        if (inc > cur) {
          await this.db.addReadTime(incomingDays[i], inc - cur, false);
        }
      }
    }
    if (bundle.settings) {
      this.settings = ReaderSettings.fromJson(bundle.settings);
      ThemeManager.applyMode(this.settings.themeMode);
      await this.persistSettings();
    }
    this.dirtyProgress.clear();
    this.dirtyStats.clear();
    await this.reloadAll();
    this.readStats = (await this.db.listReadStats()).map((row: ReadStatRow): ReadStatDay => {
      const d: ReadStatDay = { day: row.day, ms: row.ms };
      return d;
    });
    return `已恢复 ${preview.books} 本书、${preview.annotations} 条笔记、${preview.groups} 个分组`;
  }
}
