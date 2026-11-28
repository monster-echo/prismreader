import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { PdfBook, PdfCrop, PdfHit, PdfHitRect, PdfOutlineItem } from '../book/PdfBook';
import { ReaderTheme } from '../common/Types';
import { Chip, SheetHeader, ThemeSlider } from '../reader/ReaderSheets';
import { ReaderThemes } from '../reader/ReaderThemes';

const TAG = 'PrismPdfView';
/** 夜间反色：按亮度阈值把白底映射为深色、黑字映射为浅灰（SDK 26 的按亮度映射版 invert）。 */
const NIGHT_INVERT: InvertOptions = { low: 0.055, high: 0.8, threshold: 0.5, thresholdRange: 0.2 };
/** 单页位图最长边的像素上限（放大后重渲染也不超过它，避免内存爆掉）。 */
const MAX_RENDER_PX = 2200;
/** 位图缓存页数。 */
const MAX_BITMAPS = 5;

function log(msg: string, e?: Object): void {
  if (e) {
    hilog.warn(0x0001, TAG, '%{public}s %{public}s', msg, e instanceof Error ? e.message : JSON.stringify(e));
  } else {
    hilog.info(0x0001, TAG, '%{public}s', msg);
  }
}

/** 某一页的显示几何：按当前模式算出来的宽高（vp）与缩放系数（点 → vp）。 */
interface PageBox {
  width: number;
  height: number;
  /** PDF 点 → 屏幕 vp */
  scale: number;
  crop: PdfCrop | null;
}

class PdfPageSource implements IDataSource {
  private count: number = 0;
  private listeners: DataChangeListener[] = [];
  private version: number = 0;

  set(n: number): void {
    this.count = n;
    this.version++;
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }

  reload(): void {
    this.version++;
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }

  key(index: number): string {
    return `${this.version}:${index}`;
  }

  totalCount(): number {
    return this.count;
  }

  getData(index: number): number {
    return index;
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const at = this.listeners.indexOf(listener);
    if (at >= 0) this.listeners.splice(at, 1);
  }
}

/**
 * PDF 阅读层：纵向连续滚动或横向翻页；双指缩放、双击放大；夜间反色、智能切白边；搜索结果高亮。
 * 页面位图按需渲染（单页约 10~25ms），相邻页预渲染，LRU 缓存。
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
  @Local hits: Map<number, PdfHitRect[]> = new Map();
  @Local searching: boolean = false;
  @Local hitTotal: number = 0;
  @Local hitPage: number = -1;

  private source: PdfPageSource = new PdfPageSource();
  private bitmaps: Map<string, image.PixelMap> = new Map();
  private order: string[] = [];
  private density: number = 1;
  private swiperController: SwiperController = new SwiperController();
  private lastJump: number = -1;
  private realigned: boolean = false;
  private lastQuery: string = '';

  aboutToAppear(): void {
    this.density = this.getUIContext().vp2px(1);
    this.source.set(this.pdf.pageCount);
    // 等内容区量好尺寸再定位到上次的页码
    setTimeout((): void => {
      if (this.lastJump < 0 && this.viewW > 0) {
        this.jump(this.jumpTo >= 0 ? this.jumpTo : 0);
      }
    }, 60);
  }

  aboutToDisappear(): void {
    this.bitmaps.forEach((pm: image.PixelMap): void => {
      pm.release().catch((): void => {});
    });
    this.bitmaps.clear();
  }

  // ------------------------------------------------------------------ 几何 / 渲染

  private areaW(): number {
    return this.viewW;
  }

  private areaH(): number {
    return Math.max(160, this.viewH - this.topPadVp - this.bottomPadVp);
  }

  private cropFor(page: number): PdfCrop | null {
    if (!this.crop) return null;
    return this.pdf.cropOf(page);
  }

  /** 这一页在屏幕上的尺寸（未缩放）。 */
  boxFor(page: number): PageBox {
    const crop = this.cropFor(page);
    const pw = crop ? crop.w : this.pdf.widths[page];
    const ph = crop ? crop.h : this.pdf.heights[page];
    const useWidth = this.fitWidth && !this.horizontal;
    const scale = useWidth ? this.areaW() / pw : Math.min(this.areaW() / pw, this.areaH() / ph);
    const box: PageBox = { width: pw * scale, height: ph * scale, scale: scale, crop: crop };
    return box;
  }

  /** 渲染（或取缓存）。resScale 是放大后的清晰度倍数。 */
  bitmap(page: number, resScale: number): image.PixelMap | null {
    const rs = Math.min(3, Math.max(1, resScale));
    const key = `${page}:${this.night ? 'n' : 'd'}:${this.crop ? 'c' : 'f'}:${rs.toFixed(1)}`;
    const hit = this.bitmaps.get(key);
    if (hit) return hit;
    const box = this.boxFor(page);
    let w = Math.round(box.width * this.density * rs);
    let h = Math.round(box.height * this.density * rs);
    const longest = Math.max(w, h);
    // 超大扫描件（如 300dpi 古籍 PDF）单页解码会卡住系统 PDF 框架：
    // 降到 1000px 以内先出图，用户双指放大时再按需重画
    const cap = this.pdf.sizeBytes > 12 * 1024 * 1024 ? 540 : MAX_RENDER_PX;
    if (longest > cap) {
      w = Math.round(w * cap / longest);
      h = Math.round(h * cap / longest);
    }
    // 视口还没量出来时 box 是 0：此时渲染会缓存一张 1×1 的退化位图，永久变成白页
    if (w < 8 || h < 8) return null;
    const started = Date.now();
    const pm = this.pdf.render(page, Math.max(1, w), Math.max(1, h), box.crop);
    const cost = Date.now() - started;
    if (cost > 150) {
      log(`render page ${page} ${w}x${h} took ${cost}ms (file ${Math.round(this.pdf.sizeBytes / 1048576)}MB)`);
    }
    if (!pm) return null;
    this.bitmaps.set(key, pm);
    this.order.push(key);
    while (this.order.length > MAX_BITMAPS) {
      const old = this.order.shift() as string;
      const oldPm = this.bitmaps.get(old);
      if (oldPm) {
        oldPm.release().catch((): void => {});
      }
      this.bitmaps.delete(old);
    }
    return pm;
  }

  /** 打开了切白边：先算这一页的内容包围盒，算完重画。 */
  private async ensureCrop(page: number): Promise<void> {
    if (!this.crop || this.pdf.hasCropInfo(page)) return;
    await this.pdf.computeCrop(page);
    this.bitmaps.forEach((pm: image.PixelMap, key: string): void => {
      if (key.indexOf(`${page}:`) === 0) {
        pm.release().catch((): void => {});
        this.bitmaps.delete(key);
      }
    });
    this.source.reload();
  }

  // ------------------------------------------------------------------ 参数变化

  @Monitor('night', 'crop', 'fitWidth', 'horizontal', 'viewW', 'viewH')
  onDisplayChanged(): void {
    this.bitmaps.forEach((pm: image.PixelMap): void => {
      pm.release().catch((): void => {});
    });
    this.bitmaps.clear();
    this.order = [];
    this.source.reload();
  }

  @Monitor('query')
  async onQuery(): Promise<void> {
    const q = (this.query || '').trim();
    if (q === this.lastQuery) return;
    this.lastQuery = q;
    this.hits = new Map();
    this.hitTotal = 0;
    this.hitPage = -1;
    if (!q) return;
    this.searching = true;
    const list = await this.pdf.search(q);
    const map = new Map<number, PdfHitRect[]>();
    for (let i = 0; i < list.length; i++) {
      const h: PdfHit = list[i];
      const prev = map.get(h.page);
      if (prev) {
        map.set(h.page, prev.concat(h.rects));
      } else {
        map.set(h.page, h.rects.slice());
      }
    }
    this.hits = map;
    this.hitTotal = list.length;
    this.searching = false;
    // 跳到第一个命中页
    if (list.length > 0) {
      this.jump(list[0].page);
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

  /** 跳到某一页：横向用 Swiper，纵向用 List 的 scrollToIndex。 */
  jump(page: number): void {
    const p = Math.max(0, Math.min(this.pdf.pageCount - 1, page));
    this.lastJump = p;
    this.current = p;
    this.scroller.scrollToIndex(p, false, ScrollAlign.START);
    if (this.horizontal) {
      this.swiperController.changeIndex(p, false);
    }
    this.onPage(p);
  }

  private scroller: Scroller = new Scroller();

  private onVisible(first: number): void {
    if (first !== this.current) {
      this.current = first;
      this.onPage(first);
    }
    // 超大扫描件（>12MB）单页解码就要几百毫秒：只画当前页，不预渲染、不做切白边分析，
    // 否则主线程连续解码 4 页会被系统以 THREAD_BLOCK_6S 杀掉
    if (this.pdf.sizeBytes > 12 * 1024 * 1024) {
      this.bitmap(first, 1);
      return;
    }
    // 邻页预渲染 + 切白边分析
    for (let d = -1; d <= 2; d++) {
      const p = first + d;
      if (p >= 0 && p < this.pdf.pageCount) {
        this.bitmap(p, 1);
        this.ensureCrop(p).catch((e: Error): void => log('ensureCrop failed', e));
      }
    }
  }

  // ------------------------------------------------------------------ 渲染

  @Builder
  page(item: number) {
    PdfPageView({
      pdf: this.pdf, page: item, box: this.boxFor(item), night: this.night, density: this.density,
      rects: this.hits.get(item) || [], accent: ReaderThemes.accent(this.theme),
      render: (resScale: number): image.PixelMap | null => this.bitmap(item, resScale),
      onTap: (): void => this.onToggleBars()
    })
  }

  build() {
    Stack({ alignContent: Alignment.Top }) {
      // 视口没量出来之前不建 List：此时每页高度是 0，List 会认为 144 页都装得下而一次性全部构建，
      // 随后每页再各自渲染，既白页又拖死主线程
      if (this.viewW <= 0 || this.viewH <= 0) {
        Column() {
          LoadingProgress().width(36).height(36).color(this.theme.sub)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      } else if (this.horizontal) {
        Swiper(this.swiperController) {
          LazyForEach(this.source, (item: number) => {
            this.page(item)
          }, (item: number): string => this.source.key(item))
        }
        .width(this.areaW())
        .height(this.areaH())
        .indicator(false)
        .loop(false)
        .cachedCount(2)
        .curve(Curve.EaseOut)
        .onChange((index: number): void => this.onVisible(index))
        .margin({ top: this.topPadVp })
      } else {
        List({ scroller: this.scroller }) {
          LazyForEach(this.source, (item: number) => {
            ListItem() {
              this.page(item)
            }
          }, (item: number): string => this.source.key(item))
        }
        .width(this.areaW())
        .height(this.areaH())
        .cachedCount(3)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .onScrollIndex((first: number): void => this.onVisible(first))
        .margin({ top: this.topPadVp })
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
        .backgroundColor(this.night ? '#EE151822' : '#EEFFFFFF')
        .position({ x: 12, y: this.topPadVp + 12 })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.night ? '#0D0F14' : this.theme.paper)
    .onAreaChange((_o: Area, n: Area): void => {
      const w = Number(n.width);
      const h = Number(n.height);
      if (w > 0 && h > 0 && (w !== this.viewW || h !== this.viewH)) {
        this.viewW = w;
        this.viewH = h;
        if (!this.realigned) {
          this.realigned = true;
          // List 建好、页面有真实高度之后再定位，否则 scrollToIndex 落在空白处
          setTimeout((): void => {
            this.jump(this.jumpTo >= 0 ? this.jumpTo : 0);
          }, 0);
        }
      }
    })
  }
}

/** 单页：位图 + 搜索高亮 + 双指缩放 / 双击 / 拖动。 */
@ComponentV2
export struct PdfPageView {
  @Param @Require pdf: PdfBook;
  @Param page: number = 0;
  @Param @Require box: PageBox;
  @Param night: boolean = false;
  @Param density: number = 1;
  @Param rects: PdfHitRect[] = [];
  @Param accent: string = '#2563EB';
  @Param render: (resScale: number) => image.PixelMap | null = () => null;
  @Param onTap: () => void = () => {};

  @Local pm: image.PixelMap | null = null;
  @Local zoom: number = 1;
  @Local panX: number = 0;
  @Local panY: number = 0;
  @Local resScale: number = 1;
  private baseX: number = 0;
  private baseY: number = 0;
  private baseZoom: number = 1;

  aboutToAppear(): void {
    this.pm = this.render(1);
  }

  /** 首帧时父组件可能还没量出视口（box 为 0）：量出来之后必须重画，否则一直白页。 */
  @Monitor('box')
  onBoxChanged(): void {
    if (this.box.width > 2 && this.box.height > 2) {
      this.pm = this.render(this.resScale);
    }
  }

  private clampOffset(x: number, y: number): Pos {
    const maxX = Math.max(0, (this.box.width * this.zoom - this.box.width) / 2);
    const maxY = Math.max(0, (this.box.height * this.zoom - this.box.height) / 2);
    const p: Pos = { x: Math.max(-maxX, Math.min(maxX, x)), y: Math.max(-maxY, Math.min(maxY, y)) };
    return p;
  }

  private applyZoom(z: number): void {
    this.zoom = Math.max(1, Math.min(4, z));
    if (this.zoom <= 1.001) {
      this.zoom = 1;
      this.panX = 0;
      this.panY = 0;
    }
    // 放大后重新渲染更清晰的位图
    const want = Math.min(3, Math.max(1, Math.ceil(this.zoom)));
    if (this.resScale !== want) {
      this.resScale = want;
      this.pm = this.render(this.resScale);
    }
  }

  @Builder
  hitRect(r: PdfHitRect) {
    Column()
      .width(Math.max(6, (r.right - r.left) * this.box.scale))
      .height(Math.max(6, (r.bottom - r.top) * this.box.scale))
      .position({
        x: (r.left - (this.box.crop ? this.box.crop.x : 0)) * this.box.scale,
        y: (r.top - (this.box.crop ? this.box.crop.y : 0)) * this.box.scale
      })
      .backgroundColor(this.accent)
      .opacity(0.3)
      .borderRadius(2)
      .hitTestBehavior(HitTestMode.None)
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.pm) {
        Image(this.pm)
          .width(this.box.width)
          .height(this.box.height)
          .interpolation(ImageInterpolation.Medium)
          .draggable(false)
          .invert(this.night ? NIGHT_INVERT : 0)
      } else {
        Column()
          .width(this.box.width)
          .height(this.box.height)
          .backgroundColor(this.night ? '#151822' : '#FFFFFF')
      }
      if (this.rects.length > 0 && this.zoom < 1.5) {
        ForEach(this.rects, (r: PdfHitRect, i: number) => {
          this.hitRect(r)
        }, (r: PdfHitRect, i: number): string => `${i}_${r.top}_${r.left}`)
      }
    }
    .width(this.box.width)
    .height(this.box.height)
    .clip(true)
    .onAreaChange((_old: Area, area: Area): void => {
      // 视图量出真实尺寸后再画一次：首帧 box 为 0 时渲染会返回 null，之后没有别的时机补画
      if (!this.pm && Number(area.width) > 2 && Number(area.height) > 2) {
        this.pm = this.render(this.resScale);
      }
    })
    .scale({ x: this.zoom, y: this.zoom, centerX: '50%', centerY: '50%' })
    .translate({ x: this.panX, y: this.panY })
    .gesture(
      GestureGroup(GestureMode.Exclusive,
        TapGesture({ count: 2 }).onAction((): void => {
          this.applyZoom(this.zoom > 1 ? 1 : 2.5);
        }),
        TapGesture({ count: 1 }).onAction((): void => {
          if (this.zoom <= 1.001) {
            this.onTap();
          }
        }),
        PanGesture({ fingers: 1, distance: 4 })
          .onActionStart((): void => {
            this.baseX = this.panX;
            this.baseY = this.panY;
          })
          .onActionUpdate((e: GestureEvent): void => {
            if (this.zoom <= 1.001) return;
            const next = this.clampOffset(this.baseX + e.offsetX, this.baseY + e.offsetY);
            this.panX = next.x;
            this.panY = next.y;
          }),
        PinchGesture({ fingers: 2 })
          .onActionStart((): void => {
            this.baseZoom = this.zoom;
          })
          .onActionUpdate((e: GestureEvent): void => {
            this.applyZoom(this.baseZoom * e.scale);
          })
      )
    )
  }
}

interface Pos {
  x: number;
  y: number;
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
          Text('扫描版 PDF 没有文字层，搜不到内容。')
            .fontSize(12)
            .fontColor(this.theme.sub)
            .width('100%')
            .padding({ left: 16 })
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
