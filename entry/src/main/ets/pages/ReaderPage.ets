import { common } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { KeyCode } from '@kit.InputKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BookRecord } from '../book/Model';
import { ReaderLaunchParams, ReaderSettings, ReaderTheme } from '../common/Types';
import { ThemeManager } from '../common/ThemeManager';
import { AppStore } from '../services/AppStore';
import { BookLoader, OpenedBook } from '../services/BookLoader';
import { FontManager, FontOption } from '../services/FontManager';
import { ReaderContent } from '../reader/ReaderContent';
import {
  MarksSheet,
  ProgressSheet,
  SearchSheet,
  ThemeSheet,
  TocSheet,
  TypographySheet,
  resolveReaderTheme
} from '../reader/ReaderSheets';
import { ReaderSession } from '../reader/ReaderSession';
import { ReaderThemes } from '../reader/ReaderThemes';
import { PdfContent, PdfSheets } from '../pdf/PdfContent';

const TAG = 'PrismReaderPage';
/**
 * 顶栏 / 底栏高度（vp）。两条工具栏是悬浮的（设计稿 .r-top / .r-bot）：呼出时盖在正文上，
 * 不改变每页行数——页码、书签、划线所在页才不会因为呼出工具栏而变。
 */
const TOP_BAR_VP = 44;
const BOTTOM_BAR_VP = 92;
/** 正文位图与状态栏之间的留白（vp）。 */
const PAGE_TOP_VP = 6;
/** 常驻页脚（章节 · 进度 / 时间）高度（vp），工具栏呼出时被底栏盖住。 */
const FOOTER_VP = 30;
/** 阅读时长每 30 秒记一次。 */
const TICK_MS = 30000;

function log(msg: string, e?: Object): void {
  if (e) {
    hilog.warn(0x0001, TAG, '%{public}s %{public}s', msg, e instanceof Error ? e.message : JSON.stringify(e));
  } else {
    hilog.info(0x0001, TAG, '%{public}s', msg);
  }
}

/** 底栏的一个工具项。做成组件而不是 @Builder：图标和文字随设置变化时（如「夜间 / 日间」）要能刷新。 */
@ComponentV2
struct ToolItemView {
  @Param @Require symbol: Resource = $r('sys.symbol.bookmark');
  @Param label: string = '';
  @Param ink: string = '#1A1D24';
  @Param sub: string = '#525B6B';
  @Param onTap: () => void = (): void => {};

  build() {
    Column({ space: 3 }) {
      SymbolGlyph(this.symbol)
        .fontSize(22)
        .fontColor([this.ink])
      Text(this.label)
        .fontSize(12)
        .fontColor(this.sub)
    }
    .layoutWeight(1)
    .height(56)
    .justifyContent(FlexAlign.Center)
    .onClick((): void => this.onTap())
    .accessibilityText(this.label)
  }
}

/**
 * 阅读器全屏页（EPUB / TXT / PDF 共用一个入口）。
 * 轻点中央呼出上下工具栏；底部四个面板：目录、进度、排版、主题，外加搜索与书签列表。
 */
@Entry
@ComponentV2
struct ReaderPage {
  @Local store: AppStore = AppStore.getInstance();
  @Local session: ReaderSession = new ReaderSession();
  @Local book: BookRecord | null = null;
  @Local opened: OpenedBook | null = null;
  @Local status: string = 'loading';
  @Local error: string = '';
  @Local password: string = '';
  @Local barsVisible: boolean = false;
  @Local sheet: string = '';
  @Local sheetOpen: boolean = false;
  @Local toast: string = '';
  @Local fontOptions: FontOption[] = [];
  @Local screenBrightness: number = -1;
  @Local theme: ReaderTheme = ReaderThemes.ALL[1];
  @Local pendingQuery: string = '';
  @Local pdfTurnTick: number = 0;
  @Local pdfTurnDir: number = 1;
  /** 页面实际内容区高度（vp）。2in1 的窗口标题栏让 windowHeightVp 比内容区大，底栏会跑出屏幕。 */
  @Local viewH: number = 0;

  private win: window.Window | null = null;
  private viewportReady: boolean = false;
  /** 已经按上次阅读位置打开过（视口量出来之后才能做，只做一次） */
  private located: boolean = false;
  private tickTimer: number = -1;
  private toastTimer: number = -1;
  private lastSavedKey: string = '';
  /** 从笔记 / 搜索进入时要落到的位置；-1 表示沿用上次阅读位置 */
  private startChapter: number = -1;
  private startOffset: number = -1;

  aboutToAppear(): void {
    const params = this.getUIContext().getRouter().getParams() as ReaderLaunchParams | undefined;
    const bookId = params ? params.bookId : '';
    if (params && typeof params.chapter === 'number' && typeof params.start === 'number') {
      this.startChapter = params.chapter;
      this.startOffset = params.start;
    }
    const book = this.store.findBook(bookId);
    if (!book) {
      this.status = 'error';
      this.error = '这本书不在书架上';
      return;
    }
    this.book = book;
    this.enterImmersive();
    this.loadFonts();
    this.openBook();
  }

  aboutToDisappear(): void {
    this.stopTick();
    this.saveProgress(true);
    this.leaveImmersive();
    this.session.release();
    if (this.opened && this.opened.pdf) {
      this.opened.pdf.release();
    }
  }

  onPageHide(): void {
    // 切到后台 / 锁屏：进度立刻落盘
    this.saveProgress(true);
    this.store.flushProgress().catch((): void => {});
    this.store.flushStats().catch((): void => {});
  }

  onPageShow(): void {
    if (this.status === 'ready') {
      this.startTick();
      // 从字体管理返回：字体列表与当前字体可能变了，重新加载并保持阅读位置
      const before = this.store.settings.fontFamily;
      this.loadFonts().then((): void => {
        if (before !== this.store.settings.fontFamily) {
          this.applyTypography();
          this.session.refresh().catch((e: Error): void => log('refresh font failed', e));
        }
      }).catch((): void => {});
    }
  }

  /** 平板 / 2in1 的方向键、空格、PageUp/Down 与音量键翻页。 */
  private handleKey(event: KeyEvent): void {
    if (event.type !== KeyType.Down || this.status !== 'ready' || this.sheetOpen) return;
    switch (event.keyCode) {
      case KeyCode.KEYCODE_DPAD_LEFT:
      case KeyCode.KEYCODE_DPAD_UP:
      case KeyCode.KEYCODE_PAGE_UP:
        event.stopPropagation();
        this.turn(-1);
        break;
      case KeyCode.KEYCODE_DPAD_RIGHT:
      case KeyCode.KEYCODE_DPAD_DOWN:
      case KeyCode.KEYCODE_SPACE:
      case KeyCode.KEYCODE_PAGE_DOWN:
        event.stopPropagation();
        this.turn(1);
        break;
      case KeyCode.KEYCODE_VOLUME_UP:
        event.stopPropagation();
        if (this.store.settings.volumeKeys) this.turn(-1);
        break;
      case KeyCode.KEYCODE_VOLUME_DOWN:
        event.stopPropagation();
        if (this.store.settings.volumeKeys) this.turn(1);
        break;
      default:
        break;
    }
  }

  private turn(delta: number): void {
    if (this.isPdf()) {
      this.pdfTurnDir = delta;
      this.pdfTurnTick++;
      return;
    }
    this.session.step(delta).catch((): void => {});
  }

  onBackPress(): boolean {
    if (this.sheetOpen) {
      this.sheetOpen = false;
      this.sheet = '';
      return true;
    }
    if (this.barsVisible) {
      this.barsVisible = false;
      return true;
    }
    return false;
  }

  // ------------------------------------------------------------------ 窗口

  private ctx(): common.UIAbilityContext | null {
    return this.store.getContext();
  }

  private enterImmersive(): void {
    const ctx = this.ctx();
    if (!ctx) return;
    window.getLastWindow(ctx).then((win: window.Window): void => {
      this.win = win;
      try {
        win.setWindowLayoutFullScreen(true).catch((): void => {});
      } catch (e) {
        log('immersive failed', e);
      }
    }).catch((e: Error): void => log('getLastWindow failed', e));
    this.applyThemeToWindow();
  }

  private leaveImmersive(): void {
    const win = this.win;
    if (!win) return;
    try {
      win.setWindowLayoutFullScreen(false).catch((): void => {});
      if (this.screenBrightness >= 0) {
        // -1 = 跟随系统
        win.setWindowBrightness(-1).catch((): void => {});
      }
    } catch (_e) {
      // ignore
    }
    ThemeManager.restoreChrome();
    this.win = null;
  }

  private applyThemeToWindow(): void {
    ThemeManager.setReaderImmersive(true, this.theme.paper, this.theme.dark ? '#F3F4F6' : '#16181D');
  }

  // ------------------------------------------------------------------ 打开

  private async loadFonts(): Promise<void> {
    const builtin = await FontManager.builtinOptions();
    this.fontOptions = builtin.concat(FontManager.customOptions(this.store.settings.customFonts));
  }

  private applyTypography(): void {
    const s = this.store.settings;
    const d = this.getUIContext().vp2px(1);
    this.theme = resolveReaderTheme(s);
    this.session.setTheme(this.theme);
    this.session.applyTypography({
      fontPx: s.fontSizeVp * d,
      lineScale: s.lineHeight,
      paraGapPx: s.paragraphSpacingVp * d,
      indent: s.indent,
      justify: s.align === 'justify',
      fontFamily: '',
      ink: this.theme.ink,
      sub: this.theme.sub
    }, s.fontFamily, s.customFonts);
  }

  private async openBook(): Promise<void> {
    const book = this.book;
    const ctx = this.ctx();
    if (!book || !ctx) return;
    this.status = 'loading';
    this.error = '';
    const opened = await BookLoader.open(ctx, book, this.password, (src): void => {
      // TXT 的正式章节索引建好了：换源并按原文片段重新吸附到当前页
      this.session.replaceSource(src).catch((e: Error): void => log('replaceSource failed', e));
    });
    if (opened.pdf) {
      this.opened = opened;
      this.status = 'ready';
      this.applyThemeToWindow();
      this.startTick();
      return;
    }
    if (!opened.text) {
      this.status = opened.needPassword ? 'password' : 'error';
      this.error = opened.error;
      if (!opened.needPassword) {
        // 文件不可达：书架上标记出来
        const next: BookRecord = JSON.parse(JSON.stringify(book)) as BookRecord;
        next.missing = true;
        await this.store.upsertBook(next);
      }
      return;
    }
    this.opened = opened;
    this.session.attach(book, opened.text, this.store);
    this.applyTypography();
    this.tryShow();
  }

  /**
   * 内容层挂载后才会量出视口，量出来之前排不了版；所以「打开到上次位置」
   * 只能在 attach 与视口都就绪后做，且只做一次（之后视口变化走 refresh 重排）。
   */
  private tryShow(): void {
    if (this.located || !this.viewportReady || !this.book || !this.opened || !this.opened.text) return;
    this.located = true;
    this.show();
  }

  private show(): void {
    const book = this.book;
    if (!book || !this.opened || !this.opened.text) return;
    const chapter = this.startOffset >= 0 && this.startChapter >= 0 ? this.startChapter : book.locator.chapter;
    const offset = this.startOffset >= 0 ? this.startOffset : book.locator.start;
    this.session.goTo(chapter, offset).then((): void => {
      if (this.session.status === 'ready') {
        this.status = 'ready';
        this.applyThemeToWindow();
        this.startTick();
      } else {
        this.status = 'error';
        this.error = this.session.error;
      }
    }).catch((e: Error): void => {
      this.status = 'error';
      this.error = e.message;
    });
  }

  /** 内容层量好了视口（或尺寸变化）。 */
  private onViewport(first: boolean): void {
    const wasReady = this.viewportReady;
    this.viewportReady = true;
    if (!this.opened || !this.opened.text) return;
    if (first && !wasReady) {
      this.tryShow();
      return;
    }
    if (this.located) {
      this.session.refresh().catch((e: Error): void => log('refresh failed', e));
    }
  }

  // ------------------------------------------------------------------ 进度 / 时长

  @Monitor('session.pageKey')
  onPageChanged(): void {
    if (this.status !== 'ready' || !this.book || this.session.pageKey === '') return;
    this.saveProgress(false);
  }

  private saveProgress(force: boolean): void {
    const book = this.book;
    if (!book || !this.opened || !this.opened.text || this.session.status !== 'ready') return;
    const key = this.session.pageKey;
    if (!force && key === this.lastSavedKey) return;
    this.lastSavedKey = key;
    const loc = this.session.currentLocator();
    this.store.reportProgress(book.id, loc, this.session.chapterTitle, this.session.progress, 0);
  }

  private startTick(): void {
    this.stopTick();
    this.tickTimer = setInterval((): void => {
      this.store.addReadTime(TICK_MS);
    }, TICK_MS);
  }

  private stopTick(): void {
    if (this.tickTimer >= 0) {
      clearInterval(this.tickTimer);
      this.tickTimer = -1;
    }
  }

  // ------------------------------------------------------------------ 交互

  private showToast(msg: string): void {
    this.toast = msg;
    if (this.toastTimer >= 0) {
      clearTimeout(this.toastTimer);
    }
    this.toastTimer = setTimeout((): void => {
      this.toast = '';
    }, 1800);
  }

  private toggleBars(): void {
    this.barsVisible = !this.barsVisible;
    if (!this.barsVisible) {
      this.sheetOpen = false;
      this.sheet = '';
    }
  }

  private openSheet(name: string): void {
    if (this.sheetOpen && this.sheet === name) {
      this.sheetOpen = false;
      this.sheet = '';
      return;
    }
    this.sheet = name;
    this.sheetOpen = true;
    if (name !== 'search') this.pendingQuery = '';
  }

  private closeSheet(): void {
    this.sheetOpen = false;
    this.sheet = '';
  }

  private async toggleBookmark(): Promise<void> {
    if (!this.opened || !this.opened.text) return;
    const on = await this.session.toggleBookmark({ chapter: this.session.chapterIndex, page: this.session.pageIndex });
    this.showToast(on ? '已加书签' : '已去掉书签');
  }

  private requestPro(feature: string): void {
    this.showToast(`${feature}属于 Pro 功能（¥28 一次买断，三端通用）`);
  }

  private setBrightness(v: number): void {
    this.screenBrightness = v;
    if (this.win) {
      this.win.setWindowBrightness(v).catch((): void => {});
    }
  }

  private exit(): void {
    this.saveProgress(true);
    this.store.flushProgress().catch((): void => {});
    this.getUIContext().getRouter().back();
  }

  // ------------------------------------------------------------------ 渲染

  private isPdf(): boolean {
    return !!(this.opened && this.opened.pdf);
  }

  private pdfPages(): number {
    return this.opened && this.opened.pdf ? this.opened.pdf.pageCount : 0;
  }

  /** 页脚左侧：章节序号 · 全书进度（单章书只显示进度）。 */
  private footerLeft(): string {
    if (this.isPdf()) {
      return `第 ${this.pdfPage + 1} / ${this.pdfPages()} 页`;
    }
    const pct = `${(this.session.progress * 100).toFixed(1)}%`;
    return this.session.chapterCount > 1 ? `第 ${this.session.chapterIndex + 1} 章 · ${pct}` : pct;
  }

  private isProFeature(feature: string): boolean {
    if (this.store.isPro) return true;
    this.requestPro(feature);
    return false;
  }

  @Builder
  topBar() {
    Row({ space: 10 }) {
      Image($r('app.media.ic_chevron_left'))
        .width(16)
        .height(16)
        .fillColor(this.theme.ink)
        .width(44)
        .height(44)
        .padding(14)
        .onClick(() => this.exit())
        .accessibilityText('返回书架')
      Column({ space: 1 }) {
        Text(this.book ? this.book.title : '')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme.ink)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.opened && this.opened.text && this.session.chapterTitle) {
          Text(this.session.chapterTitle)
            .fontSize(12)
            .fontColor(this.theme.sub)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        } else if (this.opened && this.opened.pdf) {
          Text(`第 ${this.pdfPage + 1} / ${this.pdfPages()} 页`)
            .fontSize(12)
            .fontColor(this.theme.sub)
            .maxLines(1)
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      if (this.opened && this.opened.text) {
        SymbolGlyph(this.session.isBookmarked({ chapter: this.session.chapterIndex, page: this.session.pageIndex })
          ? $r('sys.symbol.bookmark_fill') : $r('sys.symbol.bookmark'))
          .fontSize(22)
          .fontColor([this.theme.ink])
          .padding(11)
          .onClick(() => {
            this.toggleBookmark();
          })
          .accessibilityText('书签')
      }
      SymbolGlyph($r('sys.symbol.magnifyingglass'))
        .fontSize(22)
        .fontColor([this.theme.ink])
        .padding(11)
        .onClick(() => this.openSheet(this.isPdf() ? 'pdfSearch' : 'search'))
        .accessibilityText('搜索')
    }
    .width('100%')
    .height(TOP_BAR_VP)
    .padding({ left: 8, right: 8 })
    .backgroundColor(this.theme.bar)
    .border({ width: { bottom: 0.6 }, color: this.theme.line })
  }

  @Builder
  bottomBar() {
    Column({ space: 4 }) {
      if (this.isPdf()) {
        Row({ space: 10 }) {
          Text(`${this.pdfPage + 1}`).fontSize(12).fontColor(this.theme.sub)
          Progress({ value: this.pdfPage + 1, total: Math.max(1, this.pdfPages()), type: ProgressType.Linear })
            .layoutWeight(1)
            .color(this.theme.dark ? '#7FA8F8' : '#2563EB')
            .backgroundColor(this.theme.line)
            .style({ strokeWidth: 2, enableSmoothEffect: false })
            .padding({ top: 12, bottom: 12 })
          Text(`${this.pdfPages()}`).fontSize(12).fontColor(this.theme.sub)
        }
        .width('100%')
        .padding({ left: 16, right: 16 })
      } else if (this.opened && this.opened.text && this.session.pageCount > 1) {
        Row({ space: 10 }) {
          Text('上一章')
            .fontSize(11)
            .fontColor(this.theme.sub)
            .onClick(() => this.session.goTo(this.session.chapterIndex - 1, 0))
          Progress({ value: this.session.pageIndex + 1, total: this.session.pageCount, type: ProgressType.Linear })
            .layoutWeight(1)
            .color(this.theme.dark ? '#7FA8F8' : '#2563EB')
            .backgroundColor(this.theme.line)
            .style({ strokeWidth: 2, enableSmoothEffect: false })
            .padding({ top: 10, bottom: 10 })
          Text('下一章')
            .fontSize(11)
            .fontColor(this.theme.sub)
            .onClick(() => this.session.goTo(this.session.chapterIndex + 1, 0))
        }
        .width('100%')
        .padding({ left: 16, right: 16 })
      }
      if (this.isPdf()) {
        Row() {
          ToolItemView({ symbol: $r('sys.symbol.list_bullet'), label: '大纲', ink: this.theme.ink, sub: this.theme.sub,
            onTap: (): void => this.openSheet('outline') })
          ToolItemView({ symbol: $r('sys.symbol.list_number'), label: '页码', ink: this.theme.ink, sub: this.theme.sub,
            onTap: (): void => this.openSheet('pdfProgress') })
          ToolItemView({ symbol: $r('sys.symbol.magnifyingglass'), label: '搜索', ink: this.theme.ink, sub: this.theme.sub,
            onTap: (): void => this.openSheet('pdfSearch') })
          ToolItemView({
            symbol: this.store.settings.pdfNight ? $r('sys.symbol.sun_max') : $r('sys.symbol.moon'),
            label: this.store.settings.pdfNight ? '日间' : '夜间', ink: this.theme.ink, sub: this.theme.sub,
            onTap: (): void => {
              if (!this.isProFeature('PDF 夜间反色')) return;
              this.store.settings.pdfNight = !this.store.settings.pdfNight;
              this.store.settingsChanged();
            }
          })
          ToolItemView({
            symbol: $r('sys.symbol.rectangle_on_rectangle'),
            label: this.store.settings.pdfCrop ? '取消切白边' : '切白边', ink: this.theme.ink, sub: this.theme.sub,
            onTap: (): void => {
              if (!this.isProFeature('PDF 智能切白边')) return;
              this.store.settings.pdfCrop = !this.store.settings.pdfCrop;
              this.store.settingsChanged();
              this.showToast(this.store.settings.pdfCrop ? '已开启切白边（每页首次显示时自动分析）' : '已关闭切白边');
            }
          })
        }
        .width('100%')
      } else {
        Row() {
          ToolItemView({ symbol: $r('sys.symbol.list_bullet'), label: '目录', ink: this.theme.ink, sub: this.theme.sub,
            onTap: (): void => this.openSheet('toc') })
          ToolItemView({ symbol: $r('sys.symbol.arrow_up_to_line'), label: '进度', ink: this.theme.ink, sub: this.theme.sub,
            onTap: (): void => this.openSheet('progress') })
          ToolItemView({ symbol: $r('sys.symbol.textformat'), label: '排版', ink: this.theme.ink, sub: this.theme.sub,
            onTap: (): void => this.openSheet('type') })
          ToolItemView({ symbol: $r('sys.symbol.paintpalette'), label: '主题', ink: this.theme.ink, sub: this.theme.sub,
            onTap: (): void => this.openSheet('theme') })
          ToolItemView({ symbol: $r('sys.symbol.bookmark'), label: '笔记', ink: this.theme.ink, sub: this.theme.sub,
            onTap: (): void => this.openSheet('marks') })
        }
        .width('100%')
      }
    }
    .width('100%')
    .padding({ top: 4, bottom: this.store.navBarVp + 6 })
    .backgroundColor(this.theme.bar)
    .border({ width: { top: 0.6 }, color: this.theme.line })
  }

  @Builder
  sheetBody() {
    if (this.sheet === 'toc' && this.opened && this.opened.text) {
      TocSheet({ session: this.session, theme: this.theme, onClose: () => this.closeSheet() })
    } else if (this.sheet === 'progress' && this.opened && this.opened.text) {
      ProgressSheet({ session: this.session, theme: this.theme, onClose: () => this.closeSheet() })
    } else if (this.sheet === 'type' && this.opened && this.opened.text) {
      TypographySheet({
        session: this.session, theme: this.theme, settings: this.store.settings, fontOptions: this.fontOptions,
        onRequestPro: (feature: string): void => this.requestPro(feature),
        onImportFont: (): void => {
          this.closeSheet();
          this.getUIContext().getRouter().pushUrl({ url: 'pages/FontManagerPage' });
        },
        onClose: () => this.closeSheet()
      })
    } else if (this.sheet === 'theme' && this.opened && this.opened.text) {
      ThemeSheet({
        session: this.session, theme: this.theme, settings: this.store.settings, screenBrightness: this.screenBrightness,
        onBrightness: (v: number): void => this.setBrightness(v),
        onThemeChanged: (): void => {
          this.applyTypography();
          this.session.refresh().catch((): void => {});
          this.applyThemeToWindow();
        },
        onClose: () => this.closeSheet()
      })
    } else if (this.sheet === 'search') {
      SearchSheet({ session: this.session, theme: this.theme, initial: this.pendingQuery, onClose: () => this.closeSheet() })
    } else if (this.sheet === 'marks' && this.opened && this.opened.text) {
      MarksSheet({ session: this.session, theme: this.theme, bookId: this.book ? this.book.id : '', onClose: () => this.closeSheet() })
    } else if (this.sheet === 'outline' || this.sheet === 'pdfProgress' || this.sheet === 'pdfSearch') {
      if (this.opened && this.opened.pdf) {
        PdfSheets({
          pdf: this.opened.pdf, theme: this.theme, kind: this.sheet, page: this.pdfPage,
          fitWidth: this.store.settings.pdfFitWidth,
          onJump: (p: number): void => {
            this.pdfJump = p;
            this.closeSheet();
          },
          onSearch: (q: string): void => {
            this.pdfQuery = q;
            this.closeSheet();
          },
          onFitWidth: (on: boolean): void => {
            this.store.settings.pdfFitWidth = on;
            this.store.settingsChanged();
          }
        })
      }
    }
  }

  @Local pdfPage: number = 0;
  @Local pdfJump: number = -1;
  @Local pdfQuery: string = '';

  private bottomY(): number {
    const h = this.viewH > 0 ? this.viewH : this.store.windowHeightVp;
    return Math.max(200, h - this.store.navBarVp);
  }

  private panelHeight(): number {
    return Math.max(200, Math.min(this.sheetHeight(), this.bottomY() - 72));
  }

  private sheetHeight(): number {
    if (this.sheet === 'toc' || this.sheet === 'search' || this.sheet === 'marks' || this.sheet === 'outline' || this.sheet === 'pdfSearch') {
      return 560;
    }
    if (this.sheet === 'type') {
      return 520;
    }
    if (this.sheet === 'theme') {
      return 320;
    }
    return 350;
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      // 内容层（含状态栏 / 导航条区域）。书一打开就挂载：正文视口要靠它量出来，排了版页面才能「就绪」。
      if (this.opened) {
        if (this.opened.pdf) {
          PdfContent({
            pdf: this.opened.pdf, theme: this.theme, topPadVp: this.store.statusBarVp + PAGE_TOP_VP,
            bottomPadVp: this.store.navBarVp + FOOTER_VP, barsVisible: this.barsVisible,
            night: this.store.settings.pdfNight, crop: this.store.settings.pdfCrop && this.store.isPro,
            horizontal: this.store.settings.pdfDirection === 'horizontal',
            fitWidth: this.store.settings.pdfFitWidth,
            jumpTo: this.pdfJump, query: this.pdfQuery, turnTick: this.pdfTurnTick, turnDir: this.pdfTurnDir,
            onToggleBars: (): void => this.toggleBars(),
            onPage: (p: number): void => {
              this.pdfPage = p;
              if (this.book) {
                this.store.reportProgress(this.book.id, { chapter: 0, start: 0, page: p, excerpt: '' },
                  `第 ${p + 1} 页`, p / Math.max(1, this.pdfPages()), 0);
              }
            },
            onToast: (m: string): void => this.showToast(m)
          })
        } else if (this.opened.text) {
          ReaderContent({
            session: this.session, settings: this.store.settings, barsVisible: this.barsVisible,
            topPadVp: this.store.statusBarVp + PAGE_TOP_VP, bottomPadVp: this.store.navBarVp + FOOTER_VP,
            onToggleBars: (): void => this.toggleBars(),
            onViewport: (first: boolean): void => this.onViewport(first),
            onSearch: (q: string): void => {
              this.pendingQuery = q;
              this.sheet = 'search';
              this.sheetOpen = true;
            },
            onToast: (m: string): void => this.showToast(m)
          })
        }
      }
      // 打开中 / 要密码 / 打不开：盖在内容层上面的提示层
      if (!this.opened || this.status !== 'ready') {
        Column({ space: 14 }) {
          if (this.status === 'loading') {
            LoadingProgress().width(40).height(40).color(this.theme.sub)
            Text('正在打开…').fontSize(14).fontColor(this.theme.sub)
          } else if (this.status === 'password') {
            Text('这本 PDF 需要打开密码')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme.ink)
            TextInput({ text: this.password, placeholder: '输入密码' })
              .type(InputType.Password)
              .width('76%')
              .height(42)
              .onChange((v: string): void => {
                this.password = v;
              })
              .onSubmit((): void => {
                this.openBook();
              })
            Button('解锁')
              .height(40)
              .width(160)
              .fontSize(14)
              .fontColor(Color.White)
              .backgroundColor(this.theme.dark ? '#3B6FD9' : '#2563EB')
              .onClick(() => this.openBook())
          } else {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
              .fontSize(40)
              .fontColor([this.theme.sub])
            Text(this.error || '无法打开这本书')
              .fontSize(14)
              .lineHeight(21)
              .fontColor(this.theme.sub)
              .textAlign(TextAlign.Center)
              .width('82%')
            Button('返回书架')
              .height(40)
              .width(160)
              .fontSize(14)
              .fontColor(this.theme.ink)
              .backgroundColor(this.theme.bar)
              .onClick(() => this.exit())
          }
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.theme.paper)
      }

      // 常驻页脚：章节 · 进度（时间已经在系统状态栏，不重复）
      if (this.status === 'ready') {
        Column() {
          Row() {
            Text(this.footerLeft())
              .fontSize(12)
              .fontColor(this.theme.sub)
              .maxLines(1)
          }
          .width('100%')
          .height(FOOTER_VP)
          .padding({ left: Math.max(16, this.store.settings.marginHVp), right: Math.max(16, this.store.settings.marginHVp) })
          .alignItems(VerticalAlign.Center)
        }
        .width('100%')
        .padding({ bottom: this.store.navBarVp })
        .backgroundColor(this.theme.paper)
        .position({ x: 0, y: this.bottomY() })
        .translate({ y: '-100%' })
      }

      // 顶栏
      if (this.barsVisible && this.status === 'ready') {
        Column() {
          this.topBar()
        }
        .width('100%')
        .padding({ top: this.store.statusBarVp })
        .transition(TransitionEffect.translate({ y: -80 }).animation({ duration: 180, curve: Curve.EaseOut }))
      }
      // 底栏
      if (this.barsVisible && this.status === 'ready') {
        Column() {
          this.bottomBar()
        }
        .width('100%')
        .position({ x: 0, y: this.bottomY() })
        .translate({ y: '-100%' })
        .transition(TransitionEffect.translate({ y: 180 }).animation({ duration: 180, curve: Curve.EaseOut }))
      }

      // 阅读器面板：自绘遮罩 + 底部卡片。
      // 不用 bindSheet：系统 Sheet 关闭后偶发留下透明遮罩吞掉触摸，阅读页会变得不可点。
      if (this.sheetOpen) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('#66000000')
          .zIndex(20)
          .onClick((): void => this.closeSheet())
        Column() {
          this.sheetBody()
        }
        .width('100%')
        .height(this.panelHeight())
        .position({ x: 0, y: this.bottomY() - this.panelHeight() })
        .backgroundColor(this.theme.bar)
        .borderRadius({ topLeft: 18, topRight: 18 })
        .clip(true)
        .zIndex(21)
        .transition(TransitionEffect.move(TransitionEdge.BOTTOM).animation({ duration: 200, curve: Curve.EaseOut }))
      }

      if (this.toast) {
        Text(this.toast)
          .fontSize(13)
          .fontColor(this.theme.dark ? '#0D0F14' : '#FFFFFF')
          .backgroundColor(this.theme.dark ? '#C8CDD6' : '#1A1D24')
          .padding({ left: 16, right: 16, top: 9, bottom: 9 })
          .borderRadius(10)
          .position({ x: this.store.windowWidthVp / 2, y: this.bottomY() - 150 })
          .translate({ x: '-50%' })
          .zIndex(30)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme.paper)
    .onAreaChange((_o: Area, n: Area): void => {
      const h = Number(n.height);
      if (h > 0 && h !== this.viewH) this.viewH = h;
    })
    .focusable(true)
    .defaultFocus(true)
    .onKeyEvent((event: KeyEvent): void => this.handleKey(event))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }
}
