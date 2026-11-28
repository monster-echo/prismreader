import { image } from '@kit.ImageKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { vibrator } from '@kit.SensorServiceKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AnnotationColor, AnnotationRecord, cloneAnnotation } from '../book/Model';
import { sentenceRange } from '../book/Blocks';
import { ReaderSettings, ReaderTheme } from '../common/Types';
import { AppStore } from '../services/AppStore';
import { PageRef, ReaderSession } from './ReaderSession';
import { ReaderThemes } from './ReaderThemes';

const TAG = 'PrismContent';
/** 手指移动超过这个距离才认为是拖动翻页（vp）。 */
const DRAG_SLOP = 8;
const LONG_PRESS_MS = 480;

interface RectVp {
  left: number;
  top: number;
  right: number;
  bottom: number;
}

interface PosVp {
  x: number;
  y: number;
}

function log(msg: string, e?: Object): void {
  if (e) {
    hilog.warn(0x0001, TAG, '%{public}s %{public}s', msg, e instanceof Error ? e.message : JSON.stringify(e));
  } else {
    hilog.info(0x0001, TAG, '%{public}s', msg);
  }
}

/** 上下滚动模式 LazyForEach 的数据源：只有页序号。 */
class PageIndexes implements IDataSource {
  private count: number = 0;
  private listeners: DataChangeListener[] = [];

  setCount(n: number): void {
    if (n === this.count) return;
    this.count = n;
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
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

/** 翻页时某一层的变换：平移 / 沿左缘翻转 / 是否已翻过去。 */
interface LayerXform {
  show: boolean;
  x: number;
  angle: number;
  flip: boolean;
  shadow: boolean;
}

/**
 * 翻页几何。dragX 在 [−页宽, 0] 表示往后翻，[0, 页宽] 表示往前翻。
 * - 平移：两页一起动。
 * - 覆盖：往后翻时新页从右盖上来；往前翻时旧页向右滑开。
 * - 仿真：当前页沿左缘做带透视的翻转，翻过 90° 后隐藏，下面露出目标页。
 */
function layerXform(which: string, turning: string, mode: string, dragX: number, w: number): LayerXform {
  const t = w > 0 ? dragX / w : 0;
  const none: LayerXform = { show: true, x: 0, angle: 0, flip: false, shadow: false };
  if (which === 'cur') {
    if (turning === 'none') return none;
    if (mode === 'slide') return { show: true, x: dragX, angle: 0, flip: false, shadow: false };
    if (mode === 'cover') {
      return { show: true, x: turning === 'prev' ? dragX : 0, angle: 0, flip: false, shadow: turning === 'prev' };
    }
    const angle = turning === 'next' ? t * 180 : 0;
    return { show: Math.abs(angle) < 90, x: 0, angle: angle, flip: true, shadow: turning === 'next' };
  }
  if (turning === 'none') return { show: false, x: 0, angle: 0, flip: false, shadow: false };
  if (mode === 'slide') {
    return { show: true, x: turning === 'next' ? w + dragX : dragX - w, angle: 0, flip: false, shadow: false };
  }
  if (mode === 'cover') {
    return { show: true, x: turning === 'next' ? w + dragX : 0, angle: 0, flip: false, shadow: turning === 'next' };
  }
  const angle = turning === 'prev' ? -180 + t * 180 : 0;
  return { show: Math.abs(angle) < 90, x: 0, angle: angle, flip: true, shadow: turning === 'prev' };
}

/** 哪一层画在上面：覆盖模式往前翻时旧页在上，其余情况新页在上。 */
function topLayer(turning: string, mode: string): string {
  if (turning === 'none') return 'cur';
  if (mode === 'cover' && turning === 'prev') return 'cur';
  if (mode === 'curl' && turning === 'next') return 'cur';
  return 'other';
}

/**
 * 阅读内容层：显示当前页位图，处理翻页手势 / 触控分区 / 长按选词 / 划线把手。
 * 上下工具栏、底部面板都在上层（ReaderPage），这一层只管「纸面」。
 */
@ComponentV2
export struct ReaderContent {
  @Param @Require session: ReaderSession;
  @Param settings: ReaderSettings = new ReaderSettings();
  @Param barsVisible: boolean = false;
  /** 状态栏 + 顶栏高度（vp），正文从这下面开始 */
  @Param topPadVp: number = 44;
  /** 底栏 + 导航条高度（vp） */
  @Param bottomPadVp: number = 56;
  @Param onToggleBars: () => void = () => {};
  @Param onSearch: (query: string) => void = () => {};
  @Param onToast: (msg: string) => void = () => {};
  /** 视口尺寸就绪 / 变化：会话需要（重新）排版 */
  @Param onViewport: (first: boolean) => void = () => {};

  @Local store: AppStore = AppStore.getInstance();
  @Local cur: image.PixelMap | null = null;
  @Local right: image.PixelMap | null = null;
  @Local other: image.PixelMap | null = null;
  @Local turning: string = 'none';
  @Local dragX: number = 0;
  @Local viewW: number = 0;
  @Local viewH: number = 0;
  @Local cols: number = 1;
  @Local ready: boolean = false;
  // 选区
  @Local selActive: boolean = false;
  @Local selStart: number = 0;
  @Local selEnd: number = 0;
  @Local selChapter: number = 0;
  @Local selRects: RectVp[] = [];
  @Local handleA: PosVp = { x: -100, y: -100 };
  @Local handleB: PosVp = { x: -100, y: -100 };
  @Local selAbove: boolean = true;
  // 已有划线被点中
  @Local editing: AnnotationRecord | null = null;
  @Local noteDraft: string = '';
  @Local noteEditing: boolean = false;

  private overlayCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private density: number = 1;
  private scrollSource: PageIndexes = new PageIndexes();
  private touchStartX: number = 0;
  private touchStartY: number = 0;
  private touchStartAt: number = 0;
  private dragging: boolean = false;
  private ignoreTouch: boolean = false;
  private longPressTimer: number = -1;
  private settleTimer: number = -1;
  private handleBase: PosVp = { x: 0, y: 0 };
  private overlayReady: boolean = false;

  aboutToAppear(): void {
    this.density = this.getUIContext().vp2px(1);
  }

  aboutToDisappear(): void {
    this.clearLongPress();
    if (this.settleTimer >= 0) {
      clearTimeout(this.settleTimer);
    }
  }

  private clearLongPress(): void {
    if (this.longPressTimer >= 0) {
      clearTimeout(this.longPressTimer);
      this.longPressTimer = -1;
    }
  }

  /** 单页 / 对开的总宽度上限：桌面窗口再宽，一行也不该长到 80 个字。 */
  private contentW(): number {
    return this.cols > 1 ? Math.min(this.viewW, 1200) : Math.min(this.viewW, 760);
  }

  /** 正文页面区域（vp）。 */
  private pageW(): number {
    return this.cols > 1 ? (this.contentW() - 32) / 2 : this.contentW();
  }

  /** 页面整体在窗口里的左偏移（宽屏时把书页居中）。 */
  private pageLeft(): number {
    return Math.max(0, (this.viewW - this.contentW()) / 2);
  }

  private pageH(): number {
    return Math.max(120, this.viewH - this.topPadVp - this.bottomPadVp);
  }

  private mode(): string {
    return this.settings.pageMode;
  }

  private theme(): ReaderTheme {
    return this.session.getTheme();
  }

  // ------------------------------------------------------------------ 视口

  /** 上下页边距（px）：跟着「页边距」滑杆走，取左右边距的 0.7 倍；上下滚动模式不留，页与页无缝衔接。 */
  private marginVPx(): number {
    return this.mode() === 'scroll' ? 0 : Math.round(this.settings.marginHVp * 0.7 * this.density);
  }

  private applyViewport(): void {
    if (this.viewW <= 0 || this.viewH <= 0) return;
    const landscape = this.viewW > this.viewH;
    this.cols = this.settings.twoPage && landscape && this.viewW >= 600 && this.mode() !== 'scroll' ? 2 : 1;
    const mh = this.settings.marginHVp * this.density;
    const mv = this.marginVPx();
    // 会话里的视口是「正文内容区」；位图 = 内容区 + 四周页边距
    const wpx = Math.max(120, Math.round(this.pageW() * this.density) - 2 * mh);
    const hpx = Math.max(120, Math.round(this.pageH() * this.density) - 2 * mv);
    this.session.setViewport({ width: wpx, height: hpx, marginH: mh, marginV: mv });
    this.session.setContinuous(this.mode() === 'scroll');
  }

  private handleAreaChange(_o: Area, next: Area): void {
    const w = Number(next.width);
    const h = Number(next.height);
    if (w <= 0 || h <= 0 || (w === this.viewW && h === this.viewH)) return;
    const first = this.viewW <= 0;
    this.viewW = w;
    this.viewH = h;
    this.applyViewport();
    this.onViewport(first);
  }

  /** 页面标识变了（翻页 / 重排）：重新取位图。 */
  @Monitor('session.pageKey')
  onPageKey(): void {
    this.reloadPages();
    if (this.settleTimer >= 0) {
      // 跨页提交后新页已经到位：撤掉翻页动画层
      clearTimeout(this.settleTimer);
      this.settleTimer = -1;
      this.turning = 'none';
      this.dragX = 0;
      this.other = null;
    }
    this.selActive = false;
    this.selRects = [];
  }

  @Monitor('settings.marginHVp', 'settings.twoPage', 'settings.pageMode')
  onLayoutSetting(): void {
    this.applyViewport();
    this.onViewport(false);
  }

  private reloadPages(): void {
    const s = this.session;
    if (s.status !== 'ready') {
      this.cur = null;
      this.right = null;
      this.ready = false;
      return;
    }
    this.ready = true;
    if (this.mode() === 'scroll') {
      this.cur = null;
      this.right = null;
      this.scrollSource.setCount(s.pageCount);
      return;
    }
    this.cur = s.bitmap({ chapter: s.chapterIndex, page: s.pageIndex });
    if (this.cols > 1 && s.pageIndex + 1 < s.pageCount) {
      this.right = s.bitmap({ chapter: s.chapterIndex, page: s.pageIndex + 1 });
    } else {
      this.right = null;
    }
  }

  // ------------------------------------------------------------------ 翻页

  private stepSize(): number {
    return this.cols > 1 ? 2 : 1;
  }

  private beginTurn(dx: number): void {
    // 双页对开不做跟手翻页（两页一起动太重），只响应轻点
    if (this.cols > 1) return;
    const dir = dx < 0 ? 'next' : 'prev';
    const ref = this.session.relativeRef(dir === 'next' ? 1 : -1);
    if (!ref) return;
    const pm = this.session.bitmap(ref);
    if (!pm) return;
    this.other = pm;
    this.turning = dir;
  }

  private dragMove(dx: number): void {
    if (this.turning === 'none') {
      if (Math.abs(dx) < DRAG_SLOP) return;
      this.beginTurn(dx);
      if (this.turning === 'none') return;
    }
    const w = this.pageW();
    if (this.turning === 'next') {
      this.dragX = Math.max(-w, Math.min(0, dx));
    } else {
      this.dragX = Math.max(0, Math.min(w, dx));
    }
  }

  private cancelTurn(): void {
    this.getUIContext().animateTo({ duration: 160, curve: Curve.EaseOut }, (): void => {
      this.dragX = 0;
    });
    setTimeout((): void => {
      this.turning = 'none';
      this.other = null;
    }, 180);
  }

  private dragEnd(): void {
    if (this.turning === 'none') return;
    const w = this.pageW();
    const dir = this.turning;
    if (Math.abs(this.dragX) > w * 0.3) {
      this.getUIContext().animateTo({ duration: 200, curve: Curve.FastOutSlowIn }, (): void => {
        this.dragX = dir === 'next' ? -w : w;
      });
      // 动画结束后新页已经完全盖住旧页：提交翻页，等 pageKey 变化再撤层
      this.settleTimer = setTimeout((): void => {
        this.settleTimer = -1;
        this.session.step(dir === 'next' ? 1 : -1).then((changed: boolean): void => {
          if (!changed) {
            this.cancelTurn();
          }
        }).catch((e: Error): void => {
          log('step failed', e);
          this.turning = 'none';
          this.dragX = 0;
          this.other = null;
        });
      }, 210);
    } else {
      this.cancelTurn();
    }
  }

  private async turnBy(delta: number): Promise<void> {
    if (this.turning !== 'none') return;
    const changed = await this.session.step(delta * this.stepSize());
    if (!changed) {
      this.onToast(delta > 0 ? '已经是最后一页了' : '已经是第一页了');
    }
  }

  // ------------------------------------------------------------------ 触控

  private nearHandle(xVp: number, yVp: number): boolean {
    if (!this.selActive) return false;
    const da = Math.hypot(xVp - this.handleA.x, yVp - this.handleA.y);
    const db = Math.hypot(xVp - this.handleB.x, yVp - this.handleB.y);
    return da < 34 || db < 34;
  }

  private handleTouch(event: TouchEvent): void {
    const t = event.touches.length > 0 ? event.touches[0] : null;
    const x = t ? t.x : this.touchStartX;
    const y = t ? t.y : this.touchStartY;
    if (event.type === TouchType.Down) {
      this.touchStartX = x;
      this.touchStartY = y;
      this.touchStartAt = Date.now();
      this.dragging = false;
      this.ignoreTouch = this.nearHandle(x, y);
      if (!this.ignoreTouch && this.turning === 'none' && !this.noteEditing) {
        this.clearLongPress();
        this.longPressTimer = setTimeout((): void => {
          this.longPressTimer = -1;
          if (!this.dragging) {
            this.startSelection(this.touchStartX, this.touchStartY);
          }
        }, LONG_PRESS_MS);
      }
    } else if (event.type === TouchType.Move) {
      if (this.ignoreTouch) return;
      const dx = x - this.touchStartX;
      const dy = y - this.touchStartY;
      if (!this.dragging && Math.hypot(dx, dy) > DRAG_SLOP) {
        this.dragging = true;
        this.clearLongPress();
      }
      if (this.dragging && this.mode() !== 'scroll' && Math.abs(dx) > Math.abs(dy) * 1.2) {
        this.dragMove(dx);
      }
    } else if (event.type === TouchType.Up) {
      this.clearLongPress();
      if (this.ignoreTouch) {
        this.ignoreTouch = false;
        return;
      }
      if (this.turning !== 'none') {
        if (this.dragging) {
          this.dragEnd();
        } else {
          this.cancelTurn();
        }
        return;
      }
      if (!this.dragging && Date.now() - this.touchStartAt < 400) {
        this.onTap(x, y);
      }
    } else if (event.type === TouchType.Cancel) {
      this.clearLongPress();
      if (this.turning !== 'none') {
        this.cancelTurn();
      }
    }
  }

  /** 轻点：左 1/3 上一页、右 1/3 下一页、中间呼出 / 收起工具栏。 */
  private onTap(xVp: number, yVp: number): void {
    if (this.noteEditing) return;
    if (this.selActive) {
      this.selActive = false;
      this.selRects = [];
      this.editing = null;
      return;
    }
    if (this.editing) {
      this.editing = null;
      return;
    }
    const w = this.viewW;
    if (this.barsVisible) {
      // 工具栏开着时，点正文只是收起工具栏，避免误翻页
      this.onToggleBars();
      return;
    }
    // 点在已有划线上：弹出编辑
    const s = this.session;
    const yPx = (yVp - this.topPadVp) * this.density - this.marginVPx();
    if (this.ready && yPx >= 0 && yPx <= this.pageH() * this.density) {
      let page = s.pageIndex;
      let localX = xVp - this.pageLeft();
      if (this.cols > 1 && localX > this.pageW() + 32) {
        page = s.pageIndex + 1;
        localX = localX - this.pageW() - 32;
      }
      const ref: PageRef = { chapter: s.chapterIndex, page: page };
      const offset = s.hitTest(localX * this.density, yPx, ref);
      if (offset >= 0) {
        const hit = s.annotationAt(offset, s.chapterIndex);
        if (hit) {
          this.editing = cloneAnnotation(hit);
          this.noteDraft = hit.noteText;
          return;
        }
      }
    }
    if (xVp < w / 3) {
      this.turnBy(-1);
    } else if (xVp > w * 2 / 3) {
      this.turnBy(1);
    } else {
      this.onToggleBars();
    }
  }

  // ------------------------------------------------------------------ 选区

  private startSelection(xVp: number, yVp: number): void {
    const s = this.session;
    const layout = s.currentLayout();
    if (!layout || !this.ready) return;
    const yPx = (yVp - this.topPadVp) * this.density - this.marginVPx();
    if (yPx < 0 || yPx > this.pageH() * this.density) return;
    const ref: PageRef = { chapter: s.chapterIndex, page: s.pageIndex };
    const offset = s.hitTest((xVp - this.pageLeft()) * this.density, yPx, ref);
    if (offset < 0) return;
    const existing = s.annotationAt(offset, s.chapterIndex);
    if (existing) {
      this.editing = cloneAnnotation(existing);
      this.noteDraft = existing.noteText;
      return;
    }
    const range = sentenceRange(layout.text, offset, offset + 1);
    if (range[1] <= range[0]) return;
    this.selChapter = s.chapterIndex;
    this.selStart = range[0];
    this.selEnd = range[1];
    this.selActive = true;
    this.updateSelectionGeometry();
    try {
      vibrator.startVibration({ type: 'time', duration: 16 }, { id: 0, usage: 'touch' }).catch((): void => {});
    } catch (_e) {
      // 没有振动器（或模拟器）也不影响
    }
  }

  /** 选区 → 页面坐标里的矩形与两个把手的位置。 */
  private updateSelectionGeometry(): void {
    const s = this.session;
    const page = s.currentPage();
    const rects: RectVp[] = [];
    let handleA: PosVp = { x: -100, y: -100 };
    let handleB: PosVp = { x: -100, y: -100 };
    if (page && this.selEnd > this.selStart) {
      const flow = s.rectsFor(this.selStart, this.selEnd, this.selChapter, true);
      // 位图顶边 = 页首 + 上页边距，所以流式坐标要整体往下挪一个 marginV 再换算
      const topPx = page.flowTop - this.marginVPx();
      const hPx = this.pageH() * this.density;
      for (let i = 0; i < flow.length; i++) {
        const r = flow[i];
        if (r.bottom <= topPx || r.top >= topPx + hPx) continue;
        const one: RectVp = {
          left: r.left / this.density + this.pageLeft(),
          top: (Math.max(r.top, topPx) - topPx) / this.density,
          right: r.right / this.density + this.pageLeft(),
          bottom: (Math.min(r.bottom, topPx + hPx) - topPx) / this.density
        };
        rects.push(one);
      }
      const ca = s.caretAt(this.selStart, this.selChapter);
      const cb = s.caretAt(this.selEnd, this.selChapter);
      if (ca && ca.top >= topPx - 1 && ca.top <= topPx + hPx) {
        handleA = { x: ca.left / this.density + this.pageLeft(), y: (ca.top - topPx) / this.density };
      }
      if (cb && cb.bottom >= topPx - 1 && cb.bottom <= topPx + hPx + 1) {
        handleB = { x: cb.left / this.density + this.pageLeft(), y: (cb.bottom - topPx) / this.density };
      }
    }
    this.selRects = rects;
    this.handleA = handleA;
    this.handleB = handleB;
    if (rects.length > 0) {
      // 选区上方放得下 46vp 工具栏就放上面，避免盖住正在选的那几行
      this.selAbove = rects[0].top > 60;
    }
    if (this.overlayReady) {
      this.drawOverlay();
    }
  }

  private drawOverlay(): void {
    const ctx = this.overlayCtx;
    ctx.clearRect(0, 0, this.viewW, this.pageH());
    if (!this.selActive) return;
    const accent = this.theme().dark ? '#7FA8F8' : '#2563EB';
    ctx.fillStyle = accent;
    ctx.globalAlpha = 0.2;
    for (let i = 0; i < this.selRects.length; i++) {
      const r = this.selRects[i];
      ctx.fillRect(r.left, r.top, Math.max(1, r.right - r.left), Math.max(1, r.bottom - r.top));
    }
    ctx.globalAlpha = 1;
  }

  /** 拖动把手：把手指位置换算成文本偏移。which = 'a'（起点）| 'b'（终点）。 */
  private dragHandle(which: string, dx: number, dy: number): void {
    const s = this.session;
    if (!this.selActive || this.selChapter !== s.chapterIndex) return;
    const base = this.handleBase;
    const xPx = (base.x + dx - this.pageLeft()) * this.density;
    const yPx = (base.y + dy - this.topPadVp) * this.density - this.marginVPx();
    const ref: PageRef = { chapter: s.chapterIndex, page: s.pageIndex };
    const p = s.hitTest(xPx, yPx, ref);
    if (p < 0) return;
    if (which === 'a') {
      this.selStart = Math.min(p, this.selEnd - 1);
    } else {
      this.selEnd = Math.max(p, this.selStart + 1);
    }
    this.updateSelectionGeometry();
  }

  // ------------------------------------------------------------------ 划线操作

  private async highlight(color: AnnotationColor): Promise<void> {
    if (!this.selActive) return;
    await this.session.addHighlight(this.selStart, this.selEnd, color, this.selChapter);
    this.selActive = false;
    this.selRects = [];
  }

  private startNote(): void {
    if (this.editing) {
      this.noteEditing = true;
      return;
    }
    // 给选区写批注：先落一条划线，再编辑批注
    this.session.addHighlight(this.selStart, this.selEnd, 'yellow', this.selChapter).then((a: AnnotationRecord | null): void => {
      if (!a) return;
      this.editing = cloneAnnotation(a);
      this.noteDraft = '';
      this.noteEditing = true;
      this.selActive = false;
      this.selRects = [];
    }).catch((e: Error): void => log('addHighlight failed', e));
  }

  private async saveNote(): Promise<void> {
    const a = this.editing;
    if (!a) return;
    const next = cloneAnnotation(a);
    next.noteText = this.noteDraft.trim();
    next.type = next.noteText ? 'note' : 'highlight';
    await this.session.updateAnnotation(next);
    this.editing = null;
    this.noteEditing = false;
    this.onToast('批注已保存');
  }

  private async setEditingColor(color: AnnotationColor): Promise<void> {
    const a = this.editing;
    if (!a) return;
    const next = cloneAnnotation(a);
    next.color = color;
    await this.session.updateAnnotation(next);
    this.editing = next;
  }

  private async deleteEditing(): Promise<void> {
    const a = this.editing;
    if (!a) return;
    await this.session.removeAnnotation(a);
    this.editing = null;
    this.onToast('已删除这条划线');
  }

  private selectedText(): string {
    if (this.editing) return this.editing.quoteText;
    const text = this.session.chapterText(this.selChapter);
    return this.selEnd > this.selStart ? text.substring(this.selStart, this.selEnd) : '';
  }

  private copyText(): void {
    const text = this.selectedText();
    if (!text) return;
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data).then((): void => {
        this.onToast('已复制');
      }).catch((e: Error): void => log('copy failed', e));
    } catch (e) {
      log('copy failed', e);
    }
    if (!this.editing) {
      this.selActive = false;
      this.selRects = [];
    }
  }

  private searchSelection(): void {
    const query = (this.selectedText() || '').trim().substring(0, 24);
    this.selActive = false;
    this.selRects = [];
    this.editing = null;
    if (query) this.onSearch(query);
  }

  // ------------------------------------------------------------------ 渲染

  /*
   * 注意：@Builder 按值传参时，参数（哪怕来自状态变量）变化不会刷新里面的 UI。
   * 所以这些 Builder 都不带参数，直接读 this.cur / this.other / this.dragX…，
   * 让组件的更新函数自己登记依赖。翻页、拖拽跟手全靠这一点。
   */
  @Builder
  curImage() {
    if (this.cur) {
      Image(this.cur)
        .width(this.pageW())
        .height(this.pageH())
        .interpolation(ImageInterpolation.None)
        .draggable(false)
    }
  }

  @Builder
  rightImage() {
    if (this.right) {
      Image(this.right)
        .width(this.pageW())
        .height(this.pageH())
        .interpolation(ImageInterpolation.None)
        .draggable(false)
    }
  }

  @Builder
  colorDot(color: AnnotationColor) {
    Column() {
      Column()
        .width(24)
        .height(24)
        .borderRadius(12)
        .backgroundColor(ReaderThemes.markSwatch(color))
        .border({
          width: 2,
          color: this.editing && this.editing.color === color ? this.theme().ink : Color.Transparent
        })
    }
    .width(34)
    .height(38)
    .justifyContent(FlexAlign.Center)
    .margin({ left: 1, right: 1 })
    .onClick(() => {
      if (this.editing) {
        this.setEditingColor(color);
      } else {
        this.highlight(color);
      }
    })
    .accessibilityText('划线颜色')
  }

  @Builder
  toolLabel(label: string, action: () => void) {
    Text(label)
      .fontSize(13)
      .fontWeight(FontWeight.Medium)
      .fontColor(this.theme().ink)
      .padding({ left: 8, right: 8, top: 6, bottom: 6 })
      .onClick(() => action())
  }

  @Builder
  selectionHandle(pos: PosVp, which: string) {
    // 视觉把手（竖线 + 圆点），整个 44vp 高的区域都可作为拖动触控区
    Column() {
      Column()
        .width(16)
        .height(16)
        .borderRadius(8)
        .backgroundColor(this.theme().dark ? '#7FA8F8' : '#2563EB')
        .border({ width: 1.5, color: Color.White })
      Column()
        .width(3)
        .height(18)
        .borderRadius(1.5)
        .backgroundColor(this.theme().dark ? '#7FA8F8' : '#2563EB')
    }
    .width(32)
    .height(36)
    .alignItems(HorizontalAlign.Center)
    .hitTestBehavior(HitTestMode.Transparent)
    .gesture(
      PanGesture({ fingers: 1, distance: 1 })
        .onActionStart((): void => {
          this.handleBase = { x: pos.x, y: pos.y };
        })
        .onActionUpdate((e: GestureEvent): void => {
          this.dragHandle(which, e.offsetX, e.offsetY);
        })
    )
    .position({ x: pos.x - 16, y: which === 'a' ? pos.y - 32 : pos.y - 2 })
    .zIndex(12)
  }

  private xf(which: string): LayerXform {
    return layerXform(which, this.turning, this.mode(), this.dragX, this.pageW());
  }

  private rotateOf(xf: LayerXform): RotateOptions {
    if (!xf.flip) {
      const plain: RotateOptions = { angle: 0 };
      return plain;
    }
    const flip: RotateOptions = { x: 0, y: 1, z: 0, angle: xf.angle, centerX: 0, centerY: '50%' };
    return flip;
  }

  private shadowOf(xf: LayerXform): ShadowOptions {
    if (!xf.shadow) {
      const none: ShadowOptions = { radius: 0, color: Color.Transparent, offsetX: 0, offsetY: 0 };
      return none;
    }
    const on: ShadowOptions = { radius: 18, color: '#55000000', offsetX: -6, offsetY: 0 };
    return on;
  }

  @Builder
  curLayer() {
    Column() {
      this.curImage()
    }
    .width(this.pageW())
    .height(this.pageH())
    .translate({ x: this.xf('cur').x })
    .rotate(this.rotateOf(this.xf('cur')))
    .shadow(this.shadowOf(this.xf('cur')))
    .visibility(this.xf('cur').show ? Visibility.Visible : Visibility.Hidden)
  }

  @Builder
  otherLayer() {
    Column() {
      if (this.other) {
        Image(this.other)
          .width(this.pageW())
          .height(this.pageH())
          .interpolation(ImageInterpolation.None)
          .draggable(false)
      }
    }
    .width(this.pageW())
    .height(this.pageH())
    .translate({ x: this.xf('other').x })
    .rotate(this.rotateOf(this.xf('other')))
    .shadow(this.shadowOf(this.xf('other')))
    .visibility(this.xf('other').show ? Visibility.Visible : Visibility.Hidden)
  }

  @Builder
  pagedArea() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.cols > 1) {
        // 双页对开：左页 + 中缝 + 右页。本章只剩一页时居中单页，不让右半屏空着。
        if (this.right) {
          Row() {
            Column() {
              this.curImage()
            }
            .width(this.pageW())
            .height(this.pageH())
            Column() {
              Column()
                .width(0.6)
                .height('100%')
                .backgroundColor(this.theme().line)
            }
            .width(32)
            .height(this.pageH())
            .justifyContent(FlexAlign.Center)
            Column() {
              this.rightImage()
            }
            .width(this.pageW())
            .height(this.pageH())
          }
        } else {
          Row() {
            Column() {
              this.curImage()
            }
            .width(this.pageW())
            .height(this.pageH())
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
        }
      } else if (this.cur || this.other) {
        if (topLayer(this.turning, this.mode()) === 'cur') {
          this.otherLayer()
          this.curLayer()
        } else {
          this.curLayer()
          this.otherLayer()
        }
      } else if (this.session.status !== 'ready') {
        Column() {
          LoadingProgress().width(36).height(36).color(this.theme().sub)
          Text('正在排版…').fontSize(13).fontColor(this.theme().sub).margin({ top: 10 })
        }
        .width(this.pageW())
        .height(this.pageH())
        .justifyContent(FlexAlign.Center)
      }
    }
    .width(this.contentW())
    .height(this.pageH())
    .clip(true)
    .margin({ top: this.topPadVp, left: this.pageLeft() })
  }

  @Builder
  scrollArea() {
    List() {
      LazyForEach(this.scrollSource, (idx: number) => {
        ListItem() {
          if (this.ready) {
            Image(this.session.bitmap({ chapter: this.session.chapterIndex, page: idx }))
              .width(this.pageW())
              .height(this.pageH())
              .interpolation(ImageInterpolation.None)
              .draggable(false)
          }
        }
      }, (idx: number): string => `${this.session.layoutKey}:${idx}`)
    }
    .width(this.pageW())
    .height(this.pageH())
    .margin({ left: this.pageLeft() })
    .cachedCount(2)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .onScrollIndex((first: number) => {
      if (this.ready && first !== this.session.pageIndex) {
        this.session.setPage(first);
      }
    })
    .margin({ top: this.topPadVp })
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.mode() === 'scroll') {
        this.scrollArea()
      } else {
        this.pagedArea()
      }

      // 选区高亮层
      if (this.selActive) {
        Canvas(this.overlayCtx)
          .width(this.viewW)
          .height(this.pageH())
          .margin({ top: this.topPadVp })
          .hitTestBehavior(HitTestMode.None)
          .onReady((): void => {
            this.overlayReady = true;
            this.drawOverlay();
          })
        this.selectionHandle(this.handleA, 'a')
        this.selectionHandle(this.handleB, 'b')
      }

      // 选区操作条 / 已有划线的操作条
      if ((this.selActive || this.editing) && !this.noteEditing) {
        this.selectionToolbar()
      }

      // 批注编辑
      if (this.noteEditing && this.editing) {
        Column() {
          this.noteEditor()
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor('#66000000')
        .onClick((): void => {})
        .zIndex(20)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.theme().paper)
    .onAreaChange((_o: Area, n: Area): void => this.handleAreaChange(_o, n))
    .onTouch((e: TouchEvent): void => this.handleTouch(e))
  }

  @Builder
  selectionToolbar() {
    Row({ space: 2 }) {
      this.colorDot('yellow')
      this.colorDot('green')
      this.colorDot('blue')
      this.colorDot('pink')
      Divider().vertical(true).height(18).color(this.theme().line).margin({ left: 4, right: 4 })
      this.toolLabel(this.editing && this.editing.noteText ? '改批注' : '批注', (): void => this.startNote())
      this.toolLabel('复制', (): void => this.copyText())
      this.toolLabel('搜索', (): void => this.searchSelection())
      if (this.editing) {
        this.toolLabel('删除', (): void => {
          this.deleteEditing();
        })
      }
    }
    .height(46)
    .padding({ left: 8, right: 8 })
    .borderRadius(12)
    .backgroundColor(this.theme().bar)
    .border({ width: 0.8, color: this.theme().line })
    .shadow({ radius: 16, color: '#33000000', offsetY: 4 })
    .position({
      x: Math.max(12, Math.min(this.viewW - 342, this.viewW / 2 - 171)),
      y: this.selActive
        ? (this.selAbove ? Math.max(this.topPadVp + 4, this.handleA.y + this.topPadVp - 58) : this.handleB.y + this.topPadVp + 16)
        : this.topPadVp + 8
    })
    .zIndex(10)
    // 工具条在正文的手势容器里：不拦住事件的话，点颜色会先被页面 onTap 当成「取消选区」
    .onTouch((e: TouchEvent): void => {
      e.stopPropagation();
    })
  }

  @Builder
  noteEditor() {
    Column({ space: 12 }) {
      Text('批注')
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.theme().ink)
        .width('100%')
      if (this.editing) {
        Text(`「${this.editing.quoteText.substring(0, 60)}${this.editing.quoteText.length > 60 ? '…' : ''}」`)
          .fontSize(12)
          .lineHeight(18)
          .fontColor(this.theme().sub)
          .width('100%')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      TextArea({ text: this.noteDraft, placeholder: '写下你的想法…' })
        .fontSize(15)
        .height(120)
        .backgroundColor(this.theme().paper)
        .fontColor(this.theme().ink)
        .placeholderColor(this.theme().sub)
        .onChange((v: string): void => {
          this.noteDraft = v;
        })
      Row({ space: 12 }) {
        Button('取消')
          .layoutWeight(1)
          .height(44)
          .fontSize(14)
          .fontColor(this.theme().ink)
          .backgroundColor(this.theme().paper)
          .borderRadius(10)
          .onClick((): void => {
            this.editing = null;
            this.noteEditing = false;
          })
        Button('保存')
          .layoutWeight(1)
          .height(44)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(Color.White)
          .backgroundColor(this.theme().dark ? '#3B6FD9' : '#2563EB')
          .borderRadius(10)
          .onClick((): void => {
            this.saveNote().catch((e: Error): void => log('saveNote failed', e));
          })
      }
      .width('100%')
    }
    .width('86%')
    .constraintSize({ maxWidth: 460 })
    .padding(20)
    .borderRadius(16)
    .backgroundColor(this.theme().bar)
    .border({ width: 0.8, color: this.theme().line })
  }
}
