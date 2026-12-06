import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { SectionContent, TocEntry } from './Blocks';
import { BookInfo, ResolvedLink, SectionRef, TextBookSource } from './BookSource';
import { ParsedMarkdown, parseMarkdown, slugifyHeading } from './MarkdownToBlocks';
import { decodeWholeFile, detectEncoding } from './TxtCodec';

const TAG = 'PrismMarkdown';

/**
 * Markdown 电子书（.md / .markdown）：自动探测 UTF-8 / UTF-16 / GB18030，
 * 按标题切分章节并提供块级样式、内联链接与标题锚点。
 */
export class MarkdownBook implements TextBookSource {
  info: BookInfo;
  sections: SectionRef[];
  toc: TocEntry[];
  weights: number[];

  private parsed: ParsedMarkdown;
  private emptyAnchors: Map<string, number> = new Map();

  private constructor(parsed: ParsedMarkdown, fallbackTitle: string) {
    this.parsed = parsed;
    this.info = {
      title: parsed.meta.title || fallbackTitle || '未命名',
      author: parsed.meta.author || '',
      description: '',
      subjects: parsed.meta.subjects
    };
    this.sections = [];
    this.weights = [];
    for (let i = 0; i < parsed.chapters.length; i++) {
      this.sections.push({ index: i, title: parsed.chapters[i].title });
      this.weights.push(parsed.chapters[i].weight);
    }
    this.toc = parsed.toc;
  }

  static open(filePath: string, fallbackTitle: string = '未命名'): MarkdownBook | null {
    try {
      const fd = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
      let headLen = 0;
      const head = new ArrayBuffer(8192);
      try {
        headLen = fs.readSync(fd.fd, head);
      } finally {
        fs.closeSync(fd.fd);
      }
      const enc = detectEncoding(new Uint8Array(head, 0, Math.max(0, headLen)));
      const text = decodeWholeFile(filePath, enc);
      const parsed = parseMarkdown(text, fallbackTitle);
      return new MarkdownBook(parsed, fallbackTitle);
    } catch (e) {
      hilog.warn(0x0001, TAG, 'open markdown failed: %{public}s', e instanceof Error ? e.message : JSON.stringify(e));
      return null;
    }
  }

  async loadSection(index: number): Promise<SectionContent> {
    if (index < 0 || index >= this.parsed.chapters.length) {
      return { index: index, title: '', blocks: [], textLength: 0 };
    }
    return this.parsed.chapters[index].content;
  }

  anchorsOf(index: number): Map<string, number> {
    if (index < 0 || index >= this.parsed.chapters.length) return this.emptyAnchors;
    return this.parsed.chapters[index].anchors;
  }

  resolveLink(fromChapter: number, href: string): ResolvedLink | null {
    const raw = (href || '').trim();
    if (!raw) return null;
    if (/^(https?:|mailto:)/i.test(raw)) {
      return { chapter: -1, fragment: '', externalUrl: raw };
    }
    if (raw.charAt(0) === '#') {
      const frag = raw.substring(1).trim();
      const target = this.parsed.linkTargets.get(frag) ?? this.parsed.linkTargets.get(slugifyHeading(frag));
      if (target !== undefined) {
        return { chapter: target, fragment: slugifyHeading(frag) || frag, externalUrl: '' };
      }
      return { chapter: fromChapter, fragment: frag, externalUrl: '' };
    }
    return null;
  }
}
