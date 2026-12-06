import { fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Block, SectionContent, TocEntry, flattenBlocks } from './Blocks';
import { BookInfo, SectionRef, TextBookSource } from './BookSource';
import { htmlToBlocks, resolveAnchors } from './HtmlToBlocks';
import { ParsedMobi, parseMobi } from './MobiParser';
import { ImageSizer } from '../reader/Typesetter';

const TAG = 'PrismMobi';

export interface MobiOpenResult {
  book: MobiBook | null;
  error: string;
}

/**
 * 无 DRM 的 MOBI 电子书读取源：解析 PalmDB + PalmDOC LZ77 正文 + EXTH 元数据与内嵌图片，
 * 并通过现有 htmlToBlocks 管线排出与 EPUB 一致的高品质排版。
 */
export class MobiBook implements TextBookSource, ImageSizer {
  info: BookInfo;
  sections: SectionRef[];
  toc: TocEntry[];
  weights: number[];
  coverPath: string;

  private workDir: string;
  private parsed: ParsedMobi;
  private cache: Map<number, SectionContent> = new Map();
  private anchorsCache: Map<number, Map<string, number>> = new Map();
  private imageSizes: Map<string, number[]> = new Map();
  private emptyAnchors: Map<string, number> = new Map();

  private constructor(parsed: ParsedMobi, workDir: string, coverPath: string) {
    this.parsed = parsed;
    this.workDir = workDir;
    this.coverPath = coverPath;
    this.info = {
      title: parsed.title || '未命名',
      author: parsed.author || '',
      description: '',
      subjects: parsed.subjects
    };
    this.sections = [];
    this.toc = [];
    this.weights = [];
    for (let i = 0; i < parsed.chapters.length; i++) {
      const ch = parsed.chapters[i];
      this.sections.push({ index: i, title: ch.title });
      this.toc.push({
        title: ch.title,
        chapter: i,
        href: '',
        fragment: '',
        level: 0,
        children: []
      });
      this.weights.push(Math.max(120, ch.html.length));
    }
  }

  static open(filePath: string, workDir: string, fallbackTitle: string = '未命名'): MobiOpenResult {
    try {
      const fd = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
      let bytes: Uint8Array;
      try {
        const size = fs.statSync(fd.fd).size;
        if (size <= 0 || size > 120 * 1024 * 1024) {
          return { book: null, error: 'MOBI 文件大小异常' };
        }
        const buf = new ArrayBuffer(size);
        const len = fs.readSync(fd.fd, buf);
        bytes = new Uint8Array(buf, 0, Math.max(0, len));
      } finally {
        fs.closeSync(fd.fd);
      }
      const utf8Dec = util.TextDecoder.create('utf-8');
      const winDec = util.TextDecoder.create('windows-1252');
      const parsed = parseMobi(bytes, fallbackTitle, (b: Uint8Array, enc: string): string => {
        return enc === 'utf-8' ? utf8Dec.decode(b) : winDec.decode(b);
      });
      if (!parsed.ok) {
        return { book: null, error: parsed.error || 'MOBI 解析失败' };
      }

      // 将内嵌图片落盘供排版与灯箱使用
      let coverPath = '';
      if (parsed.images.length > 0) {
        MobiBook.ensureDir(workDir);
        for (let i = 0; i < parsed.images.length; i++) {
          const imgRec = parsed.images[i];
          const fname = `img_${imgRec.index}.${imgRec.ext}`;
          const outPath = `${workDir}/${fname}`;
          try {
            if (!fs.accessSync(outPath)) {
              const outFd = fs.openSync(outPath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
              try {
                const copyBuf = new Uint8Array(imgRec.data).buffer;
                fs.writeSync(outFd.fd, copyBuf);
              } finally {
                fs.closeSync(outFd.fd);
              }
            }
            if (imgRec.index === parsed.coverImageIndex || (!coverPath && i === 0)) {
              coverPath = outPath;
            }
          } catch (_e) {
            // ignore
          }
          // 释放原始二进制引用，节省内存
          imgRec.data = new Uint8Array(0);
        }
      }

      return { book: new MobiBook(parsed, workDir, coverPath), error: '' };
    } catch (e) {
      const msg = e instanceof Error ? e.message : JSON.stringify(e);
      hilog.warn(0x0001, TAG, 'open mobi failed: %{public}s', msg);
      return { book: null, error: 'MOBI 打开失败' };
    }
  }

  async loadSection(index: number): Promise<SectionContent> {
    const hit = this.cache.get(index);
    if (hit) return hit;
    if (index < 0 || index >= this.parsed.chapters.length) {
      return { index: index, title: '', blocks: [], textLength: 0 };
    }
    const ch = this.parsed.chapters[index];
    const conv = htmlToBlocks(ch.html, '');
    const blocks: Block[] = conv.blocks;
    const flat = flattenBlocks(blocks);
    const resolved = resolveAnchors(conv);
    const anchors: Map<string, number> = new Map();
    const keys = Object.keys(resolved);
    for (let i = 0; i < keys.length; i++) {
      anchors.set(keys[i], resolved[keys[i]]);
    }
    this.anchorsCache.set(index, anchors);
    const section: SectionContent = {
      index: index,
      title: ch.title,
      blocks: blocks,
      textLength: flat.length
    };
    this.cache.set(index, section);
    return section;
  }

  anchorsOf(index: number): Map<string, number> {
    return this.anchorsCache.get(index) || this.emptyAnchors;
  }

  imagePath(src: string): string {
    return `${this.workDir}/${src}`;
  }

  async sizeOf(src: string): Promise<number[]> {
    const hit = this.imageSizes.get(src);
    if (hit) return hit;
    const size: number[] = [0, 0];
    try {
      const source = image.createImageSource(`${this.workDir}/${src}`);
      const info = await source.getImageInfo();
      size[0] = info.size.width;
      size[1] = info.size.height;
      source.release().catch((): void => {});
    } catch (_e) {
      size[0] = 0;
      size[1] = 0;
    }
    this.imageSizes.set(src, size);
    return size;
  }

  private static ensureDir(dir: string): void {
    try {
      if (!fs.accessSync(dir)) fs.mkdirSync(dir, true);
    } catch (_e) {
      // ignore
    }
  }
}
