import { fileIo as fs } from '@kit.CoreFileKit';
import { zlib } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Block, SectionContent, TextBlock, TocEntry, flattenBlocks } from './Blocks';
import { BookInfo, ResolvedLink, SectionRef, TextBookSource } from './BookSource';
import { htmlToBlocks, resolveAnchors } from './HtmlToBlocks';
import { ImageSizer } from '../reader/Typesetter';
import {
  EpubPackage,
  SpineItem,
  flattenToc,
  isReadableSpineItem,
  matchTocToSpine,
  parseContainerXml,
  parseLinkHref,
  parseNcxToc,
  parseNavToc,
  parseOpf,
  relativizePackage
} from './EpubParser';

const TAG = 'PrismEpub';

/**
 * EPUB 书籍：解压到沙盒缓存目录，按 spine 顺序读 XHTML 章节。
 * 章节序号 = spine 下标，这样目录 / 阅读位置 / 备份里的 chapter 都稳定。
 */
export class EpubBook implements TextBookSource, ImageSizer {
  info: BookInfo = { title: '', author: '', description: '', subjects: [] };
  sections: SectionRef[] = [];
  toc: TocEntry[] = [];
  weights: number[] = [];
  /** 封面在解压目录里的沙盒路径；没有封面为空串 */
  coverPath: string = '';
  private rootDir: string = '';
  private spine: SpineItem[] = [];
  private anchorsCache: Map<number, Map<string, number>> = new Map();
  private imageSizes: Map<string, number[]> = new Map();
  private pkg: EpubPackage | null = null;

  static async open(zipPath: string, workDir: string): Promise<EpubBook | null> {
    const marker = `${workDir}/META-INF/container.xml`;
    if (!EpubBook.exists(marker)) {
      EpubBook.ensureDir(workDir);
      try {
        await zlib.decompressFile(zipPath, workDir);
      } catch (e) {
        hilog.warn(0x0001, TAG, 'decompress failed, retry once: %{public}s', JSON.stringify(e));
        EpubBook.removeDir(workDir);
        EpubBook.ensureDir(workDir);
        await zlib.decompressFile(zipPath, workDir);
      }
    }
    if (!EpubBook.exists(marker)) return null;
    const container = await fs.readText(marker);
    const opfPath = parseContainerXml(container);
    if (!opfPath) return null;
    const pkg = parseOpf(await fs.readText(`${workDir}/${opfPath}`));
    if (!pkg) return null;
    relativizePackage(pkg, opfPath);
    const book = new EpubBook(workDir, pkg);
    await book.init();
    return book;
  }

  constructor(rootDir: string, pkg: EpubPackage) {
    this.rootDir = rootDir;
    this.pkg = pkg;
  }

  private async init(): Promise<void> {
    const pkg = this.pkg as EpubPackage;
    this.info = {
      title: pkg.metadata.title,
      author: pkg.metadata.author,
      description: pkg.metadata.description,
      subjects: pkg.metadata.subjects
    };
    this.spine = pkg.spine;
    this.coverPath = pkg.cover ? `${this.rootDir}/${pkg.cover}` : '';
    let toc: TocEntry[] = [];
    try {
      if (pkg.navHref) {
        const dir = EpubBook.dirOf(pkg.navHref);
        toc = parseNavToc(await fs.readText(`${this.rootDir}/${pkg.navHref}`), dir);
      }
      if (toc.length === 0 && pkg.ncxHref) {
        toc = parseNcxToc(await fs.readText(`${this.rootDir}/${pkg.ncxHref}`), EpubBook.dirOf(pkg.ncxHref));
      }
    } catch (e) {
      hilog.warn(0x0001, TAG, 'toc parse failed: %{public}s', JSON.stringify(e));
      toc = [];
    }
    matchTocToSpine(toc, pkg);
    this.toc = flattenToc(toc);
    for (let i = 0; i < this.spine.length; i++) {
      let title = '';
      for (let k = 0; k < this.toc.length; k++) {
        const e = this.toc[k];
        if (e.chapter === i && !e.fragment) {
          title = e.title;
          break;
        }
      }
      this.sections.push({ index: i, title: title || `第 ${i + 1} 节` });
    }
    if (this.toc.length === 0) {
      // 没有目录文件：每章一条占位，标题在首次加载时回填
      for (let i = 0; i < this.spine.length; i++) {
        this.toc.push({ title: this.sections[i].title, chapter: i, href: '', fragment: '', level: 0, children: [] });
      }
    }
    for (let i = 0; i < this.spine.length; i++) {
      let bytes = 0;
      try {
        bytes = (await fs.stat(`${this.rootDir}/${this.spine[i].href}`)).size;
      } catch (_e) {
        bytes = 0;
      }
      this.weights.push(Math.max(200, bytes));
    }
  }

  /** 读取章节首部，抓 <h1>/<h2>/<title> 作为章名（目录缺失时的兜底）。 */
  private peekTitle(href: string): string {
    try {
      const file = fs.openSync(`${this.rootDir}/${href}`, fs.OpenMode.READ_ONLY);
      let text = '';
      try {
        const buffer = new ArrayBuffer(4096);
        const n = fs.readSync(file.fd, buffer);
        text = util.TextDecoder.create('utf-8').decode(new Uint8Array(buffer, 0, n));
      } finally {
        fs.closeSync(file.fd);
      }
      const h = /<h[12][^>]*>([\s\S]{1,120}?)<\/h[12]>/i.exec(text);
      if (h && h.length > 1) return EpubBook.stripTags(h[1]);
      const t = /<title[^>]*>([^<]{1,100})<\/title>/i.exec(text);
      if (t && t.length > 1) return t[1].trim();
    } catch (_e) {
      return '';
    }
    return '';
  }

  private static stripTags(s: string): string {
    return s.replace(/<[^>]+>/g, '').replace(/\s+/g, ' ').trim();
  }

  /** 后台回填缺失的章节标题（目录不存在或不完整时）。 */
  async resolveTitles(): Promise<void> {
    for (let i = 0; i < this.spine.length; i++) {
      const sec = this.sections[i];
      if (sec && sec.title.indexOf('第 ') === 0 && isReadableSpineItem(this.spine[i])) {
        const t = this.peekTitle(this.spine[i].href);
        if (t) {
          sec.title = t;
          for (let k = 0; k < this.toc.length; k++) {
            if (this.toc[k].chapter === i && this.toc[k].title.indexOf('第 ') === 0) this.toc[k].title = t;
          }
        }
      }
    }
  }

  /** XHTML 声明了非 UTF-8 编码时按声明解码（老 EPUB 2 常见 gb2312 / windows-1252）。 */
  private async readMarkup(path: string): Promise<string> {
    const file = await fs.open(path, fs.OpenMode.READ_ONLY);
    try {
      const size = (await fs.stat(file.fd)).size;
      const buffer = new ArrayBuffer(Math.max(1, size));
      const len = await fs.read(file.fd, buffer);
      const bytes = new Uint8Array(buffer, 0, len);
      let head = '';
      const headLen = Math.min(len, 512);
      for (let i = 0; i < headLen; i++) {
        head += String.fromCharCode(bytes[i]);
      }
      let encoding = 'utf-8';
      const m = /encoding\s*=\s*["']([A-Za-z0-9_\-]+)["']/i.exec(head);
      if (m && m.length > 1) {
        const declared = m[1].toLowerCase();
        if (declared !== 'utf-8' && declared !== 'utf8' && declared !== 'us-ascii' && declared !== 'ascii') {
          encoding = declared;
        }
      }
      try {
        return util.TextDecoder.create(encoding).decode(bytes);
      } catch (_e) {
        return util.TextDecoder.create('utf-8').decode(bytes);
      }
    } finally {
      fs.closeSync(file.fd);
    }
  }

  async loadSection(index: number): Promise<SectionContent> {
    const item = this.spine[index];
    const ref = this.sections[index];
    if (!item || !ref) {
      const empty: SectionContent = { index: index, title: '', blocks: [], textLength: 0 };
      return empty;
    }
    let blocks: Block[] = [];
    let anchors: Map<string, number> = new Map<string, number>();
    if (isReadableSpineItem(item)) {
      try {
        const html = await this.readMarkup(`${this.rootDir}/${item.href}`);
        const r = htmlToBlocks(html, EpubBook.dirOf(item.href));
        const flat = flattenBlocks(r.blocks);
        const resolved = resolveAnchors(r);
        anchors = new Map<string, number>();
        const keys = Object.keys(resolved);
        for (let i = 0; i < keys.length; i++) {
          anchors.set(keys[i], resolved[keys[i]]);
        }
        blocks = r.blocks;
        this.anchorsCache.set(index, anchors);
        if (flat.length === 0) {
          blocks = [];
        }
      } catch (e) {
        hilog.warn(0x0001, TAG, 'load chapter %{public}d failed: %{public}s', index, JSON.stringify(e));
      }
    }
    // 章名：目录给的名字优先；否则取正文第一个标题 / 文件头
    let titledByToc = false;
    for (let k = 0; k < this.toc.length; k++) {
      if (this.toc[k].chapter === index && !this.toc[k].fragment) {
        titledByToc = true;
        break;
      }
    }
    if (!titledByToc) {
      let title = '';
      for (let k = 0; k < blocks.length && k < 3; k++) {
        const b = blocks[k];
        if (b.kind === 'text') {
          const tb = b as TextBlock;
          if (tb.style.role === 'title' || tb.style.role === 'h1' || tb.style.role === 'h2') {
            title = tb.text.replace(/\s+/g, ' ').trim();
            break;
          }
        }
      }
      if (!title) title = this.peekTitle(item.href);
      if (title) {
        ref.title = title;
        for (let k = 0; k < this.toc.length; k++) {
          if (this.toc[k].chapter === index && this.toc[k].title.indexOf('第 ') === 0) this.toc[k].title = title;
        }
      }
    }
    let length = 0;
    for (let i = 0; i < blocks.length; i++) {
      if (blocks[i].kind === 'text') length += (blocks[i] as TextBlock).text.length + 1;
    }
    const section: SectionContent = { index: index, title: ref.title, blocks: blocks, textLength: length };
    return section;
  }

  anchorsOf(index: number): Map<string, number> {
    const cached = this.anchorsCache.get(index);
    return cached ? cached : new Map<string, number>();
  }

  /** 排版引擎问图片尺寸时走这里：解一次头，缓存。 */
  async sizeOf(src: string): Promise<number[]> {
    const hit = this.imageSizes.get(src);
    if (hit) return hit;
    const size: number[] = [0, 0];
    try {
      const source = image.createImageSource(`${this.rootDir}/${src}`);
      const info = await source.getImageInfo();
      size[0] = info.size.width;
      size[1] = info.size.height;
    } catch (_e) {
      size[0] = 0;
      size[1] = 0;
    }
    this.imageSizes.set(src, size);
    return size;
  }

  imagePath(src: string): string {
    return `${this.rootDir}/${src}`;
  }

  resolveLink(fromChapter: number, href: string): ResolvedLink | null {
    const baseItem = this.spine[fromChapter];
    const baseDir = baseItem ? EpubBook.dirOf(baseItem.href) : '';
    const parsed = parseLinkHref(baseDir, href);
    if (parsed.external) {
      return { chapter: -1, fragment: '', externalUrl: parsed.url };
    }
    if (!parsed.path) {
      return parsed.fragment ? { chapter: fromChapter, fragment: parsed.fragment, externalUrl: '' } : null;
    }
    for (let i = 0; i < this.spine.length; i++) {
      if (this.spine[i].href === parsed.path) {
        return { chapter: i, fragment: parsed.fragment, externalUrl: '' };
      }
    }
    const lower = parsed.path.toLowerCase();
    for (let i = 0; i < this.spine.length; i++) {
      if (this.spine[i].href.toLowerCase() === lower) {
        return { chapter: i, fragment: parsed.fragment, externalUrl: '' };
      }
    }
    return null;
  }

  private static dirOf(href: string): string {
    const slash = href.lastIndexOf('/');
    return slash >= 0 ? href.substring(0, slash) : '';
  }

  private static exists(path: string): boolean {
    try {
      return fs.accessSync(path);
    } catch (_e) {
      return false;
    }
  }

  private static ensureDir(dir: string): void {
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      hilog.warn(0x0001, TAG, 'mkdir failed: %{public}s', JSON.stringify(e));
    }
  }

  /** 清掉解压目录里的全部内容（保留目录本身）。 */
  static removeDir(dir: string): void {
    try {
      if (!fs.accessSync(dir)) return;
      const names = fs.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        const child = `${dir}/${names[i]}`;
        const st = fs.statSync(child);
        if (st.isDirectory()) {
          EpubBook.removeDir(child);
          try {
            fs.rmdirSync(child);
          } catch (_e) {
            // ignore
          }
        } else {
          try {
            fs.unlinkSync(child);
          } catch (_e) {
            // ignore
          }
        }
      }
    } catch (e) {
      hilog.warn(0x0001, TAG, 'removeDir failed: %{public}s', JSON.stringify(e));
    }
  }
}
