import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { taskpool } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Block, SectionContent, TocEntry, defaultStyle, flattenBlocks } from './Blocks';
import { BookInfo, SectionRef, TextBookSource } from './BookSource';
import { cleanLines, detectHardWrapped, isChapterTitle, joinHardWrapped } from './TxtDetector';
import { CHUNK_BYTES, MAX_CHAPTER_BYTES, SAMPLE_LINES, decodeWholeFile, detectEncoding, isUtf16, trimCr } from './TxtCodec';

const TAG = 'PrismTxt';

export interface TxtChapter {
  title: string;
  /** [start, end) 字节范围 */
  start: number;
  end: number;
  /** 是否为超长章拆出来的续章 */
  cont: boolean;
}

export interface TxtIndex {
  encoding: string;
  hardWrapped: boolean;
  /** 首个章节标题之前的内容（简介 / 作者的话）的字节范围 [0, preambleEnd)；为 0 表示没有 */
  preambleEnd: number;
  chapters: TxtChapter[];
  /** 实际建索引的文件大小 */
  size: number;
}

export interface TxtIndexResult {
  ok: boolean;
  error: string;
  encoding: string;
  chapters: number;
  /** 编码转换后的实际文件（UTF-16 会另存一份 UTF-8）；没有转换时等于输入路径 */
  path: string;
}

/**
 * 在 taskpool 线程里流式扫描整本书，建立章节字节偏移索引。
 * 绝不把整本书读进内存：每次只持有 1MB 缓冲 + 一行的残余。
 *
 * @Concurrent 函数只能使用 import 进来的符号与自己的局部变量，所以常量 / 工具函数都在 TxtCodec / TxtDetector 里。
 */
/** 纯文本里偶尔夹带 Gutenberg 导出的 <poem> / <br> 标签，按文本处理，不把标签画给读者。 */
function stripSimpleTags(line: string): string {
  return line
    .replace(/<\/?poem\s*>/gi, '')
    .replace(/<br\s*\/?>/gi, '')
    .replace(/<\/?p\s*>/gi, '');
}

@Concurrent
function buildTxtIndexTask(path: string, outPath: string): Promise<TxtIndexResult> {
  return new Promise<TxtIndexResult>((resolve: (value: TxtIndexResult) => void) => {
    const result: TxtIndexResult = { ok: false, error: '', encoding: 'utf-8', chapters: 0, path: path };
    // 标题可能以这些字开头；其余行不需要整行解码，扫描 50MB 的书才够快
    const TITLE_HEADS = '第卷序楔引前后尾终番附正全未本一二三四五六七八九十0123456789０-９【(（CcPpEeFfIiAa';
    try {
      const probe = fs.openSync(path, fs.OpenMode.READ_ONLY);
      const fileSize = fs.statSync(probe.fd).size;
      const headBuffer = new ArrayBuffer(Math.min(65536, Math.max(1, fileSize)));
      const headLen = fs.readSync(probe.fd, headBuffer);
      fs.closeSync(probe.fd);
      result.encoding = detectEncoding(new Uint8Array(headBuffer, 0, headLen));
      let srcPath = path;
      if (isUtf16(result.encoding)) {
        // UTF-16 的换行是两个字节，按字节找 0x0A 不安全：整体转成 UTF-8 另存再扫
        const text = decodeWholeFile(path, result.encoding);
        const out = fs.openSync(outPath + '.utf8', fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        fs.writeSync(out.fd, text);
        fs.closeSync(out.fd);
        srcPath = outPath + '.utf8';
        result.encoding = 'utf-8';
      }
      const decoder = util.TextDecoder.create(result.encoding);
      const size = fs.statSync(srcPath).size;
      const chapters: TxtChapter[] = [];
      const sample: string[] = [];
      let currentStart = -1;
      let currentTitle = '';
      let hardWrapped = false;
      let sampled = false;

      const startChapter = (title: string, offset: number, cont: boolean): void => {
        if (chapters.length > 0) {
          chapters[chapters.length - 1].end = offset;
        }
        const ch: TxtChapter = { title: title, start: offset, end: size, cont: cont };
        chapters.push(ch);
        currentStart = offset;
        currentTitle = cont ? title.substring(0, title.length - 3) : title;
      };

      const processLine = (bytes: Uint8Array, offset: number): void => {
        const end = trimCr(bytes, bytes.length);
        if (end <= 0) return;
        // 取样：只对前 N 行做整行解码，用来判断是否硬换行
        if (!sampled) {
          const full = decoder.decode(bytes.subarray(0, end));
          if (full.trim()) {
            sample.push(full);
            if (sample.length >= SAMPLE_LINES) {
              hardWrapped = detectHardWrapped(sample);
              sampled = true;
            }
          }
        }
        if (currentStart >= 0 && offset - currentStart > MAX_CHAPTER_BYTES) {
          startChapter(currentTitle + '（续）', offset, true);
          return;
        }
        // 快速排除：只解码行首少量字节，看第一个字是否可能开启标题
        let lead = 0;
        while (lead + 1 < end && (bytes[lead] === 0x20 || bytes[lead] === 0x09 || bytes[lead] === 0x0D)) {
          lead++;
        }
        const headText = decoder.decode(bytes.subarray(lead, Math.min(end, lead + 16)));
        const first = headText.length > 0 ? headText.charAt(0) : '';
        if (first !== '\u3000' && first !== '\u00A0' && TITLE_HEADS.indexOf(first) < 0) return;
        const line = decoder.decode(bytes.subarray(lead, end));
        if (!isChapterTitle(line)) return;
        startChapter(line.trim(), offset, false);
      };

      const file = fs.openSync(srcPath, fs.OpenMode.READ_ONLY);
      try {
        let carry = new Uint8Array(0);
        let filePos = 0;
        while (true) {
          const ab = new ArrayBuffer(CHUNK_BYTES);
          const n = fs.readSync(file.fd, ab);
          if (n <= 0) break;
          let buf: Uint8Array;
          if (carry.length > 0) {
            const joined = new Uint8Array(carry.length + n);
            joined.set(carry, 0);
            joined.set(new Uint8Array(ab, 0, n), carry.length);
            buf = joined;
            filePos -= carry.length;
          } else {
            buf = new Uint8Array(ab, 0, n);
          }
          let lineStart = 0;
          for (let i = 0; i < buf.length; i++) {
            if (buf[i] === 0x0A) {
              processLine(buf.subarray(lineStart, i), filePos + lineStart);
              lineStart = i + 1;
            }
          }
          carry = buf.slice(lineStart, buf.length);
          filePos += buf.length;
          if (carry.length > 16 * 1024 * 1024) {
            // 没有换行的超长行：强行在此断开
            processLine(carry, filePos - carry.length);
            carry = new Uint8Array(0);
          }
        }
        if (carry.length > 0) {
          processLine(carry, filePos - carry.length);
        }
      } finally {
        fs.closeSync(file.fd);
      }
      if (chapters.length > 0) {
        chapters[chapters.length - 1].end = size;
      }
      if (!sampled) {
        hardWrapped = sample.length >= 20 ? detectHardWrapped(sample) : false;
      }
      const index: TxtIndex = {
        encoding: result.encoding,
        hardWrapped: hardWrapped,
        preambleEnd: chapters.length > 0 ? chapters[0].start : 0,
        chapters: chapters,
        size: size
      };
      const out = fs.openSync(outPath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      fs.writeSync(out.fd, JSON.stringify(index));
      fs.closeSync(out.fd);
      result.ok = true;
      result.chapters = chapters.length;
      result.path = srcPath;
      resolve(result);
    } catch (e) {
      result.error = e instanceof Error ? e.message : JSON.stringify(e);
      resolve(result);
    }
  });
}

/**
 * TXT 书籍：按字节偏移随机读取章节，整本书永远不进内存。
 * 索引（章节标题 + 字节范围 + 编码）建好后在 cacheDir/txt/<id>.json。
 */
export class TxtBook implements TextBookSource {
  info: BookInfo = { title: '', author: '', description: '', subjects: [] };
  sections: SectionRef[] = [];
  toc: TocEntry[] = [];
  weights: number[] = [];
  index: TxtIndex | null = null;
  /** 实际读取的文件（可能不同于原文件：UTF-16 转存 / 文件夹书的缓存副本） */
  dataPath: string = '';
  private decoder: util.TextDecoder | null = null;

  /** 打开已建好索引的书；索引损坏或还没建好时返回 null。 */
  static open(dataPath: string, indexJson: string, title: string, author: string): TxtBook | null {
    let index: TxtIndex | null = null;
    try {
      index = JSON.parse(indexJson) as TxtIndex;
    } catch (_e) {
      index = null;
    }
    if (!index || !index.chapters || !index.encoding) return null;
    const book = new TxtBook();
    book.dataPath = dataPath;
    book.index = index;
    book.info = { title: title, author: author, description: '', subjects: [] };
    book.rebuildSections();
    return book;
  }

  /** 索引还没建好时先用「整本书一章」打开，建好后再替换。 */
  static openWhole(dataPath: string, title: string, author: string): TxtBook {
    let size = 1;
    try {
      size = fs.statSync(dataPath).size;
    } catch (_e) {
      size = 1;
    }
    const book = new TxtBook();
    book.dataPath = dataPath;
    const chapter: TxtChapter = { title: title, start: 0, end: size, cont: false };
    book.index = { encoding: 'utf-8', hardWrapped: false, preambleEnd: 0, chapters: [chapter], size: size };
    book.info = { title: title, author: author, description: '', subjects: [] };
    book.rebuildSections();
    return book;
  }

  /**
   * 索引还没建好时先用「按 200KB 在换行处切块」的临时索引打开，秒开大文件；
   * 正式索引建好后由调用方换成 open(...) 的结果。UTF-16 文件必须整体转码，返回 null 让调用方等正式索引。
   */
  static openProvisional(dataPath: string, title: string, author: string): TxtBook | null {
    try {
      const file = fs.openSync(dataPath, fs.OpenMode.READ_ONLY);
      try {
        const size = fs.statSync(file.fd).size;
        const head = new ArrayBuffer(Math.min(65536, Math.max(1, size)));
        const headLen = fs.readSync(file.fd, head);
        const encoding = detectEncoding(new Uint8Array(head, 0, headLen));
        if (isUtf16(encoding)) return null;
        const chapters: TxtChapter[] = [];
        const first: TxtChapter = { title: title || '正文', start: 0, end: size, cont: false };
        chapters.push(first);
        let off = MAX_CHAPTER_BYTES;
        let guard = 0;
        while (off < size && guard < 20000) {
          // 从边界往后找第一个换行，块与块之间在行边界切开
          const probe = new ArrayBuffer(65536);
          const n = fs.readSync(file.fd, probe, { offset: off });
          const u8 = new Uint8Array(probe, 0, n);
          let nl = -1;
          for (let i = 0; i < n; i++) {
            if (u8[i] === 0x0A) {
              nl = i;
              break;
            }
          }
          const at = nl >= 0 ? off + nl + 1 : off;
          if (at >= size) break;
          chapters[chapters.length - 1].end = at;
          chapters.push({ title: `第 ${chapters.length + 1} 节`, start: at, end: size, cont: false });
          off = at + MAX_CHAPTER_BYTES;
          guard++;
        }
        const book = new TxtBook();
        book.dataPath = dataPath;
        book.index = { encoding: encoding, hardWrapped: false, preambleEnd: 0, chapters: chapters, size: size };
        book.info = { title: title, author: author, description: '', subjects: [] };
        book.rebuildSections();
        return book;
      } finally {
        fs.closeSync(file.fd);
      }
    } catch (e) {
      hilog.warn(0x0001, TAG, 'openProvisional failed: %{public}s', e instanceof Error ? e.message : JSON.stringify(e));
      return null;
    }
  }

  /** 后台建立索引（taskpool）。失败返回 null，调用方保持单章。 */
  static async buildIndex(dataPath: string, outPath: string): Promise<TxtIndexResult | null> {
    try {
      const res = await taskpool.execute(buildTxtIndexTask, dataPath, outPath) as TxtIndexResult;
      return res;
    } catch (e) {
      hilog.warn(0x0001, TAG, 'buildIndex failed: %{public}s', e instanceof Error ? e.message : JSON.stringify(e));
      return null;
    }
  }

  rebuildSections(): void {
    const index = this.index as TxtIndex;
    this.sections = [];
    this.toc = [];
    this.weights = [];
    if (index.preambleEnd > 0) {
      this.sections.push({ index: 0, title: '简介' });
      this.toc.push({ title: '简介', chapter: 0, href: '', fragment: '', level: 0, children: [] });
      this.weights.push(index.preambleEnd);
    }
    for (let i = 0; i < index.chapters.length; i++) {
      const ch = index.chapters[i];
      const sectionIndex = this.sections.length;
      this.sections.push({ index: sectionIndex, title: ch.title });
      // 续章不单独进目录
      if (!ch.cont) {
        this.toc.push({ title: ch.title, chapter: sectionIndex, href: '', fragment: '', level: 0, children: [] });
      }
      this.weights.push(Math.max(1, ch.end - ch.start));
    }
    if (this.sections.length === 0) {
      this.sections.push({ index: 0, title: '正文' });
      this.toc.push({ title: '正文', chapter: 0, href: '', fragment: '', level: 0, children: [] });
      this.weights.push(Math.max(1, index.size));
    }
  }

  private chapterFor(section: number): TxtChapter | null {
    const index = this.index as TxtIndex;
    const offset = index.preambleEnd > 0 ? 1 : 0;
    const k = section - offset;
    if (k < 0 || k >= index.chapters.length) return null;
    return index.chapters[k];
  }

  private decoderFor(): util.TextDecoder {
    if (!this.decoder) {
      this.decoder = util.TextDecoder.create((this.index as TxtIndex).encoding);
    }
    return this.decoder;
  }

  /** 读取一个字节范围并解码。 */
  readRange(start: number, end: number): string {
    const file = fs.openSync(this.dataPath, fs.OpenMode.READ_ONLY);
    try {
      const size = fs.statSync(file.fd).size;
      const from = Math.max(0, Math.min(size, start));
      const to = Math.max(from, Math.min(size, end > 0 ? end : size));
      const length = Math.max(1, to - from);
      const data = new Uint8Array(new ArrayBuffer(length));
      let filled = 0;
      while (filled < length) {
        const tmp = new ArrayBuffer(length - filled);
        const n = fs.readSync(file.fd, tmp, { offset: from + filled });
        if (n <= 0) break;
        data.set(new Uint8Array(tmp, 0, n), filled);
        filled += n;
      }
      return this.decoderFor().decode(data.subarray(0, filled));
    } finally {
      fs.closeSync(file.fd);
    }
  }

  private toBlocks(title: string, text: string, withTitle: boolean, cont: boolean): SectionContent {
    const index = this.index as TxtIndex;
    const rawLines = text.replace(/\uFEFF/g, '').split('\n');
    // 章名那一句就是第一行：从正文里拿掉，改用标题块
    if (withTitle && rawLines.length > 0 && isChapterTitle(rawLines[0])) {
      rawLines.shift();
    }
    const lines = cleanLines(rawLines);
    const paragraphs = index.hardWrapped ? joinHardWrapped(lines) : lines;
    const blocks: Block[] = [];
    if (withTitle) {
      blocks.push({
        kind: 'text', start: 0, text: title, style: defaultStyle(cont ? 'h2' : 'h1'), runs: [], anchor: 'chapter'
      } as Block);
    }
    for (let i = 0; i < paragraphs.length; i++) {
      const plain = stripSimpleTags(paragraphs[i]);
      blocks.push({ kind: 'text', start: 0, text: plain, style: defaultStyle('para'), runs: [], anchor: '' } as Block);
    }
    const flat = flattenBlocks(blocks);
    const section: SectionContent = { index: 0, title: title, blocks: blocks, textLength: flat.length };
    return section;
  }

  async loadSection(section: number): Promise<SectionContent> {
    const index = this.index as TxtIndex;
    const ref = this.sections[section];
    let content: SectionContent;
    if (index.preambleEnd > 0 && section === 0) {
      content = this.toBlocks('简介', this.readRange(0, index.preambleEnd), false, false);
    } else {
      const ch = this.chapterFor(section);
      if (!ch) {
        content = this.toBlocks(ref ? ref.title : '正文', '', false, false);
      } else {
        content = this.toBlocks(ch.title, this.readRange(ch.start, ch.end), true, ch.cont);
      }
    }
    content.index = section;
    return content;
  }

  anchorsOf(_index: number): Map<string, number> {
    return new Map<string, number>();
  }
}
