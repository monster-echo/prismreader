import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BookFormat, BookRecord } from '../book/Model';
import { TextBookSource } from '../book/BookSource';
import { CbzBook } from '../book/CbzBook';
import { EpubBook } from '../book/EpubBook';
import { MarkdownBook } from '../book/MarkdownBook';
import { MobiBook } from '../book/MobiBook';
import { PdfBook } from '../book/PdfBook';
import { TxtBook, TxtIndexResult } from '../book/TxtBook';
import { BookFiles } from './BookImporter';

const TAG = 'PrismLoader';

export interface OpenedBook {
  /** 'text' = EPUB / TXT（走排版引擎）；'pdf' = 走 PDF 翻页器 */
  kind: string;
  text: TextBookSource | null;
  pdf: PdfBook | null;
  /** 为空表示打开成功 */
  error: string;
  needPassword: boolean;
}

function errText(e: Object): string {
  return e instanceof Error ? e.message : JSON.stringify(e);
}

function exists(path: string): boolean {
  if (!path) return false;
  try {
    return fs.accessSync(path);
  } catch (_e) {
    return false;
  }
}

/**
 * 把书架上的一条记录变成可读的书：找到文件、解压 / 建索引、交给对应的加载器。
 * 文件夹书原地读取（TXT 直接读 URI；EPUB / PDF 的解析需要沙盒路径，会在 cacheDir 放一份副本）。
 */
export class BookLoader {
  /**
   * 打开一本书。onReindexed：TXT 的正式章节索引在后台建好后回调（阅读器据此重新吸附位置）。
   */
  static async open(ctx: common.Context, book: BookRecord, password: string,
    onReindexed: ((src: TextBookSource) => void) | null): Promise<OpenedBook> {
    const result: OpenedBook = { kind: 'text', text: null, pdf: null, error: '', needPassword: false };
    try {
      if (book.format === 'epub') {
        const zipPath = await BookLoader.resolveSource(ctx, book, 'epub');
        if (!zipPath) {
          result.error = '书籍文件已不可用，请重新导入或在书库里重新授权文件夹';
          return result;
        }
        const workDir = BookFiles.epubWorkDir(ctx, book.id);
        let epub = await EpubBook.open(zipPath, workDir);
        if (!epub) {
          // 解压目录可能是坏缓存：清掉重来一次
          BookFiles.removeTree(workDir);
          epub = await EpubBook.open(zipPath, workDir);
        }
        if (!epub) {
          result.error = '这本书的 EPUB 结构无法解析';
          return result;
        }
        result.text = epub;
        return result;
      }
      if (book.format === 'txt') {
        const dataPath = await BookLoader.resolveTxtSource(ctx, book);
        if (!dataPath) {
          result.error = '书籍文件已不可用，请重新导入或在书库里重新授权文件夹';
          return result;
        }
        const indexPath = BookFiles.txtIndexPath(ctx, book.id);
        let bookSource: TxtBook | null = null;
        if (exists(indexPath)) {
          try {
            bookSource = TxtBook.open(dataPath, fs.readTextSync(indexPath), book.title, book.author);
          } catch (e) {
            hilog.warn(0x0001, TAG, 'bad txt index: %{public}s', errText(e));
            bookSource = null;
          }
        }
        if (!bookSource) {
          // 还没有正式索引：先用临时切块秒开，正式索引在后台建好后换掉
          bookSource = TxtBook.openProvisional(dataPath, book.title, book.author);
          if (!bookSource) {
            bookSource = TxtBook.openWhole(dataPath, book.title, book.author);
          }
          const source = dataPath;
          BookFiles.ensureDir(indexPath.substring(0, indexPath.lastIndexOf('/')));
          TxtBook.buildIndex(source, indexPath).then((res: TxtIndexResult | null): void => {
            if (!res || !res.ok || !onReindexed) return;
            try {
              const indexed = TxtBook.open(res.path, fs.readTextSync(indexPath), book.title, book.author);
              if (indexed) onReindexed(indexed);
            } catch (e) {
              hilog.warn(0x0001, TAG, 'reopen indexed txt failed: %{public}s', errText(e));
            }
          }).catch((e: Error): void => {
            hilog.warn(0x0001, TAG, 'txt index crashed: %{public}s', e.message);
          });
        }
        result.text = bookSource;
        return result;
      }
      if (book.format === 'md') {
        const mdPath = await BookLoader.resolveSource(ctx, book, 'md');
        if (!mdPath) {
          result.error = 'Markdown 文件已不可用，请重新导入';
          return result;
        }
        const mdBook = MarkdownBook.open(mdPath, book.title);
        if (!mdBook) {
          result.error = '无法解析这本 Markdown 文档';
          return result;
        }
        result.text = mdBook;
        return result;
      }
      if (book.format === 'cbz') {
        const cbzPath = await BookLoader.resolveSource(ctx, book, 'cbz');
        if (!cbzPath) {
          result.error = '漫画文件已不可用，请重新导入';
          return result;
        }
        const cbzBook = await CbzBook.open(cbzPath, BookFiles.cbzWorkDir(ctx, book.id), book.title);
        if (!cbzBook) {
          result.error = '无法打开这本 CBZ 漫画包（未找到图片）';
          return result;
        }
        result.text = cbzBook;
        return result;
      }
      if (book.format === 'mobi') {
        const mobiPath = await BookLoader.resolveSource(ctx, book, 'mobi');
        if (!mobiPath) {
          result.error = 'MOBI 文件已不可用，请重新导入';
          return result;
        }
        const openedMobi = MobiBook.open(mobiPath, BookFiles.mobiWorkDir(ctx, book.id), book.title);
        if (!openedMobi.book) {
          result.error = openedMobi.error || '无法打开这本 MOBI 电子书';
          return result;
        }
        result.text = openedMobi.book;
        return result;
      }
      const pdfPath = await BookLoader.resolveSource(ctx, book, 'pdf');
      if (!pdfPath) {
        result.error = '书籍文件已不可用，请重新导入或在书库里重新授权文件夹';
        return result;
      }
      const opened = PdfBook.open(pdfPath, password);
      if (!opened.book) {
        result.needPassword = opened.needPassword;
        result.error = opened.needPassword ? '这本 PDF 需要打开密码' : '无法打开这本 PDF';
        return result;
      }
      result.kind = 'pdf';
      result.pdf = opened.book;
      return result;
    } catch (e) {
      result.error = `打开失败：${errText(e)}`;
      hilog.warn(0x0001, TAG, 'open failed: %{public}s', result.error);
      return result;
    }
  }

  /** 可读的源文件：沙盒副本 → 文件夹书的缓存副本（从 URI 现复制）。拿不到返回空串。 */
  static async resolveSource(ctx: common.Context, book: BookRecord, format: BookFormat): Promise<string> {
    if (exists(book.localPath)) return book.localPath;
    if (!book.uri) return '';
    const cached = BookFiles.cachePathFor(ctx, book.id, format);
    try {
      if (!exists(cached)) {
        BookFiles.ensureDir(cached.substring(0, cached.lastIndexOf('/')));
        await BookFiles.copy(book.uri, cached);
      }
      return cached;
    } catch (e) {
      hilog.warn(0x0001, TAG, 'copy source failed: %{public}s', errText(e));
      return '';
    }
  }

  /** TXT 的源文件：沙盒副本 / UTF-16 转存件 / 直接读 URI（不复制，不占额外空间）。 */
  static async resolveTxtSource(ctx: common.Context, book: BookRecord): Promise<string> {
    if (exists(book.localPath)) return book.localPath;
    const converted = `${BookFiles.txtIndexPath(ctx, book.id)}.utf8`;
    if (exists(converted)) return converted;
    if (!book.uri) return '';
    try {
      await fs.open(book.uri, fs.OpenMode.READ_ONLY).then((file: fs.File): void => {
        fs.closeSync(file.fd);
      });
      return book.uri;
    } catch (e) {
      hilog.warn(0x0001, TAG, 'txt uri not reachable: %{public}s', errText(e));
      return '';
    }
  }
}
