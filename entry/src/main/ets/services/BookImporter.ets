import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import prismNative from 'libprismreader.so';
import { AppConstants } from '../common/Constants';
import { BookFormat, BookRecord, newLocator } from '../book/Model';
import { formatLabel } from '../book/ShelfLogic';
import { cleanSubjects } from '../book/Subjects';
import { CbzBook } from '../book/CbzBook';
import { EpubBook } from '../book/EpubBook';
import { MarkdownBook } from '../book/MarkdownBook';
import { MobiBook } from '../book/MobiBook';
import { PdfBook } from '../book/PdfBook';
import { TxtBook, TxtIndexResult } from '../book/TxtBook';
import { CoverStore } from './CoverStore';
import { LocalAccess } from './LocalAccess';

const TAG = 'PrismImport';
const CHUNK = 1024 * 1024;

/** 导入器把结果交回应用状态（AppStore 实现它；这样导入器不必依赖 store，避免循环引用）。 */
export interface ImportSink {
  findBook(id: string): BookRecord | undefined;
  onBook(book: BookRecord): Promise<void>;
  importStarted(): void;
  importFinished(message: string): void;
}

export type ImportOutcome = 'added' | 'skipped' | 'relinked' | 'failed' | 'unsupported';

function log(msg: string, e?: Object): void {
  if (e) {
    hilog.warn(0x0001, TAG, '%{public}s %{public}s', msg, e instanceof Error ? e.message : JSON.stringify(e));
  } else {
    hilog.info(0x0001, TAG, '%{public}s', msg);
  }
}

/** 书籍在应用沙盒里的落脚点。 */
export class BookFiles {
  static booksDir(ctx: common.Context): string {
    return `${ctx.filesDir}/books`;
  }

  static ensureDir(dir: string): void {
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (_e) {
      // ignore
    }
  }

  /** 单本导入的沙盒副本。EPUB / CBZ 存成 .zip：系统 zlib 只认 .zip 后缀。 */
  static localPathFor(ctx: common.Context, id: string, format: BookFormat): string {
    const ext = (format === 'epub' || format === 'cbz') ? 'zip' : format;
    return `${BookFiles.booksDir(ctx)}/${id}.${ext}`;
  }

  /** 文件夹书的缓存副本（EPUB / PDF / CBZ / MOBI / MD 解析需要沙盒路径）。 */
  static cachePathFor(ctx: common.Context, id: string, format: BookFormat): string {
    const ext = (format === 'epub' || format === 'cbz') ? 'zip' : format;
    return `${ctx.cacheDir}/src/${id}.${ext}`;
  }

  static epubWorkDir(ctx: common.Context, id: string): string {
    return `${ctx.cacheDir}/epub/${id}`;
  }

  static cbzWorkDir(ctx: common.Context, id: string): string {
    return `${ctx.cacheDir}/cbz/${id}`;
  }

  static mobiWorkDir(ctx: common.Context, id: string): string {
    return `${ctx.cacheDir}/mobi/${id}`;
  }

  static txtIndexPath(ctx: common.Context, id: string): string {
    return `${ctx.cacheDir}/txt/${id}.json`;
  }

  /** 流式复制（src 可以是授权 URI），边读边写，不把文件整个读进内存。 */
  static async copy(src: string, dest: string): Promise<number> {
    BookFiles.ensureDir(dest.substring(0, dest.lastIndexOf('/')));
    const inFd = await fs.open(src, fs.OpenMode.READ_ONLY);
    const outFd = await fs.open(dest, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    let total = 0;
    try {
      const buffer = new ArrayBuffer(CHUNK);
      while (true) {
        const n = await fs.read(inFd.fd, buffer);
        if (n <= 0) break;
        await fs.write(outFd.fd, buffer, { length: n });
        total += n;
      }
    } finally {
      fs.closeSync(inFd.fd);
      fs.closeSync(outFd.fd);
    }
    return total;
  }

  static unlink(path: string): void {
    if (!path) return;
    try {
      if (fs.accessSync(path)) {
        fs.unlinkSync(path);
      }
    } catch (_e) {
      // ignore
    }
  }

  static removeTree(dir: string): void {
    try {
      if (!fs.accessSync(dir)) return;
      const names = fs.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        const child = `${dir}/${names[i]}`;
        if (fs.statSync(child).isDirectory()) {
          BookFiles.removeTree(child);
          try {
            fs.rmdirSync(child);
          } catch (_e) {
            // ignore
          }
        } else {
          BookFiles.unlink(child);
        }
      }
      try {
        fs.rmdirSync(dir);
      } catch (_e) {
        // ignore
      }
    } catch (_e) {
      // ignore
    }
  }
}

export class BookImporter {
  static formatOf(fileName: string): BookFormat | '' {
    const lower = (fileName || '').toLowerCase();
    if (lower.endsWith('.epub')) return 'epub';
    if (lower.endsWith('.txt')) return 'txt';
    if (lower.endsWith('.pdf')) return 'pdf';
    if (lower.endsWith('.md') || lower.endsWith('.markdown')) return 'md';
    if (lower.endsWith('.cbz')) return 'cbz';
    if (lower.endsWith('.mobi')) return 'mobi';
    return '';
  }

  /** URI 最后一段（已解码）作为文件名。 */
  static nameFromUri(uri: string): string {
    let decoded = uri;
    try {
      decoded = decodeURIComponent(uri);
    } catch (_e) {
      decoded = uri;
    }
    const q = decoded.indexOf('?');
    if (q >= 0) decoded = decoded.substring(0, q);
    const slash = decoded.lastIndexOf('/');
    return slash >= 0 ? decoded.substring(slash + 1) : decoded;
  }

  /** 文件名 → 书名 / 作者：「《书名》作者」「书名 - 作者」「书名 作者」都是常见命名。 */
  static titleFromFileName(fileName: string): string[] {
    let base = fileName.replace(/\.(epub|txt|pdf|md|markdown|cbz|mobi)$/i, '').replace(/[._]/g, ' ')
      .replace(/[-_](utf-?8|gbk|gb2312)$/i, '').replace(/\s+/g, ' ').trim();
    let author = '';
    const m1 = /^《(.+?)》\s*(.*)$/.exec(base);
    if (m1 && m1.length > 2) {
      base = m1[1].trim();
      author = m1[2].trim();
    } else {
      const m2 = /^(.+?)\s+[-—–]\s+(.+)$/.exec(base);
      if (m2 && m2.length > 2) {
        base = m2[1].trim();
        author = m2[2].trim();
      }
    }
    // 括号里的「作者：xxx」
    const m3 = /^(.+?)\s*[(（]作者[:：]\s*(.+?)[)）]\s*$/.exec(base);
    if (m3 && m3.length > 2) {
      base = m3[1].trim();
      author = author || m3[2].trim();
    }
    return [base || '未命名', author];
  }

  /** 文件内容 SHA-256（src 可以是授权 URI 或沙盒路径），流式读取，不占内存。 */
  static async sha256Of(src: string): Promise<string> {
    const md = cryptoFramework.createMd('SHA256');
    const file = await fs.open(src, fs.OpenMode.READ_ONLY);
    try {
      const buffer = new ArrayBuffer(CHUNK);
      while (true) {
        const n = await fs.read(file.fd, buffer);
        if (n <= 0) break;
        const blob: cryptoFramework.DataBlob = { data: new Uint8Array(buffer, 0, n) };
        await md.update(blob);
      }
      const digest = await md.digest();
      let hex = '';
      for (let i = 0; i < digest.data.length; i++) {
        hex += digest.data[i].toString(16).padStart(2, '0');
      }
      return hex;
    } finally {
      fs.closeSync(file.fd);
    }
  }

  /** 文件选择器：一次选中多本。取消返回 0。 */
  static async importPickedFiles(ctx: common.UIAbilityContext, sink: ImportSink): Promise<number> {
    let uris: string[] = [];
    try {
      const docPicker = new picker.DocumentViewPicker(ctx);
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = AppConstants.MAX_PICK_COUNT;
      options.fileSuffixFilters = [AppConstants.PICKER_SUFFIX_FILTER];
      uris = await docPicker.select(options);
    } catch (e) {
      log('file picker closed', e);
      return 0;
    }
    return await BookImporter.importUris(ctx, sink, uris, false);
  }

  /**
   * 授权本机文件夹：只索引、原地读取。
   * 返回 -1 表示这台设备不支持选文件夹（部分手机系统如此），界面改为引导选文件。
   */
  static async importPickedFolder(ctx: common.UIAbilityContext, sink: ImportSink): Promise<number> {
    if (!canIUse('SystemCapability.FileManagement.UserFileService.FolderSelection')) {
      return -1;
    }
    let dirs: string[] = [];
    try {
      const docPicker = new picker.DocumentViewPicker(ctx);
      const options = new picker.DocumentSelectOptions();
      options.selectMode = picker.DocumentSelectMode.FOLDER;
      options.maxSelectNumber = 1;
      dirs = await docPicker.select(options);
    } catch (e) {
      log('folder picker closed', e);
      return 0;
    }
    if (!dirs || dirs.length === 0) return 0;
    const dir = dirs[0];
    if (!(await BookImporter.isDirectory(dir))) {
      sink.importFinished('请选择文件夹；当前选择无法作为本机目录');
      return 0;
    }
    await LocalAccess.persist([dir]);
    const files: string[] = [];
    await BookImporter.collectBooks(dir, files, 0);
    if (files.length === 0) {
      sink.importFinished('这个文件夹里没有受支持的电子书或漫画');
      return 0;
    }
    // 文件也固化授权：部分系统版本只认逐个文件的授权
    await LocalAccess.persist(files);
    return await BookImporter.importUris(ctx, sink, files, true);
  }

  private static async isDirectory(target: string): Promise<boolean> {
    let fd = -1;
    try {
      const file = await fs.open(target, fs.OpenMode.READ_ONLY);
      fd = file.fd;
      return fs.statSync(fd).isDirectory();
    } catch (_e) {
      return false;
    } finally {
      if (fd >= 0) {
        try {
          fs.closeSync(fd);
        } catch (_e) {
          // ignore
        }
      }
    }
  }

  /**
   * 递归收集书籍文件。目录 URI 不能用 fs.listFile（只认沙盒路径），
   * 必须 open 拿目录 fd 后交给 native readdir；子项名要百分号编码，否则带 # 等字符的文件名会被当成 URI 片段。
   */
  private static async collectBooks(dir: string, out: string[], depth: number): Promise<void> {
    if (depth > AppConstants.FOLDER_MAX_DEPTH || out.length > AppConstants.FOLDER_MAX_FILES) return;
    let names: string[] = [];
    let fd = -1;
    try {
      const file = await fs.open(dir, fs.OpenMode.READ_ONLY);
      fd = file.fd;
      const listed = prismNative.listDirectoryFd(fd);
      if (listed) {
        names = listed;
      }
    } catch (e) {
      log('list directory failed', e);
    } finally {
      if (fd >= 0) {
        try {
          fs.closeSync(fd);
        } catch (_e) {
          // ignore
        }
      }
    }
    const base = dir.replace(/\/+$/, '');
    for (let i = 0; i < names.length; i++) {
      const name = names[i];
      if (name.startsWith('.')) continue;
      const child = `${base}/${encodeURIComponent(name)}`;
      let isDir = false;
      try {
        isDir = (await fs.stat(child)).isDirectory();
      } catch (_e) {
        continue;
      }
      if (isDir) {
        await BookImporter.collectBooks(child, out, depth + 1);
      } else if (BookImporter.formatOf(name)) {
        out.push(child);
        if (out.length > AppConstants.FOLDER_MAX_FILES) return;
      }
    }
  }

  /**
   * 导入单本并返回它在书架上的 ID（已在书架的返回已有 ID），失败返回空串。
   * 「打开方式」进来的书用它：导入完直接进阅读页。
   */
  static async importAndLocate(ctx: common.UIAbilityContext, sink: ImportSink, uri: string): Promise<string> {
    const fileName = BookImporter.nameFromUri(uri);
    if (!BookImporter.formatOf(fileName)) {
      sink.importFinished('暂不支持这种文件格式（支持 EPUB / TXT / PDF / MD / CBZ / MOBI）');
      return '';
    }
    let hash = '';
    try {
      hash = await BookImporter.sha256Of(uri);
    } catch (_e) {
      // 走 importOne 再报一次具体错误
    }
    const known = hash ? sink.findBook(hash) : undefined;
    const outcome = await BookImporter.importUris(ctx, sink, [uri], false);
    if (known && outcome === 0) return known.id;
    if (outcome > 0) return hash;
    return '';
  }

  static async importUris(ctx: common.UIAbilityContext, sink: ImportSink, uris: string[],
    fromFolder: boolean): Promise<number> {
    if (!uris || uris.length === 0) return 0;
    sink.importStarted();
    let added = 0;
    let skipped = 0;
    let failed = 0;
    for (let i = 0; i < uris.length; i++) {
      const outcome = await BookImporter.importOne(ctx, sink, uris[i], fromFolder);
      if (outcome === 'added' || outcome === 'relinked') added++;
      else if (outcome === 'skipped') skipped++;
      else failed++;
    }
    const parts: string[] = [];
    if (added > 0) parts.push(`导入 ${added} 本`);
    if (skipped > 0) parts.push(`${skipped} 本已在书架`);
    if (failed > 0) parts.push(`${failed} 本无法读取`);
    sink.importFinished(parts.join('，') || '没有导入任何书籍');
    return added;
  }

  /**
   * 导入一本书。书 ID = 文件内容 SHA-256：同一份文件重复导入会被识别；
   * 换机恢复备份后重新导入同一份文件，进度与笔记会按 ID 自动接回去。
   */
  static async importOne(ctx: common.UIAbilityContext, sink: ImportSink, uri: string,
    fromFolder: boolean): Promise<ImportOutcome> {
    const fileName = BookImporter.nameFromUri(uri);
    const format = BookImporter.formatOf(fileName);
    if (!format) return 'unsupported';
    let size = 0;
    let hash = '';
    try {
      size = (await fs.stat(uri)).size;
      hash = await BookImporter.sha256Of(uri);
    } catch (e) {
      log('stat/hash failed', e);
      return 'failed';
    }
    if (!hash) return 'failed';
    const existing = sink.findBook(hash);
    if (existing && !existing.missing) {
      // 已在书架：文件夹书顺带记住新的授权位置
      return 'skipped';
    }
    let localPath = '';
    if (!fromFolder) {
      // 单本导入复制进沙盒：原文件之后被移动 / 删除也不影响阅读
      localPath = BookFiles.localPathFor(ctx, hash, format);
      try {
        if (!fs.accessSync(localPath)) {
          await BookImporter.copyReplace(uri, localPath);
        }
      } catch (e) {
        log('copy to sandbox failed', e);
        return 'failed';
      }
    }
    let title = BookImporter.titleFromFileName(fileName)[0];
    let author = BookImporter.titleFromFileName(fileName)[1];
    let description = '';
    let coverPath = '';
    let subjects: string[] = [];
    try {
      if (format === 'epub') {
        const zipPath = fromFolder ? await BookImporter.cachedSource(ctx, uri, hash, 'epub') : localPath;
        const book = await EpubBook.open(zipPath, BookFiles.epubWorkDir(ctx, hash));
        if (book) {
          title = (book.info.title && book.info.title !== '未命名') ? book.info.title : title;
          author = book.info.author || author;
          description = book.info.description || '';
          subjects = cleanSubjects(book.info.subjects);
          if (book.coverPath) {
            coverPath = await CoverStore.fromImageFile(ctx, hash, book.coverPath);
          }
        }
      } else if (format === 'pdf') {
        const pdfPath = fromFolder ? await BookImporter.cachedSource(ctx, uri, hash, 'pdf') : localPath;
        const opened = PdfBook.open(pdfPath, '');
        if (opened.book) {
          if (opened.book.title && !/\.(dvi|tex|pdf|docx?)$/i.test(opened.book.title)) title = opened.book.title;
          if (opened.book.author) author = opened.book.author;
          subjects = cleanSubjects(opened.book.subjects);
          const thumb = opened.book.render(0, 540, Math.round(540 * opened.book.heights[0] / Math.max(1, opened.book.widths[0])), null);
          if (thumb) {
            coverPath = await CoverStore.save(ctx, hash, thumb);
            thumb.release().catch((): void => {});
          }
          opened.book.release();
        } else if (opened.needPassword) {
          sink.importFinished('这本 PDF 设有打开密码，暂不支持导入');
          if (!fromFolder) BookFiles.unlink(localPath);
          return 'failed';
        }
      } else if (format === 'md') {
        const mdPath = fromFolder ? await BookImporter.cachedSource(ctx, uri, hash, 'md') : localPath;
        const book = MarkdownBook.open(mdPath, title);
        if (book) {
          if (book.info.title && book.info.title !== '未命名') title = book.info.title;
          if (book.info.author) author = book.info.author;
          subjects = cleanSubjects(book.info.subjects);
        }
      } else if (format === 'cbz') {
        const cbzPath = fromFolder ? await BookImporter.cachedSource(ctx, uri, hash, 'cbz') : localPath;
        const book = await CbzBook.open(cbzPath, BookFiles.cbzWorkDir(ctx, hash), title);
        if (book) {
          subjects = cleanSubjects(book.info.subjects);
          if (book.coverPath) {
            coverPath = await CoverStore.fromImageFile(ctx, hash, book.coverPath);
          }
        }
      } else if (format === 'mobi') {
        const mobiPath = fromFolder ? await BookImporter.cachedSource(ctx, uri, hash, 'mobi') : localPath;
        const opened = MobiBook.open(mobiPath, BookFiles.mobiWorkDir(ctx, hash), title);
        if (opened.book) {
          if (opened.book.info.title && opened.book.info.title !== '未命名') title = opened.book.info.title;
          if (opened.book.info.author) author = opened.book.info.author;
          subjects = cleanSubjects(opened.book.info.subjects);
          if (opened.book.coverPath) {
            coverPath = await CoverStore.fromImageFile(ctx, hash, opened.book.coverPath);
          }
        } else if (opened.error) {
          sink.importFinished(opened.error);
          if (!fromFolder) BookFiles.unlink(localPath);
          return 'failed';
        }
      }
    } catch (e) {
      log('parse metadata failed', e);
    }
    try {
      coverPath = await CoverStore.ensure(ctx, hash, coverPath, title, author, formatLabel(format));
    } catch (e) {
      log('cover failed', e);
    }
    if (subjects.length === 0 && existing) subjects = existing.subjects.slice();
    const record: BookRecord = {
      id: hash,
      title: title,
      author: author,
      format: format,
      uri: uri,
      localPath: localPath,
      fileHash: hash,
      fileSize: size,
      coverPath: coverPath,
      description: description,
      subjects: subjects,
      groupIds: existing ? existing.groupIds.slice() : [],
      progress: existing ? existing.progress : 0,
      locator: existing ? existing.locator : newLocator(),
      chapterTitle: existing ? existing.chapterTitle : '',
      totalReadMs: existing ? existing.totalReadMs : 0,
      lastReadAt: existing ? existing.lastReadAt : 0,
      addedAt: existing ? existing.addedAt : Date.now(),
      finished: existing ? existing.finished : false,
      fromFolder: fromFolder,
      missing: false
    };
    await sink.onBook(record);
    if (format === 'txt') {
      // TXT 章节索引在后台建（taskpool），不阻塞导入；建好前按整本一章打开
      BookImporter.buildTxtIndexInBackground(ctx, uri, localPath, hash);
    }
    return existing ? 'relinked' : 'added';
  }

  /** 文件夹书的 EPUB / PDF：解析需要沙盒路径，复制一份到 cacheDir/src。 */
  private static async cachedSource(ctx: common.UIAbilityContext, uri: string, id: string,
    format: BookFormat): Promise<string> {
    const path = BookFiles.cachePathFor(ctx, id, format);
    if (!fs.accessSync(path)) {
      await BookImporter.copyReplace(uri, path);
    }
    return path;
  }

  private static async copyReplace(src: string, dest: string): Promise<void> {
    BookFiles.unlink(dest);
    await BookFiles.copy(src, dest);
  }

  private static buildTxtIndexInBackground(ctx: common.Context, uri: string, localPath: string, id: string): void {
    const src = localPath || uri;
    const out = BookFiles.txtIndexPath(ctx, id);
    BookFiles.ensureDir(out.substring(0, out.lastIndexOf('/')));
    TxtBook.buildIndex(src, out).then((res: TxtIndexResult | null) => {
      if (!res || !res.ok) {
        log(`txt index failed: ${res ? res.error : 'null'}`);
        return;
      }
      log(`txt index ready: ${res.chapters} chapters, encoding ${res.encoding}`);
    }).catch((e: Error): void => {
      log('txt index crashed', e);
    });
  }

  /**
   * 内置《棱镜阅读器使用指南》：唯一的随包示例书。首次启动时装进书架，之后不重复导入。
   * ID 固定，备份恢复后也在；uri 用 rawfile:// 标记「随包内置」，永远不算文件失效。
   */
  static async ensureGuideBook(ctx: common.UIAbilityContext, sink: ImportSink): Promise<void> {
    try {
      const existing = sink.findBook(AppConstants.GUIDE_BOOK_ID);
      if (existing) return;
      const zipPath = BookFiles.localPathFor(ctx, AppConstants.GUIDE_BOOK_ID, 'epub');
      if (!fs.accessSync(zipPath)) {
        const raw = ctx.resourceManager.getRawFileContentSync(AppConstants.GUIDE_BOOK_RAWFILE);
        BookFiles.ensureDir(BookFiles.booksDir(ctx));
        const file = fs.openSync(zipPath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        try {
          fs.writeSync(file.fd, raw.buffer);
        } finally {
          fs.closeSync(file.fd);
        }
      }
      let title = '棱镜阅读器使用指南';
      let author = '棱镜阅读器';
      let description = '';
      let coverPath = '';
      let subjects: string[] = [];
      const book = await EpubBook.open(zipPath, BookFiles.epubWorkDir(ctx, AppConstants.GUIDE_BOOK_ID));
      if (book) {
        title = (book.info.title && book.info.title !== '未命名') ? book.info.title : title;
        author = book.info.author || author;
        description = book.info.description || '';
        subjects = cleanSubjects(book.info.subjects);
        if (book.coverPath) {
          coverPath = await CoverStore.fromImageFile(ctx, AppConstants.GUIDE_BOOK_ID, book.coverPath);
        }
      }
      coverPath = await CoverStore.ensure(ctx, AppConstants.GUIDE_BOOK_ID, coverPath, title, author, 'EPUB');
      const record: BookRecord = {
        id: AppConstants.GUIDE_BOOK_ID,
        title: title,
        author: author,
        format: 'epub',
        uri: 'rawfile://guide',
        localPath: zipPath,
        fileHash: AppConstants.GUIDE_BOOK_ID,
        fileSize: 0,
        coverPath: coverPath,
        description: description,
        subjects: subjects,
        groupIds: [],
        progress: 0,
        locator: newLocator(),
        chapterTitle: '',
        totalReadMs: 0,
        lastReadAt: 0,
        addedAt: Date.now(),
        finished: false,
        fromFolder: false,
        missing: false
      };
      await sink.onBook(record);
    } catch (e) {
      log('ensure guide book failed', e);
    }
  }

  /** 从书架移除时，顺带清理这本书在沙盒里的副本 / 封面 / 缓存。 */
  static deleteBookFiles(ctx: common.Context, book: BookRecord): void {
    BookFiles.unlink(book.localPath);
    BookFiles.unlink(CoverStore.pathOf(ctx, book.id));
    BookFiles.removeTree(BookFiles.epubWorkDir(ctx, book.id));
    BookFiles.removeTree(BookFiles.cbzWorkDir(ctx, book.id));
    BookFiles.removeTree(BookFiles.mobiWorkDir(ctx, book.id));
    BookFiles.unlink(BookFiles.txtIndexPath(ctx, book.id));
    BookFiles.unlink(BookFiles.txtIndexPath(ctx, book.id) + '.utf8');
    BookFiles.unlink(BookFiles.cachePathFor(ctx, book.id, book.format));
  }
}
