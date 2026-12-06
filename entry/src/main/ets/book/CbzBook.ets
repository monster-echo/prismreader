import { fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { zlib } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Block, ImageBlock, SectionContent, TocEntry } from './Blocks';
import { BookInfo, SectionRef, TextBookSource } from './BookSource';
import { BuiltComic, buildComicSections } from './CbzLogic';
import { ImageSizer } from '../reader/Typesetter';

const TAG = 'PrismCbz';

/**
 * CBZ（ZIP 图片归档）漫画阅读源：解压到工作目录，按自然顺序组织成多页章节，
 * 并配合阅读页的全屏灯箱放大 / 双击缩放流畅看漫画。
 */
export class CbzBook implements TextBookSource, ImageSizer {
  info: BookInfo;
  sections: SectionRef[];
  toc: TocEntry[];
  weights: number[];
  coverPath: string;

  private rootDir: string;
  private comic: BuiltComic;
  private cache: Map<number, SectionContent> = new Map();
  private imageSizes: Map<string, number[]> = new Map();
  private emptyAnchors: Map<string, number> = new Map();

  private constructor(rootDir: string, comic: BuiltComic, title: string) {
    this.rootDir = rootDir;
    this.comic = comic;
    this.coverPath = comic.firstImage ? `${rootDir}/${comic.firstImage}` : '';
    this.info = {
      title: title || '漫画',
      author: '',
      description: `共 ${comic.toc.length} 节漫画图集`,
      subjects: ['漫画']
    };
    this.sections = [];
    this.weights = [];
    for (let i = 0; i < comic.sections.length; i++) {
      this.sections.push({ index: i, title: comic.sections[i].title });
      this.weights.push(Math.max(200, comic.sections[i].images.length * 400));
    }
    this.toc = comic.toc;
  }

  static async open(zipPath: string, workDir: string, fallbackTitle: string = '漫画'): Promise<CbzBook | null> {
    try {
      const okFlag = `${workDir}/.ok`;
      let extracted = false;
      try {
        extracted = fs.accessSync(okFlag);
      } catch (_e) {
        extracted = false;
      }
      if (!extracted) {
        CbzBook.removeDir(workDir);
        CbzBook.ensureDir(workDir);
        await zlib.decompressFile(zipPath, workDir);
        const f = fs.openSync(okFlag, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        fs.writeSync(f.fd, '1');
        fs.closeSync(f.fd);
      }
      const files: string[] = [];
      CbzBook.collectRelFiles(workDir, '', files);
      const comic = buildComicSections(files);
      if (comic.sections.length === 0) {
        hilog.warn(0x0001, TAG, 'cbz has no images: %{public}s', zipPath);
        return null;
      }
      return new CbzBook(workDir, comic, fallbackTitle);
    } catch (e) {
      hilog.warn(0x0001, TAG, 'open cbz failed: %{public}s', e instanceof Error ? e.message : JSON.stringify(e));
      return null;
    }
  }

  async loadSection(index: number): Promise<SectionContent> {
    const hit = this.cache.get(index);
    if (hit) return hit;
    if (index < 0 || index >= this.comic.sections.length) {
      return { index: index, title: '', blocks: [], textLength: 0 };
    }
    const sec = this.comic.sections[index];
    const blocks: Block[] = [];
    for (let i = 0; i < sec.images.length; i++) {
      const blk: ImageBlock = {
        kind: 'image',
        start: i,
        src: sec.images[i],
        width: 0,
        height: 0,
        alt: sec.images[i],
        anchor: ''
      };
      blocks.push(blk);
    }
    const content: SectionContent = {
      index: index,
      title: sec.title,
      blocks: blocks,
      textLength: sec.images.length
    };
    this.cache.set(index, content);
    return content;
  }

  anchorsOf(_index: number): Map<string, number> {
    return this.emptyAnchors;
  }

  imagePath(src: string): string {
    return `${this.rootDir}/${src}`;
  }

  async sizeOf(src: string): Promise<number[]> {
    const hit = this.imageSizes.get(src);
    if (hit) return hit;
    const size: number[] = [0, 0];
    try {
      const source = image.createImageSource(`${this.rootDir}/${src}`);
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

  private static collectRelFiles(base: string, rel: string, out: string[]): void {
    const dir = rel ? `${base}/${rel}` : base;
    let names: string[] = [];
    try {
      names = fs.listFileSync(dir);
    } catch (_e) {
      return;
    }
    for (let i = 0; i < names.length; i++) {
      const name = names[i];
      if (name === '.ok' || name.indexOf('.') === 0 || name === '__MACOSX') continue;
      const nextRel = rel ? `${rel}/${name}` : name;
      const full = `${base}/${nextRel}`;
      try {
        if (fs.statSync(full).isDirectory()) {
          CbzBook.collectRelFiles(base, nextRel, out);
        } else {
          out.push(nextRel);
        }
      } catch (_e) {
        // ignore
      }
    }
  }

  private static ensureDir(dir: string): void {
    try {
      if (!fs.accessSync(dir)) fs.mkdirSync(dir, true);
    } catch (_e) {
      // ignore
    }
  }

  static removeDir(dir: string): void {
    try {
      if (!fs.accessSync(dir)) return;
      const names = fs.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        const child = `${dir}/${names[i]}`;
        if (fs.statSync(child).isDirectory()) {
          CbzBook.removeDir(child);
          try { fs.rmdirSync(child); } catch (_e) {}
        } else {
          try { fs.unlinkSync(child); } catch (_e) {}
        }
      }
      try { fs.rmdirSync(dir); } catch (_e) {}
    } catch (_e) {
      // ignore
    }
  }
}
