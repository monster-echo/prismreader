import { Colors } from '../common/Colors';
import { pdfService, pdfViewManager, PdfView } from '@kit.PDFKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PdfBook, PdfCrop, PdfOutlineItem } from '../book/PdfBook';
import { ReaderTheme } from '../common/Types';
import { Chip, SheetHeader, ThemeSlider } from '../reader/ReaderSheets';
import { ReaderThemes } from '../reader/ReaderThemes';

const TAG = 'PrismPdfView';
/** 夜间反色：按亮度阈值把白底映射为深色、黑字映射为浅灰（SDK 26 的按亮度映射版 invert）。 */
const NIGHT_INVERT: InvertOptions = { low: 0.055, high: 0.8, threshold: 0.5, thresholdRange: 0.2 };

function log(msg: string, e?: Object): void {
  if (e) {
    hilog.warn(0x0001, TAG, '%{public}s %{public}s', msg, e instanceof Error ? e.message : JSON.stringify(e));
  } else {
    hilog.info(0x0001, TAG, '%{public}s', msg);
  }
}

/**
 * PDF 阅读层：基于鸿蒙官方原生 PdfView（@kit.PDFKit），原生 60/120fps 惯性滚动、
 * 后台异步瓦片渲染、跨页连续缩放与手势；外加智能切白边（computeCrop + setPageZoom + 锁定横向漂移）、
 * 夜间反色、原生全文搜索高亮；单击呼出/收起工具栏，双击 2× 缩放/还原（无点击翻页与翻页音效）。
 */
@ComponentV2
export struct PdfContent {
  @Param @Require pdf: PdfBook;
  @Param @Require theme: ReaderTheme;
  @Param topPadVp: number = 44;
  @Param bottomPadVp: number = 92;
  @Param barsVisible: boolean = false;
  @Param night: boolean = false;
  @Param crop: boolean = false;
  @Param fitWidth: boolean = true;
  @Param horizontal: boolean = false;
  @Param jumpTo: number = -1;
  @Param query: string = '';
  @Param turnTick: number = 0;
  @Param turnDir: number = 1;
  @Param onToggleBars: () => void = () => {};
  @Param onPage: (page: number) => void = () => {};
  @Param onToast: (msg: string) => void = () => {};

  @Local viewW: number = 0;
  @Local viewH: number = 0;
  @Local current: number = 0;
  @Local loading: boolean = true;
  @Local searching: boolean = false;
  @Local hitTotal: number = 0;
  @Local hitIndex: number = 0;

  private controller: pdfViewManager.PdfController = new pdfViewManager.PdfController();
  private docLoaded: boolean = false;
  private lastJump: number = -1;
  private lastQuery: string = '';
  private pendingJumpPage: number = -1;
  private cropToken: number = 0;
  private baseZoom: number = 0;
  private doubleTappedZoomed: boolean = false;
  private touchDownX: number = 0;
  private touchDownY: number = 0;
  private touchDownAt: number = 0;
  private touchMoved: boolean = false;
  private touchMulti: boolean = false;
  private lastTapAt: number = 0;
  private lastTapX: number = 0;
  private lastTapY: number = 0;
  private singleTapTimer: number = -1;

  aboutToAppear(): void {
    const initPage = this.clampPage(this.jumpTo >= 0 ? this.jumpTo : 0);
    this.current = initPage;
    this.lastJump = initPage;
    this.controller.registerPageChangedListener((pageIndex: number): void => {
      this.onNativePageChanged(pageIndex);
    });
    this.controller.registerImageSelectedListener((param: pdfViewManager.ImageSelectedParam): void => {
      const hasBuf = !!(param && param.buffer && param.buffer.byteLength > 0);
      log(`imageSelected hasBuf=${hasBuf}`);
      if (hasBuf && this.docLoaded) {
        try {
          const z = this.controller.getPageZoom();
          const fit = this.controller.getPageFit();
          if (z > 0.05) {
            this.controller.setPageFit(pdfService.PageFit.FIT_NONE);
            this.controller.setPageZoom(z === 1 ? 1.001 : z);
            if (z === 1) {
              this.controller.setPageZoom(1);
            }
            if (fit !== pdfService.PageFit.FIT_NONE && !this.doubleTappedZoomed && !this.crop) {
              this.controller.setPageFit(fit);
            }
          }
        } catch (_e) {
          // ignore
        }
      }
    });
    this.loadNativeDocument(initPage);
  }

  aboutToDisappear(): void {
    this.cropToken++;
    if (this.singleTapTimer >= 0) {
      clearTimeout(this.singleTapTimer);
      this.singleTapTimer = -1;
    }
    if (this.docLoaded) {
      this.docLoaded = false;
      try {
        this.controller.releaseDocument();
      } catch (e) {
        log('releaseDocument failed', e as Object);
      }
    }
  }

  private clampPage(page: number): number {
    const maxPage = Math.max(0, this.pdf.pageCount - 1);
    return Math.max(0, Math.min(maxPage, page));
  }

  private async loadNativeDocument(initPage: number): Promise<void> {
    if (!this.pdf.filePath) {
      this.loading = false;
      this.onToast('PDF 文件路径无效');
      return;
    }
    try {
      const res = await this.controller.loadDocument(
        this.pdf.filePath,
        this.pdf.filePassword || '',
        initPage
      );
      if (res !== pdfService.ParseResult.PARSE_SUCCESS) {
        log(`PdfView loadDocument failed: ${res}`);
        this.loading = false;
        this.onToast(`PDF 打开失败（${res}）`);
        return;
      }
      this.docLoaded = true;
      this.loading = false;
      this.pendingJumpPage = initPage;
      this.applyDisplayMode();
      // 等待原生 PdfView 完成首帧视口测量后再确认一次适应模式与初始页码
      setTimeout((): void => {
        if (!this.docLoaded) return;
        this.applyDisplayMode();
        if (initPage > 0 && this.controller.getPageIndex() !== initPage) {
          try {
            this.controller.goToPage(initPage);
          } catch (_e) {
            // ignore
          }
        }
        if (this.crop) {
          this.applyCropZoom(initPage);
        }
        try {
          const z = this.controller.getPageZoom();
          if (z > 0.05) {
            this.baseZoom = z;
          }
          log(`PdfView ready: page=${this.controller.getPageIndex()}, fit=${this.controller.getPageFit()}, zoom=${z.toFixed(2)}`);
        } catch (_e) {
          // ignore
        }
      }, 100);
      if (this.query && this.query.trim()) {
        this.runSearch(this.query.trim());
      }
    } catch (e) {
      log('PdfView loadDocument exception', e as Object);
      this.loading = false;
      this.onToast('PDF 打开失败');
    }
  }

  // ------------------------------------------------------------------ 显示模式 & 智能切白边

  private targetPageFit(): pdfService.PageFit {
    if (this.horizontal) {
      return pdfService.PageFit.FIT_PAGE;
    }
    return this.fitWidth ? pdfService.PageFit.FIT_WIDTH : pdfService.PageFit.FIT_PAGE;
  }

  private applyDisplayMode(): void {
    if (!this.docLoaded) return;
    try {
      this.controller.setPageContinuous(!this.horizontal);
      try {
        this.controller.setDisplayDirection(
          this.horizontal
            ? pdfViewManager.DisplayDirection.HORIZONTAL
            : pdfViewManager.DisplayDirection.VERTICAL
        );
      } catch (_e) {
        // API < 20 忽略
      }
      this.controller.setPageFit(this.targetPageFit());
      if (this.crop && !this.horizontal) {
        this.applyCropZoom(this.current);
      } else {
        this.controller.enablePageDrag(true, true);
      }
    } catch (e) {
      log('applyDisplayMode failed', e as Object);
    }
  }

  /**
   * 智能切白边：用 PdfBook.computeCrop 测出正文包围盒，计算去白边所需的放大倍率，
   * 在 PdfView 里自动放大并锁定横向拖动，让正文刚好顶满屏幕且下滑绝不左右飘移。
   */
  private async applyCropZoom(page: number): Promise<void> {
    if (!this.docLoaded) return;
    const token = ++this.cropToken;
    if (!this.crop) {
      try {
        this.controller.enablePageDrag(true, true);
        this.controller.setPageFit(this.targetPageFit());
      } catch (e) {
        log('reset crop zoom failed', e as Object);
      }
      return;
    }
    const p = this.clampPage(page);
    const crop: PdfCrop | null = await this.pdf.computeCrop(p);
    if (token !== this.cropToken || !this.docLoaded || !this.crop) return;
    const pw = this.pdf.widths[p] || 595;
    if (!crop || crop.w <= 0 || crop.w >= pw * 0.96) {
      try {
        this.controller.enablePageDrag(true, true);
        this.controller.setPageFit(this.targetPageFit());
      } catch (_e) {
        // ignore
      }
      return;
    }
    const ratio = Math.max(1.0, Math.min(2.2, pw / crop.w));
    try {
      // 先切到适应宽度，等一帧读出基准缩放比，再按白边比例放大
      this.controller.setPageFit(pdfService.PageFit.FIT_WIDTH);
      setTimeout((): void => {
        if (token !== this.cropToken || !this.docLoaded || !this.crop) return;
        try {
          const baseZoom = this.controller.getPageZoom();
          const base = baseZoom > 0.05 ? baseZoom : 1;
          this.baseZoom = base;
          const targetZoom = Math.min(10, Math.max(0.1, base * ratio));
          this.controller.setPageFit(pdfService.PageFit.FIT_NONE);
          this.controller.setPageZoom(targetZoom);
          // 纵向模式下锁定横向拖动，避免切白边放大后下滑触发左右漂移
          this.controller.enablePageDrag(true, this.horizontal);
        } catch (e) {
          log('setPageZoom for crop failed', e as Object);
        }
      }, 60);
    } catch (e) {
      log('applyCropZoom failed', e as Object);
    }
  }

  // ------------------------------------------------------------------ 参数监听

  @Monitor('horizontal', 'fitWidth')
  onLayoutModeChanged(): void {
    this.applyDisplayMode();
  }

  @Monitor('crop')
  onCropChanged(): void {
    this.applyCropZoom(this.current);
  }

  @Monitor('query')
  onQuery(): void {
    const q = (this.query || '').trim();
    if (q === this.lastQuery) return;
    this.lastQuery = q;
    this.runSearch(q);
  }

  private runSearch(q: string): void {
    this.hitTotal = 0;
    this.hitIndex = 0;
    if (!this.docLoaded) return;
    if (!q) {
      this.searching = false;
      try {
        this.controller.clearSearch();
      } catch (_e) {
        // ignore
      }
      return;
    }
    this.searching = true;
    try {
      this.controller.searchKey(q, (total: number): void => {
        this.searching = false;
        this.hitTotal = total;
        this.hitIndex = 0;
        if (total <= 0) {
          this.onToast(`没有找到「${q}」`);
        } else {
          try {
            this.controller.setSearchIndex(0);
          } catch (_e) {
            // ignore
          }
        }
      });
    } catch (e) {
      this.searching = false;
      log('searchKey failed', e as Object);
    }
  }

  private stepSearch(delta: number): void {
    if (!this.docLoaded || this.hitTotal <= 0) return;
    const next = (this.hitIndex + delta + this.hitTotal) % this.hitTotal;
    this.hitIndex = next;
    try {
      this.controller.setSearchIndex(next);
    } catch (_e) {
      // ignore
    }
  }

  @Monitor('jumpTo')
  onJump(): void {
    if (this.jumpTo >= 0 && this.jumpTo !== this.lastJump) {
      this.jump(this.jumpTo);
    }
  }

  /** 键盘 / 音量键翻页：外部只递增 turnTick，翻页方向看 turnDir。 */
  @Monitor('turnTick')
  onTurnTick(): void {
    if (this.turnTick <= 0) return;
    this.jump(this.current + (this.turnDir >= 0 ? 1 : -1));
  }

  jump(page: number): void {
    const p = this.clampPage(page);
    this.lastJump = p;
    this.current = p;
    this.pendingJumpPage = p;
    if (this.docLoaded) {
      try {
        this.controller.goToPage(p);
      } catch (e) {
        log('goToPage failed', e as Object);
      }
    }
    this.onPage(p);
  }

  private onNativePageChanged(pageIndex: number): void {
    if (!this.docLoaded) return;
    const p = this.clampPage(pageIndex);
    if (this.pendingJumpPage >= 0) {
      if (p === this.pendingJumpPage) {
        this.pendingJumpPage = -1;
      }
      if (p !== this.current) {
        this.current = p;
        this.onPage(p);
      }
      return;
    }
    if (p !== this.current) {
      this.current = p;
      this.onPage(p);
    }
  }

  /** 双击缩放：在默认适应大小与 2 倍放大之间切换（不触发单击菜单）。 */
  private toggleDoubleTapZoom(): void {
    if (!this.docLoaded) return;
    try {
      const cur = this.controller.getPageZoom();
      const base = this.baseZoom > 0.05 ? this.baseZoom : (cur > 0.05 ? cur : 1);
      if (this.doubleTappedZoomed || cur > base * 1.25) {
        this.doubleTappedZoomed = false;
        if (this.crop && !this.horizontal) {
          this.applyCropZoom(this.current);
        } else {
          this.controller.enablePageDrag(true, true);
          this.controller.setPageFit(this.targetPageFit());
        }
        log(`double-tap reset zoom (base=${base.toFixed(2)})`);
      } else {
        if (this.baseZoom <= 0.05 && cur > 0.05) {
          this.baseZoom = cur;
        }
        this.doubleTappedZoomed = true;
        const target = Math.min(10, Math.max(0.1, base * 2.0));
        this.controller.setPageFit(pdfService.PageFit.FIT_NONE);
        this.controller.setPageZoom(target);
        this.controller.enablePageDrag(true, true);
        // 部分版本 setPageFit(FIT_NONE) 需要一帧生效，补一次 setPageZoom 确保缩放落地
        setTimeout((): void => {
          if (!this.docLoaded || !this.doubleTappedZoomed) return;
          try {
            const actual = this.controller.getPageZoom();
            if (Math.abs(actual - target) > 0.08) {
              this.controller.setPageZoom(target);
            }
            log(`double-tap zoom verified: target=${target.toFixed(2)}, actual=${this.controller.getPageZoom().toFixed(2)}`);
          } catch (_e) {
            // ignore
          }
        }, 60);
        log(`double-tap zoom -> ${target.toFixed(2)} (base=${base.toFixed(2)})`);
      }
    } catch (e) {
      log('toggleDoubleTapZoom failed', e as Object);
    }
  }

  private handleSingleTap(): void {
    log(`singleTap toggleBars barsVisible=${this.barsVisible}`);
    this.onToggleBars();
  }

  /**
   * 旁路监听触摸事件来识别单击/双击，完全不拦截原生 PdfView 的滚动、惯性飞滑和双指缩放。
   * 双击会取消待触发的单击定时器，确保双击缩放绝不会弹出菜单。
   */
  private onContainerTouch(e: TouchEvent): void {
    if (e.touches.length > 1) {
      this.touchMulti = true;
      return;
    }
    const t = e.touches.length > 0 ? e.touches[0] : (e.changedTouches.length > 0 ? e.changedTouches[0] : null);
    if (!t) return;
    if (e.type === TouchType.Down) {
      this.touchDownX = t.x;
      this.touchDownY = t.y;
      this.touchDownAt = Date.now();
      this.touchMoved = false;
      this.touchMulti = false;
    } else if (e.type === TouchType.Move) {
      if (Math.hypot(t.x - this.touchDownX, t.y - this.touchDownY) > 10) {
        this.touchMoved = true;
      }
    } else if (e.type === TouchType.Up) {
      const now = Date.now();
      if (this.touchMoved || this.touchMulti || this.touchDownAt <= 0 || now - this.touchDownAt > 280) {
        return;
      }
      const x = this.touchDownX;
      const y = this.touchDownY;
      if (this.lastTapAt > 0 && now - this.lastTapAt < 360 && Math.hypot(x - this.lastTapX, y - this.lastTapY) < 48) {
        if (this.singleTapTimer >= 0) {
          clearTimeout(this.singleTapTimer);
          this.singleTapTimer = -1;
        }
        this.lastTapAt = 0;
        this.toggleDoubleTapZoom();
      } else {
        this.lastTapAt = now;
        this.lastTapX = x;
        this.lastTapY = y;
        if (this.singleTapTimer >= 0) {
          clearTimeout(this.singleTapTimer);
        }
        this.singleTapTimer = setTimeout((): void => {
          this.singleTapTimer = -1;
          this.handleSingleTap();
        }, 300);
      }
    } else if (e.type === TouchType.Cancel) {
      this.touchMoved = true;
    }
  }

  // ------------------------------------------------------------------ 渲染

  build() {
    Stack({ alignContent: Alignment.Top }) {
      Column() {
        PdfView({
          controller: this.controller,
          pageLayout: pdfService.PageLayout.LAYOUT_SINGLE,
          isContinuous: !this.horizontal,
          showScroll: false,
          pageFit: this.targetPageFit()
        })
          .width('100%')
          .height('100%')
          .invert(this.night ? NIGHT_INVERT : 0)
      }
      .width('100%')
      .height('100%')
      .padding({ top: this.topPadVp, bottom: this.bottomPadVp })
      .priorityGesture(
        GestureGroup(GestureMode.Exclusive,
          TapGesture({ count: 2 }).tag('prismTap2').onAction((): void => {
            this.toggleDoubleTapZoom();
          }),
          TapGesture({ count: 1 }).tag('prismTap1').onAction((): void => {
            this.handleSingleTap();
          })
        )
      )

      if (this.loading) {
        Column() {
          LoadingProgress().width(36).height(36).color(this.theme.sub)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .hitTestBehavior(HitTestMode.Transparent)
      }

      if (this.searching) {
        Row({ space: 8 }) {
          LoadingProgress().width(18).height(18).color(this.theme.sub)
          Text('正在搜索…')
            .fontSize(12)
            .fontColor(this.theme.sub)
        }
        .padding({ left: 14, right: 14, top: 8, bottom: 8 })
        .borderRadius(16)
        .backgroundColor(this.night ? Colors.glassNight : Colors.glassWhite)
        .position({ x: 12, y: this.topPadVp + 12 })
      } else if (this.hitTotal > 0) {
        Row({ space: 6 }) {
          Text(`${this.hitIndex + 1} / ${this.hitTotal}`)
            .fontSize(12)
            .fontColor(this.theme.ink)
            .padding({ left: 6, right: 4 })
          Text('‹')
            .fontSize(18)
            .fontColor(this.theme.ink)
            .padding({ left: 8, right: 8, top: 2, bottom: 2 })
            .onClick((): void => this.stepSearch(-1))
          Text('›')
            .fontSize(18)
            .fontColor(this.theme.ink)
            .padding({ left: 8, right: 8, top: 2, bottom: 2 })
            .onClick((): void => this.stepSearch(1))
        }
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .borderRadius(16)
        .backgroundColor(this.night ? Colors.glassNight : Colors.glassWhite)
        .position({ x: 12, y: this.topPadVp + 12 })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.night ? Colors.nightPaper : this.theme.paper)
    .onAreaChange((_o: Area, n: Area): void => {
      const w = Number(n.width);
      const h = Number(n.height);
      if (w > 0 && h > 0 && (w !== this.viewW || h !== this.viewH)) {
        this.viewW = w;
        this.viewH = h;
      }
    })
  }
}

// ------------------------------------------------------------------ PDF 面板

@ComponentV2
export struct PdfSheets {
  @Param @Require pdf: PdfBook;
  @Param @Require theme: ReaderTheme;
  /** outline | pdfProgress | pdfSearch */
  @Param kind: string = 'outline';
  @Param page: number = 0;
  @Param fitWidth: boolean = true;
  @Param onJump: (page: number) => void = () => {};
  @Param onSearch: (query: string) => void = () => {};
  @Param onFitWidth: (on: boolean) => void = () => {};
  @Param onClose: () => void = () => {};

  @Local query: string = '';

  build() {
    Column() {
      if (this.kind === 'outline') {
        SheetHeader({ theme: this.theme, title: '大纲', onClose: () => this.onClose() })
        if (this.pdf.outline.length === 0) {
          Column({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.list_bullet'))
              .fontSize(32)
              .fontColor([this.theme.sub])
            Text('这本 PDF 没有书签大纲')
              .fontSize(13)
              .fontColor(this.theme.sub)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          List() {
            ForEach(this.pdf.outline, (o: PdfOutlineItem, i: number) => {
              ListItem() {
                Text(o.title)
                  .fontSize(o.level === 0 ? 15 : 13)
                  .fontColor(o.page === this.page ? ReaderThemes.accent(this.theme) : this.theme.ink)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                  .padding({ left: 16 + o.level * 16, right: 20, top: 11, bottom: 11 })
                  .onClick(() => {
                    if (o.page >= 0) {
                      this.onJump(o.page);
                    }
                  })
              }
            }, (o: PdfOutlineItem, i: number): string => `${i}_${o.page}_${o.title}`)
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(BarState.Off)
        }
      } else if (this.kind === 'pdfProgress') {
        Column({ space: 4 }) {
          SheetHeader({ theme: this.theme, title: '页码', onClose: () => this.onClose() })
          SheetLabelBox({ theme: this.theme, text: '当前', value: `第 ${this.page + 1} / ${this.pdf.pageCount} 页` })
          ThemeSlider({
            theme: this.theme, value: this.page, min: 0, max: Math.max(1, this.pdf.pageCount - 1), step: 1,
            onChange: (v: number): void => {
              this.pending = Math.round(v);
            }
          })
          SheetLabelBox({ theme: this.theme, text: '显示', value: this.fitWidth ? '适应宽度' : '整页适应' })
          Row({ space: 8 }) {
            Chip({ theme: this.theme, label: '适应宽度', selected: this.fitWidth, onTap: (): void => this.onFitWidth(true) })
            Chip({ theme: this.theme, label: '整页适应', selected: !this.fitWidth, onTap: (): void => this.onFitWidth(false) })
          }
          .width('100%')
          .padding({ top: 8, bottom: 28 })
        }
        .width('100%')
        .backgroundColor(this.theme.bar)
        .onDisAppear((): void => {
          if (this.pending >= 0) {
            this.onJump(this.pending);
            this.pending = -1;
          }
        })
      } else {
        Column() {
          SheetHeader({ theme: this.theme, title: '搜索 PDF', onClose: () => this.onClose() })
          Row({ space: 8 }) {
            TextInput({ text: this.query, placeholder: '搜索这本 PDF 里的文字' })
              .fontSize(15)
              .height(40)
              .layoutWeight(1)
              .backgroundColor(this.theme.paper)
              .fontColor(this.theme.ink)
              .placeholderColor(this.theme.sub)
              .onChange((v: string): void => {
                this.query = v;
              })
            Button('搜索')
              .height(40)
              .fontSize(14)
              .fontColor(this.theme.paper)
              .backgroundColor(ReaderThemes.accent(this.theme))
              .borderRadius(10)
              .onClick((): void => {
                if (this.query.trim()) {
                  this.onSearch(this.query.trim());
                }
              })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 6, bottom: 12 })

        }
        .width('100%')
        .height('100%')
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme.bar)
  }

  @Local pending: number = -1;
}

@ComponentV2
export struct SheetLabelBox {
  @Param @Require theme: ReaderTheme;
  @Param text: string = '';
  @Param value: string = '';

  build() {
    Row() {
      Text(this.text)
        .fontSize(13)
        .fontColor(this.theme.sub)
      Blank()
      Text(this.value)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.theme.ink)
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 8, bottom: 2 })
  }
}
