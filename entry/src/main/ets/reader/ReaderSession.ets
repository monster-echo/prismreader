import { Colors } from '../common/Colors';
import { image } from '@kit.ImageKit';
import { text } from '@kit.ArkGraphics2D';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ImageBlock, InlineRun, SectionContent, TextBlock, TocEntry, excerptAt } from '../book/Blocks';
import { AnnotationColor, AnnotationRecord, BookRecord, CustomFont, ReadingLocator, SearchHit } from '../book/Model';
import { LaidBlockLike, PageItem, PageModel, locateProgress, overallProgress, pageForOffset, paginate } from '../book/Paginator';
import { searchInText } from '../book/TextSearch';
import { convertSection, convertToc, convertVariant, VariantDict } from '../book/Variant';
import { TextBookSource } from '../book/BookSource';
import { EpubBook } from '../book/EpubBook';
import { ReaderTheme } from '../common/Types';
import { AppStore } from '../services/AppStore';
import { FontManager } from '../services/FontManager';
import { FlowRect, MarkSpec, PageRenderer } from './PageRenderer';
import { ChapterLayout, LaidBlock, Typesetter, Typography } from './Typesetter';
import { ReaderThemes } from './ReaderThemes';

const TAG = 'PrismSession';
/** 章节排版缓存上限：当前章 ± 相邻章。 */
const MAX_LAYOUTS = 4;
/** 页面位图缓存上限（每张约 10MB，够翻页动画用）。 */
const MAX_BITMAPS = 6;
const MAX_SEARCH_HITS = 500;

/** 页面内容区的物理像素尺寸。width / height 不含页边距；位图尺寸 = 内容区 + 四周页边距 + 页脚区。 */
export interface ViewportPx {
  width: number;
  height: number;
  /** 正文左右各留的边距（px） */
  marginH: number;
  /** 正文上下各留的边距（px）；上下滚动模式为 0，页与页无缝衔接 */
  marginV: number;
  /** 页脚区高度（px，印在书页底部随翻页一起动）；滚动模式为 0 */
  footerH?: number;
  /** 页脚字号（px） */
  footerFontPx?: number;
  /** 当前是否双页对开（用于右页页码右对齐） */
  twoPage?: boolean;
}

export interface PageRef {
  chapter: number;
  page: number;
}

export interface LinkInspectResult {
  kind: 'external' | 'footnote' | 'jump';
  url: string;
  chapter: number;
  offset: number;
  title: string;
  body: string;
}

function errText(e: Object): string {
  return e instanceof Error ? e.message : JSON.stringify(e);
}

/**
 * 阅读会话：一本书 + 当前的排版参数 / 视口 → 排版、分页、位图。
 *
 * 定位一律用「章序号 + 章内扁平偏移」，与字号、行距、窗口尺寸无关；
 * 字号变了、窗口拖大了，只要按同样的锚点重新排版、重新找页即可。
 * 排版与分页结果按章缓存，位图按页缓存（LRU），翻页时只交换位图。
 */
@ObservedV2
export class ReaderSession {
  @Trace status: string = 'idle';
  @Trace error: string = '';
  @Trace chapterIndex: number = 0;
  @Trace pageIndex: number = 0;
  @Trace pageCount: number = 0;
  @Trace chapterTitle: string = '';
  @Trace progress: number = 0;
  @Trace chapterCount: number = 0;
  /** 当前页的唯一标识：章、页、排版版本任意一个变了都会变，视图据此重新取位图。 */
  @Trace pageKey: string = '';
  /** 排版版本：只在章 / 排版参数 / 划线变化时变，翻页不变（滚动模式的列表项用它做 key）。 */
  @Trace layoutKey: string = '';
  @Trace searchHits: SearchHit[] = [];
  @Trace searching: boolean = false;
  @Trace searchDone: boolean = false;
  @Trace hint: string = '';
  /** 正在朗读的句子（章内偏移）；-1 表示没有 */
  @Trace speakingChapter: number = -1;
  @Trace speakingStart: number = -1;
  @Trace speakingEnd: number = -1;

  private book: BookRecord | null = null;
  private source: TextBookSource | null = null;
  private store: AppStore | null = null;
  private typesetter: Typesetter = new Typesetter();
  /** 繁简转换：null = 原文 */
  private variant: VariantDict | null = null;
  private typo: Typography = {
    fontPx: 63, lineScale: 1.7, paraGapPx: 28, indent: true, justify: true, fontFamily: '', ink: Colors.inkDeep, sub: Colors.slate450
  };
  @Trace theme: ReaderTheme = ReaderThemes.ALL[1];
  private viewport: ViewportPx = { width: 1080, height: 1660, marginH: 62, marginV: 44 };
  private continuous: boolean = false;
  private layoutPromises: Map<number, Promise<ChapterLayout>> = new Map();
  private layouts: Map<number, ChapterLayout> = new Map();
  private layoutOrder: number[] = [];
  private pages: Map<number, PageModel[]> = new Map();
  private bitmaps: Map<string, image.PixelMap> = new Map();
  private bitmapOrder: string[] = [];
  private images: Map<string, image.PixelMap> = new Map();
  private imageOrder: string[] = [];
  private version: number = 0;
  private loadToken: number = 0;

  attach(book: BookRecord, source: TextBookSource, store: AppStore): void {
    this.book = book;
    this.source = source;
    this.store = store;
    this.chapterCount = source.sections.length;
    if (source instanceof EpubBook) {
      this.typesetter.setSizer(source);
    }
  }

  getBookId(): string {
    return this.book ? this.book.id : '';
  }

  getTheme(): ReaderTheme {
    return this.theme;
  }

  getTypography(): Typography {
    return this.typo;
  }

  /** 正文内容区宽度（px，不含页边距）。 */
  getLayoutWidth(): number {
    return this.viewport.width;
  }

  setViewport(vp: ViewportPx): void {
    this.viewport = vp;
  }

  setContinuous(on: boolean): void {
    this.continuous = on;
  }

  setTheme(theme: ReaderTheme): void {
    this.theme = theme;
    // 排版参数里的墨色跟主题走：只换纸色不换墨色会出现「深色纸上写深棕字」
    this.typo.ink = theme.ink;
    this.typo.sub = theme.sub;
    this.typo.accent = ReaderThemes.accent(theme);
  }

  /** 由阅读页根据设置换算出排版参数（px）。 */
  /** 切换繁简表：调用方负责在之后 refresh() 重排。 */
  setVariant(dict: VariantDict | null): void {
    this.variant = dict;
  }

  applyTypography(typo: Typography, fontFamilyId: string, fonts: CustomFont[]): void {
    this.typo = typo;
    if (FontManager.isCustom(fontFamilyId)) {
      const font = FontManager.customById(fonts, fontFamilyId);
      this.typesetter.setTypeface(font ? FontManager.typefaceOf(font.path) : null);
    } else {
      this.typesetter.setTypeface(null);
      this.typo.fontFamily = fontFamilyId;
    }
  }

  // ------------------------------------------------------------------ 排版 / 分页

  private pageHeight(): number {
    return Math.max(120, this.viewport.height);
  }

  private contentWidth(): number {
    return Math.max(120, this.viewport.width);
  }

  private ensureLayout(chapter: number): Promise<ChapterLayout> {
    const ready = this.layouts.get(chapter);
    if (ready) {
      const p: Promise<ChapterLayout> = Promise.resolve(ready);
      return p;
    }
    let pending = this.layoutPromises.get(chapter);
    if (!pending) {
      pending = this.buildLayout(chapter);
      this.layoutPromises.set(chapter, pending);
      pending.then((l: ChapterLayout): void => {
        this.layoutPromises.delete(chapter);
        this.layouts.set(chapter, l);
        this.layoutOrder.push(chapter);
        this.trimLayouts();
      }, (_e: Object): void => {
        this.layoutPromises.delete(chapter);
      });
    }
    return pending;
  }

  private async buildLayout(chapter: number): Promise<ChapterLayout> {
    const src = this.source;
    if (!src) {
      throw new Error('book not attached');
    }
    const loaded: SectionContent = await src.loadSection(chapter);
    const section: SectionContent = convertSection(loaded, this.variant);
    const layout: ChapterLayout = await this.typesetter.layout(section, this.typo, this.contentWidth(),
      this.pageHeight(), src.anchorsOf(chapter));
    const laid: LaidBlockLike[] = [];
    for (let i = 0; i < layout.blocks.length; i++) {
      const b: LaidBlock = layout.blocks[i];
      const like: LaidBlockLike = {
        index: i,
        kind: b.kind,
        role: b.role,
        top: b.top,
        height: b.height,
        lines: b.lines,
        blockStart: b.blockStart,
        blockLength: b.blockLength
      };
      laid.push(like);
    }
    const pages = paginate(laid, { pageHeight: this.pageHeight(), continuous: this.continuous });
    this.pages.set(chapter, pages);
    // 只解码当前页 / 下一页的图片：整章预解码会把整本扫描件的图都塞进内存
    this.warmPageImages(chapter, this.chapterIndex === chapter ? this.pageIndex : 0);
    return layout;
  }

  /** 只预热当前页和下一页的图片，控制扫描件内存。 */
  private warmPageImages(chapter: number, page: number): void {
    const layout = this.layouts.get(chapter);
    const pages = this.pagesOf(chapter);
    if (!layout || pages.length === 0) return;
    const first = Math.max(0, Math.min(pages.length - 1, page));
    const last = Math.min(pages.length - 1, first + 1);
    for (let p = first; p <= last; p++) {
      const items = pages[p].items;
      for (let i = 0; i < items.length; i++) {
        const item: PageItem = items[i];
        const b = layout.blocks[item.blockIndex];
        if (b && b.kind === 'image') {
          this.warmImage((b.block as ImageBlock).src);
        }
      }
    }
  }

  private trimLayouts(): void {
    let guard = 0;
    while (this.layoutOrder.length > MAX_LAYOUTS && guard < 32) {
      guard++;
      const old = this.layoutOrder.shift() as number;
      // 当前章永远留着
      if (old === this.chapterIndex) {
        this.layoutOrder.push(old);
        continue;
      }
      this.layouts.delete(old);
      this.pages.delete(old);
      this.evictChapterBitmaps(old);
    }
  }

  private evictChapterBitmaps(chapter: number): void {
    const keys: string[] = [];
    this.bitmaps.forEach((_pm: image.PixelMap, key: string): void => {
      if (key.indexOf(`${chapter}:`) === 0) keys.push(key);
    });
    for (let i = 0; i < keys.length; i++) {
      this.dropBitmap(keys[i]);
    }
  }

  private dropBitmap(key: string): void {
    // 位图可能仍被当前 Image 持有；主动 release 会造成 use-after-free，
    // 这里只从缓存表移除，交给 GC 回收。
    this.bitmaps.delete(key);
    const at = this.bitmapOrder.indexOf(key);
    if (at >= 0) this.bitmapOrder.splice(at, 1);
  }

  private async warmImage(src: string): Promise<void> {
    if (this.images.has(src)) return;
    const src2 = this.source;
    if (!src2 || !src2.imagePath) {
      hilog.warn(0x0001, TAG, 'image source unavailable %{public}s', src);
      return;
    }
    try {
      const path = src2.imagePath(src);
      if (!path) return;
      const source = image.createImageSource(path);
      const info = await source.getImageInfo();
      const maxW = 1600;
      const scale = Math.min(1, maxW / Math.max(1, info.size.width));
      const opts: image.DecodingOptions = {
        desiredSize: { width: Math.max(1, Math.round(info.size.width * scale)), height: Math.max(1, Math.round(info.size.height * scale)) }
      };
      const pm = await source.createPixelMap(opts);
      this.images.set(src, pm);
      this.imageOrder.push(src);
      while (this.imageOrder.length > 12) {
        const old = this.imageOrder.shift() as string;
        const oldPm = this.images.get(old);
        if (oldPm) {
          oldPm.release().catch((): void => {});
        }
        this.images.delete(old);
      }
      // 图解好了：丢掉这一章已画过的位图，下次取的时候重画
      this.evictChapterBitmaps(this.chapterIndex);
      this.version++;
      this.refreshKey();
    } catch (e) {
      hilog.warn(0x0001, TAG, 'image load failed %{public}s: %{public}s', src, errText(e));
    }
  }

  private resolveImage(src: string): image.PixelMap | null {
    return this.images.get(src) || null;
  }

  // ------------------------------------------------------------------ 定位 / 翻页

  /** 跳到 (章, 章内偏移) 所在的页。 */
  async goTo(chapter: number, offset: number): Promise<void> {
    const src = this.source;
    if (!src) return;
    const token = ++this.loadToken;
    let target = Math.max(0, Math.min(src.sections.length - 1, chapter));
    let targetOffset = offset;
    const cached = this.layouts.get(target);
    if (!cached) {
      this.status = 'loading';
    }
    try {
      // 有些真实书（Gutenberg 的 OCR 版）spine 第一项是 nav / 空白页：顺延到第一个有正文的章节
      for (let attempt = 0; attempt < 3; attempt++) {
        await this.ensureLayout(target);
        if (token !== this.loadToken) return;
        if (this.pagesOf(target).length > 0) break;
        if (target + 1 >= src.sections.length) break;
        target += 1;
        targetOffset = 0;
      }
      this.applyPosition(target, pageForOffset(this.pagesOf(target), targetOffset));
    } catch (e) {
      if (token !== this.loadToken) return;
      this.status = 'error';
      this.error = `这一章无法排版：${errText(e)}`;
      hilog.error(0x0001, TAG, 'goTo failed: %{public}s', this.error);
    }
  }

  private applyPosition(chapter: number, page: number): void {
    const layout = this.layouts.get(chapter);
    const pages = this.pagesOf(chapter);
    if (!layout || pages.length === 0) {
      this.status = 'error';
      this.error = '这一章没有可显示的内容';
      return;
    }
    this.chapterIndex = chapter;
    this.pageIndex = Math.max(0, Math.min(pages.length - 1, page));
    this.pageCount = pages.length;
    this.chapterTitle = layout.section.title;
    const src = this.source;
    if (src && this.book) {
      const p = pages[this.pageIndex];
      const ratio = p.startOffset / Math.max(1, layout.text.length);
      this.progress = overallProgress(src.weights, chapter, ratio);
    }
    this.status = 'ready';
    this.refreshKey();
    this.warmPageImages(chapter, this.pageIndex);
    this.prefetch();
  }

  private refreshKey(): void {
    this.pageKey = `${this.chapterIndex}:${this.pageIndex}:${this.version}`;
    this.layoutKey = `${this.chapterIndex}:${this.version}`;
  }

  /** 滚动模式：只更新「当前在第几页」，不触发预取等副作用。 */
  setPage(page: number): void {
    const pages = this.pagesOf(this.chapterIndex);
    if (page < 0 || page >= pages.length || page === this.pageIndex) return;
    this.pageIndex = page;
    const layout = this.layouts.get(this.chapterIndex);
    const src = this.source;
    if (layout && src) {
      this.progress = overallProgress(src.weights, this.chapterIndex, pages[page].startOffset / Math.max(1, layout.text.length));
    }
    this.pageKey = `${this.chapterIndex}:${this.pageIndex}:${this.version}`;
    this.warmPageImages(this.chapterIndex, page);
  }

  private pagesOf(chapter: number): PageModel[] {
    return this.pages.get(chapter) || [];
  }

  /** 当前页。 */
  currentPage(): PageModel | null {
    const pages = this.pagesOf(this.chapterIndex);
    return pages.length > 0 ? pages[this.pageIndex] : null;
  }

  currentLayout(): ChapterLayout | null {
    return this.layouts.get(this.chapterIndex) || null;
  }

  layoutIfCached(chapter: number): ChapterLayout | null {
    return this.layouts.get(chapter) || null;
  }

  pageIfCached(ref: PageRef): PageModel | null {
    const pages = this.pagesOf(ref.chapter);
    return ref.page >= 0 && ref.page < pages.length ? pages[ref.page] : null;
  }

  /** 相对当前页偏移 delta 页（delta 为 0 即当前页）。目标章还没排版时返回 null，由 step() 异步处理。 */
  relativeRef(delta: number): PageRef | null {
    let chapter = this.chapterIndex;
    let page = this.pageIndex + delta;
    const src = this.source;
    if (!src) return null;
    while (page < 0) {
      if (chapter <= 0) return null;
      chapter--;
      const pages = this.pagesOf(chapter);
      if (pages.length === 0) return null;
      page += pages.length;
    }
    while (page >= this.pagesOf(chapter).length) {
      if (chapter >= src.sections.length - 1) return null;
      page -= this.pagesOf(chapter).length;
      chapter++;
      if (this.pagesOf(chapter).length === 0) return null;
    }
    const ref: PageRef = { chapter: chapter, page: page };
    return ref;
  }

  /** 异步翻 delta 页（可以跨章）。到达书首 / 书尾返回 false。 */
  async step(delta: number): Promise<boolean> {
    const src = this.source;
    if (!src) return false;
    const token = ++this.loadToken;
    let chapter = this.chapterIndex;
    let page = this.pageIndex + delta;
    while (page < 0) {
      if (chapter <= 0) return false;
      chapter--;
      const pages = this.pagesOf(chapter);
      if (pages.length === 0) {
        await this.ensureLayout(chapter);
      }
      const count = this.pagesOf(chapter).length;
      if (count === 0) return false;
      page += count;
    }
    while (page >= this.pagesOf(chapter).length) {
      if (chapter >= src.sections.length - 1) return false;
      chapter++;
      // 跨章统一从新章第一页开始，避免双页步长吃掉新章首页
      page = 0;
      if (this.pagesOf(chapter).length === 0) {
        this.status = 'loading';
        try {
          await this.ensureLayout(chapter);
        } catch (e) {
          this.status = 'ready';
          this.hint = '下一章暂时无法打开';
          hilog.warn(0x0001, TAG, 'step: %{public}s', errText(e));
          return false;
        }
        if (token !== this.loadToken) return false;
      }
      // 封面 / 目录后的空白分节没有正文，继续往后找第一段可读内容
      if (this.pagesOf(chapter).length === 0) {
        continue;
      }
    }
    this.applyPosition(chapter, page);
    return true;
  }

  /** 整本书进度 0~1 → 页。 */
  async goToProgress(progress: number): Promise<void> {
    const src = this.source;
    if (!src) return;
    const target = locateProgress(src.weights, progress);
    await this.goTo(target[0], target[1] * 1000000);
  }

  currentLocator(): ReadingLocator {
    const page = this.currentPage();
    const layout = this.currentLayout();
    const loc: ReadingLocator = { chapter: this.chapterIndex, start: page ? page.startOffset : 0, page: 0, excerpt: '' };
    if (page && layout) {
      loc.excerpt = excerptAt(layout.text, page.startOffset, 40);
    }
    return loc;
  }

  /** 目录跳转：章 + 锚点（#id 没有时到章首）。 */
  async goToAnchor(chapter: number, fragment: string): Promise<void> {
    await this.ensureLayout(chapter);
    let offset = 0;
    const layout = this.layouts.get(chapter);
    if (layout && fragment) {
      const id = fragment.charAt(0) === '#' ? fragment.substring(1) : fragment;
      const at = layout.anchors.get(id);
      if (at !== undefined) offset = at;
    }
    await this.goTo(chapter, offset);
  }

  // ------------------------------------------------------------------ 位图

  /** 页面位图的物理尺寸（内容区 + 页边距）。 */
  bitmapSize(): ViewportPx {
    return this.viewport;
  }

  /** 取某一页的位图：有缓存直接给，没有就现画（已排版的章几毫秒）。slot 指定双页槽位以固定页脚在外侧。 */
  bitmap(ref: PageRef, slot: string = 'left'): image.PixelMap | null {
    const isRightSlot = this.viewport.twoPage === true && slot === 'right';
    const slotKey = isRightSlot ? 'r' : 'l';
    const key = `${ref.chapter}:${ref.page}:${slotKey}:${this.version}`;
    const hit = this.bitmaps.get(key);
    if (hit) return hit;
    const layout = this.layouts.get(ref.chapter);
    const pages = this.pagesOf(ref.chapter);
    if (!layout || ref.page < 0 || ref.page >= pages.length) return null;
    const mv = this.viewport.marginV;
    const footerH = this.viewport.footerH ?? 0;
    const footerFontPx = this.viewport.footerFontPx ?? 0;
    let footerText = '';
    if (footerH > 0) {
      const src = this.source;
      if (isRightSlot) {
        footerText = `${ref.page + 1} / ${pages.length}`;
      } else {
        const ratio = pages[ref.page].startOffset / Math.max(1, layout.text.length);
        const pctVal = src ? overallProgress(src.weights, ref.chapter, ratio) : (ref.page / Math.max(1, pages.length));
        const pct = `${(pctVal * 100).toFixed(1)}%`;
        footerText = this.chapterCount > 1 ? `第 ${ref.chapter + 1} 章 · ${pct}` : pct;
      }
    }
    const pm = PageRenderer.render(layout, pages[ref.page], this.viewport.width + 2 * this.viewport.marginH,
      this.viewport.height + 2 * mv + footerH, this.viewport.marginH, mv, this.theme.paper, this.theme.line,
      this.marksFor(ref.chapter),
      (src: string): image.PixelMap | null => this.resolveImage(src),
      footerText, footerH, this.theme.sub, footerFontPx, isRightSlot);
    this.bitmaps.set(key, pm);
    this.bitmapOrder.push(key);
    while (this.bitmapOrder.length > MAX_BITMAPS) {
      const old = this.bitmapOrder.shift() as string;
      if (old === key) break;
      this.dropBitmap(old);
    }
    return pm;
  }

  private prefetch(): void {
    const around: number[] = this.viewport.twoPage ? [1, 2, 3, -2, -1] : [-1, 1, -2, 2];
    for (let i = 0; i < around.length; i++) {
      const delta = around[i];
      const ref = this.relativeRef(delta);
      if (ref) {
        const slot = this.viewport.twoPage && ((delta & 1) === 1) ? 'right' : 'left';
        this.bitmap(ref, slot);
      }
    }
    // 相邻章提前排版，跨章翻页就不用等
    const src = this.source;
    if (src) {
      if (this.chapterIndex + 1 < src.sections.length) {
        this.ensureLayout(this.chapterIndex + 1).catch((): void => {});
      }
      if (this.chapterIndex - 1 >= 0) {
        this.ensureLayout(this.chapterIndex - 1).catch((): void => {});
      }
    }
  }

  // ------------------------------------------------------------------ 划线 / 书签 / 命中

  private annotations(): AnnotationRecord[] {
    if (!this.store || !this.book) return [];
    return this.store.annotationsFor(this.book.id);
  }

  /** 朗读高亮：单独的浅色块，和用户划线叠在一起也能分清。 */
  setSpeaking(chapter: number, start: number, end: number): void {
    if (this.speakingChapter === chapter && this.speakingStart === start && this.speakingEnd === end) return;
    const prev = this.speakingChapter;
    this.speakingChapter = chapter;
    this.speakingStart = start;
    this.speakingEnd = end;
    if (prev >= 0 && prev !== chapter) this.evictChapterBitmaps(prev);
    this.evictChapterBitmaps(chapter);
    this.version++;
    this.refreshKey();
  }

  clearSpeaking(): void {
    if (this.speakingChapter < 0) return;
    const prev = this.speakingChapter;
    this.speakingChapter = -1;
    this.speakingStart = -1;
    this.speakingEnd = -1;
    this.evictChapterBitmaps(prev);
    this.version++;
    this.refreshKey();
  }

  marksFor(chapter: number): MarkSpec[] {
    const out: MarkSpec[] = [];
    const list = this.annotations();
    for (let i = 0; i < list.length; i++) {
      const a = list[i];
      if (a.chapter !== chapter || a.type === 'bookmark' || a.end <= a.start) continue;
      const mark: MarkSpec = {
        start: a.start,
        end: a.end,
        color: ReaderThemes.markSwatch(a.color),
        alpha: this.theme.dark ? 0x4D : 0x78
      };
      out.push(mark);
    }
    if (chapter === this.speakingChapter && this.speakingEnd > this.speakingStart) {
      out.push({
        start: this.speakingStart,
        end: this.speakingEnd,
        color: Colors.blueMuted,
        alpha: this.theme.dark ? 0x33 : 0x2A
      });
    }
    return out;
  }

  /** 预览用的选区矩形（流式坐标）。 */
  rectsFor(start: number, end: number, chapter: number, wide: boolean): FlowRect[] {
    const layout = this.layouts.get(chapter);
    if (!layout) return [];
    return PageRenderer.rectsForRange(layout, start, end, this.viewport.marginH,
      wide ? text.RectWidthStyle.MAX : text.RectWidthStyle.TIGHT);
  }

  caretAt(offset: number, chapter: number): FlowRect | null {
    const layout = this.layouts.get(chapter);
    if (!layout) return null;
    return PageRenderer.caretAt(layout, offset, this.viewport.marginH);
  }

  /** 页内坐标 (px，相对页面位图左上角，含页边距) → 章内扁平偏移；空白处取最近的页首 / 页尾。 */
  hitTest(x: number, y: number, ref: PageRef): number {
    const layout = this.layouts.get(ref.chapter);
    const pages = this.pagesOf(ref.chapter);
    if (!layout || ref.page < 0 || ref.page >= pages.length) return -1;
    const page = pages[ref.page];
    const inner = y - this.viewport.marginV;
    const hit = PageRenderer.hitTest(layout, page, x, inner, this.viewport.marginH);
    if (hit >= 0) return hit;
    if (page.items.length === 0) return page.startOffset;
    const first = page.items[0];
    const last = page.items[page.items.length - 1];
    if (inner < first.y) return page.startOffset;
    if (inner > last.y + last.height) return page.endOffset;
    return page.startOffset;
  }

  /** 页内坐标命中插图；不在图片上返回 null。 */
  imageAt(x: number, y: number, ref: PageRef): ImageBlock | null {
    const layout = this.layouts.get(ref.chapter);
    const pages = this.pagesOf(ref.chapter);
    if (!layout || ref.page < 0 || ref.page >= pages.length) return null;
    const inner = y - this.viewport.marginV;
    return PageRenderer.imageAt(layout, pages[ref.page], x, inner, this.viewport.marginH);
  }

  imageFilePath(src: string): string {
    const s = this.source;
    return s && s.imagePath ? s.imagePath(src) : '';
  }

  /** 查出偏移命中的行内片段（例如超链接、上标注释）。 */
  runAt(offset: number, chapter: number): InlineRun | null {
    const layout = this.layouts.get(chapter);
    if (!layout || offset < 0) return null;
    for (let i = 0; i < layout.blocks.length; i++) {
      const lb = layout.blocks[i];
      if (lb.kind !== 'text' || offset < lb.blockStart || offset > lb.blockStart + lb.blockLength) continue;
      const tb = lb.block as TextBlock;
      const local = offset - lb.blockStart;
      for (let k = 0; k < tb.runs.length; k++) {
        const r = tb.runs[k];
        if (local >= r.start && local <= r.end && r.link) {
          return r;
        }
      }
      return null;
    }
    return null;
  }

  /** 解析正文超链接目标：判断外链、脚注弹窗还是直接跳章。 */
  async inspectLink(fromChapter: number, href: string, fromSup: boolean): Promise<LinkInspectResult | null> {
    const src = this.source;
    if (!src || !src.resolveLink) return null;
    const resolved = src.resolveLink(fromChapter, href);
    if (!resolved) return null;
    if (resolved.externalUrl) {
      return { kind: 'external', url: resolved.externalUrl, chapter: -1, offset: 0, title: '外部链接', body: resolved.externalUrl };
    }
    if (resolved.chapter < 0 || resolved.chapter >= src.sections.length) return null;
    const layout = await this.ensureLayout(resolved.chapter);
    let offset = 0;
    if (resolved.fragment) {
      const at = layout.anchors.get(resolved.fragment);
      if (at !== undefined) offset = at;
    }
    let body = '';
    for (let i = 0; i < layout.blocks.length; i++) {
      const lb = layout.blocks[i];
      if (lb.kind !== 'text') continue;
      if (lb.blockStart + lb.blockLength < offset) continue;
      const t = (lb.block as TextBlock).text.trim();
      if (!t) continue;
      body = body ? `${body}\n${t}` : t;
      if (body.length >= 260) break;
      // 注释通常是一段短文；如果目标块本身已包含完整一句话则不继续合并下一条注释
      if (resolved.fragment && t.length >= 16) break;
    }
    if (body.length > 420) body = body.substring(0, 420) + '…';
    const title = layout.section.title || `第 ${resolved.chapter + 1} 节`;
    const fragLower = resolved.fragment.toLowerCase();
    const titleLower = title.toLowerCase();
    const looksFootnote = !!resolved.fragment && (
      fromSup ||
      /^(fn|footnote|note|endnote|zhu|ref|comment|bib|_ftn|n\d)/.test(fragLower) ||
      titleLower.indexOf('注') >= 0 ||
      titleLower.indexOf('note') >= 0 ||
      resolved.chapter === fromChapter
    );
    return {
      kind: looksFootnote && body.length > 0 ? 'footnote' : 'jump',
      url: '',
      chapter: resolved.chapter,
      offset: offset,
      title: looksFootnote ? '注释' : title,
      body: body
    };
  }

  /** 目录（已对应章节序号）。 */
  toc(): TocEntry[] {
    return this.source ? convertToc(this.source.toc, this.variant) : [];
  }

  sectionTitle(chapter: number): string {
    const src = this.source;
    if (!src) return '';
    const ref = src.sections[chapter];
    return ref ? ref.title : '';
  }

  chapterText(chapter: number): string {
    const layout = this.layouts.get(chapter);
    return layout ? layout.text : '';
  }

  isBookmarked(ref: PageRef): boolean {
    const pages = this.pagesOf(ref.chapter);
    if (ref.page < 0 || ref.page >= pages.length) return false;
    const page = pages[ref.page];
    const list = this.annotations();
    for (let i = 0; i < list.length; i++) {
      if (list[i].type === 'bookmark' && list[i].chapter === ref.chapter &&
        list[i].start >= page.startOffset && list[i].start < page.endOffset) {
        return true;
      }
    }
    return false;
  }

  /** 给当前页加 / 去掉书签。返回加完之后是否有书签。 */
  async toggleBookmark(ref: PageRef): Promise<boolean> {
    if (!this.store || !this.book) return false;
    const pages = this.pagesOf(ref.chapter);
    if (ref.page < 0 || ref.page >= pages.length) return false;
    const page = pages[ref.page];
    const list = this.annotations();
    for (let i = 0; i < list.length; i++) {
      const a = list[i];
      if (a.type === 'bookmark' && a.chapter === ref.chapter && a.start >= page.startOffset && a.start < page.endOffset) {
        await this.store.removeAnnotation(a.id);
        return false;
      }
    }
    const layout = this.layouts.get(ref.chapter);
    const record: AnnotationRecord = {
      id: `${this.book.id}_bm_${ref.chapter}_${page.startOffset}_${Date.now()}`,
      bookId: this.book.id,
      type: 'bookmark',
      chapter: ref.chapter,
      start: page.startOffset,
      end: page.startOffset,
      quoteText: layout ? excerptAt(layout.text, page.startOffset, 40) : '',
      noteText: '',
      color: 'yellow',
      createdAt: Date.now()
    };
    await this.store.addAnnotation(record);
    return true;
  }

  async addHighlight(start: number, end: number, color: AnnotationColor, chapter: number): Promise<AnnotationRecord | null> {
    if (!this.store || !this.book || end <= start) return null;
    const layout = this.layouts.get(chapter);
    const record: AnnotationRecord = {
      id: `${this.book.id}_hl_${chapter}_${start}_${end}_${Date.now()}`,
      bookId: this.book.id,
      type: 'highlight',
      chapter: chapter,
      start: start,
      end: end,
      quoteText: layout ? excerptAt(layout.text, start, end - start) : '',
      noteText: '',
      color: color,
      createdAt: Date.now()
    };
    await this.store.addAnnotation(record);
    this.reloadChapter(chapter);
    return record;
  }

  async updateAnnotation(a: AnnotationRecord): Promise<void> {
    if (!this.store) return;
    await this.store.updateAnnotation(a);
    this.reloadChapter(a.chapter);
  }

  async removeAnnotation(a: AnnotationRecord): Promise<void> {
    if (!this.store) return;
    await this.store.removeAnnotation(a.id);
    this.reloadChapter(a.chapter);
  }

  /** 划线变了：这一章的位图全部重画。 */
  private reloadChapter(chapter: number): void {
    this.evictChapterBitmaps(chapter);
    this.version++;
    this.refreshKey();
    void chapter;
  }

  /** 落在某个偏移上的划线（点已有划线时弹出编辑）。 */
  annotationAt(offset: number, chapter: number): AnnotationRecord | null {
    const list = this.annotations();
    for (let i = 0; i < list.length; i++) {
      const a = list[i];
      if (a.type !== 'bookmark' && a.chapter === chapter && offset >= a.start && offset < a.end) return a;
    }
    return null;
  }

  // ------------------------------------------------------------------ 搜索

  async search(query: string): Promise<void> {
    const src = this.source;
    const q = convertVariant((query || '').trim(), this.variant);
    this.searchHits = [];
    this.searchDone = false;
    if (!src || !q) {
      this.searching = false;
      return;
    }
    this.searching = true;
    const token = ++this.loadToken;
    const all: SearchHit[] = [];
    for (let c = 0; c < src.sections.length; c++) {
      let text = '';
      try {
        const layout = await this.ensureLayout(c);
        text = layout.text;
      } catch (e) {
        text = '';
      }
      const hits = searchInText(text, q, c, false, 100);
      for (let i = 0; i < hits.length && all.length < MAX_SEARCH_HITS; i++) {
        all.push(hits[i]);
      }
      this.searchHits = all.slice();
      if (all.length >= MAX_SEARCH_HITS) break;
      if (token !== this.loadToken) break;
      // 让出主线程，结果列表能边搜边显示
      await new Promise<void>((resolve: () => void): void => {
        setTimeout(resolve, 0);
      });
    }
    this.searching = false;
    this.searchDone = true;
  }

  // ------------------------------------------------------------------ 重排

  /** 排版参数 / 视口 / 主题变了：清缓存，按当前页的锚点重新定位。 */
  async refresh(): Promise<void> {
    const loc = this.currentLocator();
    this.clearCaches();
    if (loc.excerpt || loc.start >= 0) {
      await this.goTo(loc.chapter, loc.start);
    }
  }

  private clearCaches(): void {
    this.layoutPromises.clear();
    this.layouts.clear();
    this.pages.clear();
    this.layoutOrder = [];
    const keys: string[] = [];
    this.bitmaps.forEach((_pm: image.PixelMap, key: string): void => {
      keys.push(key);
    });
    for (let i = 0; i < keys.length; i++) {
      this.dropBitmap(keys[i]);
    }
    this.version++;
  }

  /**
   * TXT 的正式章节索引建好后换源：章节边界变了，用当前页的原文片段在新章节里重新吸附。
   */
  async replaceSource(next: TextBookSource): Promise<void> {
    const loc = this.currentLocator();
    const oldCount = Math.max(1, this.source ? this.source.sections.length : 1);
    this.source = next;
    this.chapterCount = next.sections.length;
    this.clearCaches();
    const guess = Math.max(0, Math.min(next.sections.length - 1, Math.round(loc.chapter / oldCount * next.sections.length)));
    const offsets: number[] = [0, -1, 1, -2, 2, -3, 3, -5, 5, -8, 8];
    const key = (loc.excerpt || '').substring(0, 16);
    for (let i = 0; i < offsets.length && key; i++) {
      const c = guess + offsets[i];
      if (c < 0 || c >= next.sections.length) continue;
      try {
        const layout = await this.ensureLayout(c);
        const at = layout.text.indexOf(key);
        if (at >= 0) {
          this.goTo(c, at).catch((): void => {});
          return;
        }
      } catch (_e) {
        continue;
      }
    }
    await this.goTo(guess, 0);
  }

  release(): void {
    this.loadToken++;
    this.clearCaches();
    this.images.forEach((pm: image.PixelMap): void => {
      pm.release().catch((): void => {});
    });
    this.images.clear();
    this.imageOrder = [];
    this.source = null;
  }
}
