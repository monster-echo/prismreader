import prismNative from 'libprismreader.so';
import { curves } from '@kit.ArkUI';
import { displaySync } from '@kit.ArkGraphics2D';
import { Colors } from '../common/Colors';
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { vibrator } from '@kit.SensorServiceKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AnnotationColor, AnnotationRecord, cloneAnnotation } from '../book/Model';
import { hexToRgb } from '../book/ColorUtil';
import { ImageBlock, sentenceRange } from '../book/Blocks';
import { ReaderSettings, ReaderTheme } from '../common/Types';
import { AppStore } from '../services/AppStore';
import { LinkInspectResult, PageRef, ReaderSession } from './ReaderSession';
import { ReaderThemes } from './ReaderThemes';
import { ChapterLayout, LaidBlock } from './Typesetter';
import { LaidLine } from '../book/Paginator';
import { PageTurnFeedback } from '../services/PageTurnFeedback';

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
 * - 翻转：当前页沿左缘做带透视的翻转，翻过 90° 后隐藏，下面露出目标页（平面翻转，非书页卷曲）。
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
  /** 内部超链接跳转前通知外层记录“返回之前位置” */
  @Param onBeforeJump: () => void = () => {};
  /** 划词查词回调（词典 / 释义卡片） */
  @Param onLookupWord: (word: string) => void = () => {};
  /** 自动阅读状态与步进控制 */
  @Param autoReading: boolean = false;
  @Param autoReadSec: number = 8;
  @Param onAutoNext: () => void = () => {};
  @Param onStopAuto: () => void = () => {};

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
  /** 双页时选区在左页(0)还是右页(1) */
  @Local selPage: number = 0;
  @Local selRects: RectVp[] = [];
  @Local handleA: PosVp = { x: -100, y: -100 };
  @Local handleB: PosVp = { x: -100, y: -100 };
  @Local selAbove: boolean = true;
  // 已有划线被点中
  @Local editing: AnnotationRecord | null = null;
  @Local noteDraft: string = '';
  @Local noteEditing: boolean = false;
  @Local pageFade: number = 1;
  @Local pageScale: number = 1;
  @Local pageShift: number = 0;
  @Local pageTilt: number = 0;
  @Local flipShadowLeft: number = 0;
  @Local flipShadowRight: number = 0;
  @Local gpuCurlActive: boolean = false;
  @Local gpuCurlReady: boolean = false;
  private curlController: XComponentController = new XComponentController();
  @Local peelLeft: number = 0;
  @Local peelRight: number = 0;
  @Local programmatic: boolean = false;
  @Local flippingSpread: boolean = false;
  @Local flipAngle: number = 0;
  @Local flipFrom: image.PixelMap | null = null;
  @Local flipUnder: image.PixelMap | null = null;
  @Local flippingBack: boolean = false;
  @Local flipBackAngle: number = 0;
  @Local flipFromLeft: image.PixelMap | null = null;
  @Local flipUnderLeft: image.PixelMap | null = null;
  // 插图放大灯箱 & 脚注浮层
  @Local lightboxOpen: boolean = false;
  @Local lightboxPath: string = '';
  @Local lightboxAlt: string = '';
  @Local lightboxZoom: number = 1;
  @Local lightboxPanX: number = 0;
  @Local lightboxPanY: number = 0;
  @Local footnote: LinkInspectResult | null = null;

  private lightboxBaseZoom: number = 1;
  private lightboxBaseX: number = 0;
  private lightboxBaseY: number = 0;
  private scrollScroller: Scroller = new Scroller();
  private scrollFromUser: boolean = false;
  private autoTimer: number = -1;
  private autoScrollAccum: number = 0;

  private overlayCtx: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private density: number = 1;
  private scrollSource: PageIndexes = new PageIndexes();
  private touchStartX: number = 0;
  private touchStartY: number = 0;
  private touchStartAt: number = 0;
  private dragging: boolean = false;
  private dragVelocity: number = 0;
  private lastMoveAt: number = 0;
  private lastMoveX: number = 0;
  private ignoreTouch: boolean = false;
  private longPressTimer: number = -1;
  private settleTimer: number = -1;
  private gpuAnimSync: displaySync.DisplaySync | null = null;
  private gpuDragging: boolean = false;
  private gpuAnimating: boolean = false;
  private gpuPrepared: boolean = false;
  private gpuPreparing: boolean = false;
  private gpuBackward: boolean = false;
  private gpuProgress: number = 0;
  private gpuTouchYNorm: number = 0.55;
  private gpuDragSeq: number = 0;
  private handleBase: PosVp = { x: 0, y: 0 };
  private noteCtrl: TextAreaController = new TextAreaController();
  private overlayReady: boolean = false;

  aboutToAppear(): void {
    this.density = this.getUIContext().vp2px(1);
    PageTurnFeedback.warmup(this.getUIContext().getHostContext() as common.UIAbilityContext);
  }

  aboutToDisappear(): void {
    this.clearLongPress();
    this.stopAutoTimer();
    if (this.settleTimer >= 0) {
      clearTimeout(this.settleTimer);
      this.settleTimer = -1;
    }
    this.stopGpuSync();
    prismNative.releasePageCurl();
  }

  private stopAutoTimer(): void {
    if (this.autoTimer >= 0) {
      clearInterval(this.autoTimer);
      this.autoTimer = -1;
    }
  }

  @Monitor('autoReading', 'autoReadSec', 'settings.pageMode')
  onAutoReadChanged(): void {
    this.stopAutoTimer();
    this.autoScrollAccum = 0;
    if (!this.autoReading) return;
    if (this.mode() === 'scroll') {
      this.autoTimer = setInterval((): void => {
        if (!this.autoReading || this.barsVisible || this.selActive || this.lightboxOpen || this.footnote) return;
        // 换算每秒滑动像素：8s ≈ 每秒滑 1/8 屏，越快秒数越小速度越快
        const h = Math.max(240, this.pageH());
        const vpPerSec = h / Math.max(3, this.autoReadSec);
        this.autoScrollAccum += vpPerSec * 0.04;
        if (this.autoScrollAccum >= 1) {
          const step = Math.floor(this.autoScrollAccum);
          this.autoScrollAccum -= step;
          try {
            const before = this.scrollScroller.currentOffset();
            this.scrollScroller.scrollBy(0, step);
            setTimeout((): void => {
              if (!this.autoReading || this.mode() !== 'scroll') return;
              try {
                const after = this.scrollScroller.currentOffset();
                if (before && after && after.yOffset <= before.yOffset + 0.1 && this.session.chapterIndex + 1 < this.session.chapterCount) {
                  this.session.goTo(this.session.chapterIndex + 1, 0).catch((): void => {});
                } else if (before && after && after.yOffset <= before.yOffset + 0.1 && this.session.chapterIndex + 1 >= this.session.chapterCount) {
                  this.onStopAuto();
                  this.onToast('已经是最后一页了');
                }
              } catch (_e) {
                // ignore
              }
            }, 30);
          } catch (_e) {
            // ignore
          }
        }
      }, 40);
    } else {
      const ms = Math.max(3, Math.min(30, this.autoReadSec)) * 1000;
      this.autoTimer = setInterval((): void => {
        if (!this.autoReading || this.barsVisible || this.selActive || this.lightboxOpen || this.footnote) return;
        this.turnBy(1, 0.35).catch((): void => {});
      }, ms);
    }
  }

  private stopGpuSync(): void {
    if (this.gpuAnimSync) {
      try {
        this.gpuAnimSync.stop();
        this.gpuAnimSync.off('frame');
      } catch (_e) {
        // 忽略已停止的 DisplaySync
      }
      this.gpuAnimSync = null;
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

  /** 正文页面区域（vp）。双页无缝拼接在书脊中缝，由阴影表现装订立体感。 */
  private pageW(): number {
    return this.cols > 1 ? this.contentW() / 2 : this.contentW();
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
    const footerPx = this.mode() === 'scroll' ? 0 : Math.round(30 * this.density);
    const footerFontPx = Math.round(12 * this.density);
    // 会话里的视口是「正文内容区」；位图 = 内容区 + 四周页边距 + 页脚区
    const wpx = Math.max(120, Math.round(this.pageW() * this.density) - 2 * mh);
    const hpx = Math.max(120, Math.round(this.pageH() * this.density) - 2 * mv - footerPx);
    this.session.setViewport({
      width: wpx,
      height: hpx,
      marginH: mh,
      marginV: mv,
      footerH: footerPx,
      footerFontPx: footerFontPx,
      twoPage: this.cols > 1
    });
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
      if (this.scrollFromUser) {
        this.scrollFromUser = false;
      } else {
        const targetPage = s.pageIndex;
        setTimeout((): void => {
          try {
            this.scrollScroller.scrollToIndex(targetPage, false, ScrollAlign.START);
          } catch (_e) {
            // ignore
          }
        }, 20);
      }
      return;
    }
    this.cur = s.bitmap({ chapter: s.chapterIndex, page: s.pageIndex }, 'left');
    if (this.cols > 1 && s.pageIndex + 1 < s.pageCount) {
      this.right = s.bitmap({ chapter: s.chapterIndex, page: s.pageIndex + 1 }, 'right');
    } else {
      this.right = null;
    }
  }

  // ------------------------------------------------------------------ 翻页

  private stepSize(): number {
    return this.cols > 1 ? 2 : 1;
  }

  private useGpuCurl(): boolean {
    if (this.mode() === 'scroll') return false;
    return this.cols > 1 || this.mode() === 'curl';
  }

  private beginTurn(dx: number): void {
    if (this.useGpuCurl()) return;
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
    const forward = dir === 'next';
    const sameDir = forward ? this.dragVelocity < 0 : this.dragVelocity > 0;
    const fast = sameDir && Math.abs(this.dragVelocity) > 0.35;
    const commit = Math.abs(this.dragX) > w * 0.24 || fast;
    if (commit) {
      PageTurnFeedback.play(this.getUIContext().getHostContext() as common.UIAbilityContext);
      // 快速甩动时用更短、更硬的收尾；慢慢拖过半时用柔和阻尼
      const speed = Math.min(1, Math.abs(this.dragVelocity) / 2.2);
      const duration = Math.round(260 - speed * 120);
      this.getUIContext().animateTo({ duration: duration, curve: Curve.Friction }, (): void => {
        this.dragX = forward ? -w : w;
      });
      this.settleTimer = setTimeout((): void => {
        this.settleTimer = -1;
        this.session.step(forward ? 1 : -1).then((changed: boolean): void => {
          if (!changed) {
            this.cancelTurn();
          }
        }).catch((e: Error): void => {
          log('step failed', e);
          this.turning = 'none';
          this.dragX = 0;
          this.other = null;
        });
      }, duration + 10);
    } else {
      // 没过阈值：带一点阻尼弹回，而不是线性弹回
      const duration = Math.max(140, 210 - Math.abs(this.dragVelocity) * 30);
      this.getUIContext().animateTo({ duration: duration, curve: curves.springMotion(0.3, 0.78) }, (): void => {
        this.dragX = 0;
      });
      this.settleTimer = setTimeout((): void => {
        this.settleTimer = -1;
        this.turning = 'none';
        this.other = null;
      }, duration + 10);
    }
  }

  private sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void): void => {
      setTimeout(resolve, ms);
    });
  }

  private async turnBy(delta: number, speed: number = 0): Promise<void> {
    if (this.turning !== 'none' || this.gpuAnimating || this.gpuDragging) return;
    if (this.useGpuCurl()) {
      const ok = await this.runGpuFlip(delta < 0, speed);
      if (ok) return;
    }
    if (this.cols === 1 && await this.animateSingleTurn(delta, speed)) {
      return;
    }
    if (this.cols > 1) {
      if (delta > 0 && await this.bookFlipSpread(speed)) {
        return;
      }
      if (delta < 0 && await this.bookFlipSpreadBack(speed)) {
        return;
      }
      await this.crossFadeTurn(delta, speed);
      return;
    }
    // 单页没有相邻页位图（或目标还在排版）时退回淡入淡出
    await this.crossFadeTurn(delta, speed);
  }

  /** 单页：复用拖动翻页的平移/覆盖/翻转几何，点按也有完整动作。 */
  private async animateSingleTurn(delta: number, speed: number = 0): Promise<boolean> {
    const ref = this.session.relativeRef(delta * this.stepSize());
    if (!ref) return false;
    const pm = this.session.bitmap(ref);
    if (!pm) return false;
    const dir = delta > 0 ? 'next' : 'prev';
    this.programmatic = true;
    this.other = pm;
    this.turning = dir;
    this.dragX = 0;
    PageTurnFeedback.play(this.getUIContext().getHostContext() as common.UIAbilityContext);
    const duration = Math.max(180, 250 - Math.min(70, speed * 30));
    this.getUIContext().animateTo({ duration: duration, curve: speed > 0.5 ? Curve.Friction : Curve.EaseInOut }, (): void => {
      this.dragX = dir === 'next' ? -this.pageW() : this.pageW();
    });
    await this.sleep(duration + 10);
    const changed = await this.session.step(delta * this.stepSize());
    this.turning = 'none';
    this.dragX = 0;
    this.other = null;
    this.programmatic = false;
    if (changed) {
      this.pageFade = 1;
      this.pageScale = 1;
    }
    return changed;
  }

  /** 双页向前翻回退方案（GPU Surface 未就绪时使用）。 */
  private async bookFlipSpread(speed: number = 0): Promise<boolean> {
    const s = this.session;
    if (!this.right || s.pageIndex + 1 >= s.pageCount) return false;
    const underRef: PageRef = {
      chapter: s.chapterIndex,
      page: Math.min(s.pageCount - 1, s.pageIndex + 3)
    };
    const under = s.bitmap(underRef, 'right');
    if (!under) return false;
    this.flipFrom = this.right;
    this.flipUnder = under;
    this.flippingSpread = true;
    this.flipAngle = 0;
    this.flipShadowLeft = 0;
    PageTurnFeedback.play(this.getUIContext().getHostContext() as common.UIAbilityContext);
    const duration = Math.max(190, 290 - Math.min(90, speed * 35));
    this.getUIContext().animateTo({ duration: duration, curve: speed > 0.5 ? Curve.Friction : Curve.EaseInOut }, (): void => {
      this.flipAngle = -90;
      this.flipShadowLeft = 0.42;
    });
    await this.sleep(duration + 10);
    const changed = await this.session.step(this.stepSize());
    this.flippingSpread = false;
    this.flipAngle = 0;
    this.flipShadowLeft = 0;
    this.flipFrom = null;
    this.flipUnder = null;
    if (!changed) {
      this.onToast('已经是最后一页了');
    }
    return changed;
  }

  /** 双页向后翻回退方案（GPU Surface 未就绪时使用）。 */
  private async bookFlipSpreadBack(speed: number = 0): Promise<boolean> {
    const s = this.session;
    if (!this.cur || s.pageIndex <= 0) return false;
    const underRef: PageRef = {
      chapter: s.chapterIndex,
      page: Math.max(0, s.pageIndex - 2)
    };
    const under = s.bitmap(underRef, 'left');
    if (!under) return false;
    this.flipFromLeft = this.cur;
    this.flipUnderLeft = under;
    this.flippingBack = true;
    this.flipBackAngle = 0;
    this.flipShadowRight = 0;
    PageTurnFeedback.play(this.getUIContext().getHostContext() as common.UIAbilityContext);
    const duration = Math.max(190, 290 - Math.min(90, speed * 35));
    this.getUIContext().animateTo({ duration: duration, curve: speed > 0.5 ? Curve.Friction : Curve.EaseInOut }, (): void => {
      this.flipBackAngle = 90;
      this.flipShadowRight = 0.42;
    });
    await this.sleep(duration + 10);
    const changed = await this.session.step(-this.stepSize());
    this.flippingBack = false;
    this.flipBackAngle = 0;
    this.flipShadowRight = 0;
    this.flipFromLeft = null;
    this.flipUnderLeft = null;
    if (!changed) {
      this.onToast('已经是第一页了');
    }
    return changed;
  }

  /** 双页：整屏做一次很轻的压暗 + 缩放，避免两页瞬切。 */
  private async crossFadeTurn(delta: number, speed: number = 0): Promise<void> {
    const dir = delta > 0 ? -1 : 1;
    PageTurnFeedback.play(this.getUIContext().getHostContext() as common.UIAbilityContext);
    const outDur = Math.max(90, 140 - Math.min(40, speed * 12));
    this.getUIContext().animateTo({ duration: outDur, curve: Curve.EaseIn }, (): void => {
      this.pageFade = 0.35;
      this.pageScale = 0.99;
      this.pageShift = dir * 38;
      this.pageTilt = dir * 1.8;
    });
    await this.sleep(outDur + 10);
    const changed = await this.session.step(delta * this.stepSize());
    // 新一屏从反方向滑回来，动作比单纯淡入明显
    this.pageShift = dir === 1 ? -38 : 38;
    this.pageScale = 1.01;
    this.pageTilt = dir === 1 ? -1.8 : 1.8;
    const inDur = Math.max(160, 230 - Math.min(60, speed * 15));
    this.getUIContext().animateTo({ duration: inDur, curve: Curve.EaseOut }, (): void => {
      this.pageFade = 1;
      this.pageScale = 1;
      this.pageShift = 0;
      this.pageTilt = 0;
    });
    if (!changed) {
      this.onToast(delta > 0 ? '已经是最后一页了' : '已经是第一页了');
    }
  }

  // ------------------------------------------------------------------ 触控

  private nearHandle(xVp: number, yVp: number): boolean {
    if (!this.selActive) return false;
    const da = Math.hypot(xVp - this.handleA.x, yVp - (this.handleA.y + this.topPadVp - 14));
    const db = Math.hypot(xVp - this.handleB.x, yVp - (this.handleB.y + this.topPadVp + 14));
    return da < 36 || db < 36;
  }

  private handleTouch(event: TouchEvent): void {
    const t = event.touches.length > 0 ? event.touches[0] : null;
    const x = t ? t.x : this.touchStartX;
    const y = t ? t.y : this.touchStartY;
    if (event.type === TouchType.Down) {
      if (this.gpuAnimating) {
        this.ignoreTouch = true;
        return;
      }
      this.touchStartX = x;
      this.touchStartY = y;
      this.touchStartAt = Date.now();
      this.dragging = false;
      this.dragVelocity = 0;
      this.lastMoveAt = Date.now();
      this.lastMoveX = x;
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
      const now = Date.now();
      const dt = now - this.lastMoveAt;
      if (dt > 0) {
        const inst = (x - this.lastMoveX) / dt;
        this.dragVelocity = this.dragVelocity * 0.45 + inst * 0.55;
      }
      this.lastMoveAt = now;
      this.lastMoveX = x;
      if (!this.dragging && Math.hypot(dx, dy) > DRAG_SLOP) {
        this.dragging = true;
        this.clearLongPress();
      }
      if (this.dragging && this.mode() !== 'scroll' && !this.barsVisible && !this.selActive && !this.editing) {
        if (this.gpuDragging || (this.useGpuCurl() && Math.abs(dx) > Math.abs(dy) * 1.15)) {
          this.handleGpuDragMove(dx, y);
        } else if (Math.abs(dx) > Math.abs(dy) * 1.2) {
          this.dragMove(dx);
        }
      }
    } else if (event.type === TouchType.Up) {
      this.clearLongPress();
      if (this.ignoreTouch) {
        this.ignoreTouch = false;
        return;
      }
      if (this.gpuDragging) {
        this.handleGpuDragEnd(x - this.touchStartX);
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
      if (this.dragging && this.useGpuCurl() && !this.barsVisible && !this.selActive && !this.editing) {
        const dx = x - this.touchStartX;
        const dy = y - this.touchStartY;
        if (Math.abs(dx) > 40 && Math.abs(dx) > Math.abs(dy) * 1.2) {
          this.turnBy(dx < 0 ? 1 : -1, Math.abs(this.dragVelocity)).catch((): void => {});
          return;
        }
      }
      if (!this.dragging && Date.now() - this.touchStartAt < 400) {
        this.onTap(x, y);
      }
    } else if (event.type === TouchType.Cancel) {
      this.clearLongPress();
      if (this.gpuDragging) {
        this.handleGpuDragCancel();
      } else if (this.turning !== 'none') {
        this.cancelTurn();
      }
    }
  }

  /** 轻点：先判插图 / 脚注与链接 / 已有划线，否则左 1/3 上一页、右 1/3 下一页、中间呼出 / 收起工具栏。 */
  private onTap(xVp: number, yVp: number): void {
    if (this.noteEditing || this.lightboxOpen) return;
    if (this.footnote) {
      this.footnote = null;
      return;
    }
    if (this.selActive) {
      this.selActive = false;
      this.selRects = [];
      this.selPage = 0;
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
    const s = this.session;
    const yPx = (yVp - this.topPadVp) * this.density - this.marginVPx();
    if (this.ready && yPx >= 0 && yPx <= this.pageH() * this.density) {
      let page = s.pageIndex;
      let localX = xVp - this.pageLeft();
      if (this.cols > 1 && localX > this.pageW()) {
        page = s.pageIndex + 1;
        localX = localX - this.pageW();
      }
      const ref: PageRef = { chapter: s.chapterIndex, page: page };
      const xPx = localX * this.density;
      // 1) 命中插图：全屏灯箱预览
      const img: ImageBlock | null = s.imageAt(xPx, yPx, ref);
      if (img) {
        const path = s.imageFilePath(img.src);
        if (path) {
          this.lightboxPath = path.indexOf('file://') === 0 ? path : `file://${path}`;
          this.lightboxAlt = img.alt || '';
          this.lightboxZoom = 1;
          this.lightboxPanX = 0;
          this.lightboxPanY = 0;
          this.lightboxOpen = true;
          return;
        }
      }
      // 2) 命中已有划线 / 超链接
      const offset = s.hitTest(xPx, yPx, ref);
      if (offset >= 0) {
        const hit = s.annotationAt(offset, s.chapterIndex);
        if (hit) {
          this.editing = cloneAnnotation(hit);
          this.noteDraft = hit.noteText;
          return;
        }
        const run = s.runAt(offset, s.chapterIndex);
        if (run && run.link) {
          this.handleLinkTap(run.link, run.script === 'sup');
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

  private handleLinkTap(href: string, fromSup: boolean): void {
    const s = this.session;
    const fromChapter = s.chapterIndex;
    s.inspectLink(fromChapter, href, fromSup).then((res: LinkInspectResult | null): void => {
      if (!res) {
        this.onToast('无法打开这个链接');
        return;
      }
      if (res.kind === 'external') {
        this.getUIContext().getPromptAction().showDialog({
          title: '打开外部链接',
          message: res.url,
          buttons: [
            { text: '在浏览器打开', color: Colors.blue },
            { text: '复制链接', color: Colors.slate600 },
            { text: '取消', color: Colors.slate400 }
          ]
        }).then((choice): void => {
          if (choice.index === 0) {
            const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
            ctx.openLink(res.url).catch((): void => {
              this.onToast('无法调起浏览器');
            });
          } else if (choice.index === 1) {
            const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, res.url);
            pasteboard.getSystemPasteboard().setData(data).then((): void => {
              this.onToast('链接已复制');
            }).catch((): void => {});
          }
        }).catch((): void => {});
        return;
      }
      if (res.kind === 'footnote') {
        this.footnote = res;
        return;
      }
      this.onBeforeJump();
      s.goTo(res.chapter, res.offset).catch((): void => {});
    }).catch((): void => {
      this.onToast('无法解析链接目标');
    });
  }

  // ------------------------------------------------------------------ 选区

  /** 长按选当前行；找不到行时退回句子范围。 */
  private lineRange(layout: ChapterLayout, offset: number): number[] {
    for (let i = 0; i < layout.blocks.length; i++) {
      const b: LaidBlock = layout.blocks[i];
      if (b.kind !== 'text' || b.blockLength <= 0) continue;
      const blockStart = b.blockStart;
      const blockEnd = blockStart + b.blockLength;
      if (offset < blockStart || offset > blockEnd) continue;
      for (let k = 0; k < b.lines.length; k++) {
        const line: LaidLine = b.lines[k];
        const start = blockStart + line.startIndex;
        const end = blockStart + line.endIndex;
        if (offset >= start && offset <= end + 1) {
          return [start, Math.max(start + 1, end)];
        }
      }
    }
    return sentenceRange(layout.text, offset, offset + 1);
  }

  private startSelection(xVp: number, yVp: number): void {
    const s = this.session;
    const layout = s.currentLayout();
    if (!layout || !this.ready) return;
    const yPx = (yVp - this.topPadVp) * this.density - this.marginVPx();
    if (yPx < 0 || yPx > this.pageH() * this.density) return;
    let pageOffset = 0;
    let localX = xVp - this.pageLeft();
    if (this.cols > 1 && localX > this.pageW()) {
      pageOffset = 1;
      localX -= this.pageW();
    }
    const pageIndex = Math.min(s.pageCount - 1, s.pageIndex + pageOffset);
    const ref: PageRef = { chapter: s.chapterIndex, page: pageIndex };
    const offset = s.hitTest(localX * this.density, yPx, ref);
    if (offset < 0) return;
    const existing = s.annotationAt(offset, s.chapterIndex);
    if (existing) {
      this.editing = cloneAnnotation(existing);
      this.noteDraft = existing.noteText;
      return;
    }
    const range = this.lineRange(layout, offset);
    if (range[1] <= range[0]) return;
    this.selChapter = s.chapterIndex;
    this.selPage = pageIndex - s.pageIndex;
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
    const page = s.pageIfCached({ chapter: this.selChapter, page: s.pageIndex + this.selPage })
      || s.currentPage();
    const pageX = this.pageLeft() + (this.selPage > 0 ? this.pageW() : 0);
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
          left: r.left / this.density + pageX,
          top: (Math.max(r.top, topPx) - topPx) / this.density,
          right: r.right / this.density + pageX,
          bottom: (Math.min(r.bottom, topPx + hPx) - topPx) / this.density
        };
        rects.push(one);
      }
      const ca = s.caretAt(this.selStart, this.selChapter);
      const cb = s.caretAt(this.selEnd, this.selChapter);
      if (ca && ca.top >= topPx - 1 && ca.top <= topPx + hPx) {
        handleA = { x: ca.left / this.density + pageX, y: (ca.top - topPx) / this.density };
      }
      if (cb && cb.bottom >= topPx - 1 && cb.bottom <= topPx + hPx + 1) {
        handleB = { x: cb.left / this.density + pageX, y: (cb.bottom - topPx) / this.density };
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
    const accent = this.theme().dark ? Colors.blueSoft : Colors.blue;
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
    const pageX = this.pageLeft() + (this.selPage > 0 ? this.pageW() : 0);
    const xPx = (base.x + dx - pageX) * this.density;
    // base.y 已经是相对于页顶的坐标（不含 topPadVp）；向行内偏移 8vp 确保命中文字行
    const sampleYVp = base.y + dy + (which === 'a' ? 8 : -8);
    const yPx = sampleYVp * this.density - this.marginVPx();
    const ref: PageRef = { chapter: s.chapterIndex, page: s.pageIndex + this.selPage };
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

  private lookupSelection(): void {
    const word = (this.selectedText() || '').trim();
    this.selActive = false;
    this.selRects = [];
    this.editing = null;
    if (word) this.onLookupWord(word);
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
  selectionHandleA() {
    // 起点把手：圆点在上、竖线在下，直接读 this.handleA 让 ArkUI 响应更新
    Column() {
      Column()
        .width(16)
        .height(16)
        .borderRadius(8)
        .backgroundColor(this.theme().dark ? Colors.blueSoft : Colors.blue)
        .border({ width: 1.5, color: Color.White })
      Column()
        .width(3)
        .height(18)
        .borderRadius(1.5)
        .backgroundColor(this.theme().dark ? Colors.blueSoft : Colors.blue)
    }
    .width(36)
    .height(40)
    .justifyContent(FlexAlign.End)
    .alignItems(HorizontalAlign.Center)
    .hitTestBehavior(HitTestMode.Block)
    .onTouch((e: TouchEvent): void => {
      e.stopPropagation();
    })
    .gesture(
      PanGesture({ fingers: 1, distance: 1 })
        .onActionStart((): void => {
          this.handleBase = { x: this.handleA.x, y: this.handleA.y };
        })
        .onActionUpdate((e: GestureEvent): void => {
          this.dragHandle('a', e.offsetX, e.offsetY);
        })
    )
    .position({ x: this.handleA.x - 18, y: this.handleA.y + this.topPadVp - 34 })
    .zIndex(12)
  }

  @Builder
  selectionHandleB() {
    // 终点把手：竖线在上、圆点在下，直接读 this.handleB 让 ArkUI 响应更新
    Column() {
      Column()
        .width(3)
        .height(18)
        .borderRadius(1.5)
        .backgroundColor(this.theme().dark ? Colors.blueSoft : Colors.blue)
      Column()
        .width(16)
        .height(16)
        .borderRadius(8)
        .backgroundColor(this.theme().dark ? Colors.blueSoft : Colors.blue)
        .border({ width: 1.5, color: Color.White })
    }
    .width(36)
    .height(40)
    .justifyContent(FlexAlign.Start)
    .alignItems(HorizontalAlign.Center)
    .hitTestBehavior(HitTestMode.Block)
    .onTouch((e: TouchEvent): void => {
      e.stopPropagation();
    })
    .gesture(
      PanGesture({ fingers: 1, distance: 1 })
        .onActionStart((): void => {
          this.handleBase = { x: this.handleB.x, y: this.handleB.y };
        })
        .onActionUpdate((e: GestureEvent): void => {
          this.dragHandle('b', e.offsetX, e.offsetY);
        })
    )
    .position({ x: this.handleB.x - 18, y: this.handleB.y + this.topPadVp - 6 })
    .zIndex(12)
  }

  private xf(which: string): LayerXform {
    // 点按翻页固定用书页翻转；拖动时仍尊重用户选的翻页模式
    const mode = this.programmatic ? 'curl' : this.mode();
    return layerXform(which, this.turning, mode, this.dragX, this.pageW());
  }

  private rotateOf(xf: LayerXform): RotateOptions {
    if (!xf.flip) {
      const plain: RotateOptions = { angle: 0 };
      return plain;
    }
    const flip: RotateOptions = { x: 0, y: 1, z: 0, angle: xf.angle, centerX: 0, centerY: '50%', perspective: 1000 };
    return flip;
  }

  private shadowOf(xf: LayerXform): ShadowOptions {
    if (!xf.shadow) {
      const none: ShadowOptions = { radius: 0, color: Color.Transparent, offsetX: 0, offsetY: 0 };
      return none;
    }
    const on: ShadowOptions = { radius: 18, color: Colors.scrim33, offsetX: -6, offsetY: 0 };
    return on;
  }

  @Builder
  curLayer() {
    Stack({ alignContent: Alignment.TopStart }) {
      this.curImage()
      if (this.xf('cur').flip) {
        Column()
          .width('100%')
          .height('100%')
          .linearGradient({ angle: 90, colors: [[Colors.scrim40, 0], [Color.Transparent, 0.55]] })
          .opacity(Math.min(0.55, Math.abs(this.xf('cur').angle) / 180))
      }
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
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.other) {
        Image(this.other)
          .width(this.pageW())
          .height(this.pageH())
          .interpolation(ImageInterpolation.None)
          .draggable(false)
      }
      if (this.xf('other').flip) {
        Column()
          .width('100%')
          .height('100%')
          .linearGradient({ angle: 90, colors: [[Color.Transparent, 0.45], [Colors.scrim40, 1]] })
          .opacity(Math.min(0.35, Math.abs(this.xf('other').angle) / 180))
      }
    }
    .width(this.pageW())
    .height(this.pageH())
    .translate({ x: this.xf('other').x })
    .rotate(this.rotateOf(this.xf('other')))
    .shadow(this.shadowOf(this.xf('other')))
    .visibility(this.xf('other').show ? Visibility.Visible : Visibility.Hidden)
  }

  private gpuTopPad(): number {
    return Math.max(0, Math.min(this.topPadVp, 36));
  }

  private gpuBotPad(): number {
    return Math.max(0, Math.min(this.bottomPadVp, 36));
  }

  @Builder
  gpuCurlLayer() {
    XComponent({
      id: 'prism_curl_surface',
      type: XComponentType.SURFACE,
      libraryname: 'prismreader',
      controller: this.curlController
    })
      .width(this.contentW())
      .height(this.pageH() + this.gpuTopPad() + this.gpuBotPad())
      .position({ x: this.pageLeft(), y: this.topPadVp - this.gpuTopPad() })
      .onLoad((): void => {
        this.gpuCurlReady = true;
      })
      .onDestroy((): void => {
        this.gpuCurlReady = false;
      })
      .visibility(this.gpuCurlActive ? Visibility.Visible : Visibility.Hidden)
      .zIndex(20)
      .hitTestBehavior(HitTestMode.None)
  }

  private async waitGpuSurface(): Promise<boolean> {
    if (this.gpuCurlReady) return true;
    for (let i = 0; i < 30; i++) {
      if (this.gpuCurlReady) return true;
      await this.sleep(16);
    }
    return this.gpuCurlReady;
  }

  private async pixelsOf(pm: image.PixelMap): Promise<ArrayBuffer | null> {
    try {
      const info = pm.getImageInfoSync();
      const buf = new ArrayBuffer(info.stride * info.size.height);
      await pm.readPixelsToBuffer(buf);
      return buf;
    } catch (e) {
      log('read pixels failed', e as Error);
      return null;
    }
  }

  /** 生成与当前阅读主题纸色一致的空白页像素缓冲（用于全书末页单页落空时兜底）。 */
  private blankPaperBuffer(width: number, height: number, stride: number, isBgra: boolean): ArrayBuffer {
    const buf = new ArrayBuffer(stride * height);
    const bytes = new Uint8Array(buf);
    const rgb = hexToRgb(this.theme().paper);
    const b0 = isBgra ? rgb[2] : rgb[0];
    const b1 = rgb[1];
    const b2 = isBgra ? rgb[0] : rgb[2];
    for (let y = 0; y < height; y++) {
      const row = y * stride;
      for (let x = 0; x < width; x++) {
        const off = row + x * 4;
        bytes[off] = b0;
        bytes[off + 1] = b1;
        bytes[off + 2] = b2;
        bytes[off + 3] = 255;
      }
    }
    return buf;
  }

  /** 为 GPU 32 切片柔性 3D 翻页准备 4 张页面纹理并上传。 */
  private async prepareGpuFlip(backward: boolean): Promise<boolean> {
    const s = this.session;
    const singlePage = this.cols <= 1;
    if (!this.cur) return false;

    const info = this.cur.getImageInfoSync();
    const w = info.size.width;
    const h = info.size.height;
    const stride = info.stride;
    const isBgra = info.pixelFormat === image.PixelMapFormat.BGRA_8888;
    const rgb = hexToRgb(this.theme().paper);
    const paperR = rgb[0] / 255;
    const paperG = rgb[1] / 255;
    const paperB = rgb[2] / 255;

    let leftBuf: ArrayBuffer | null = null;
    let rightBuf: ArrayBuffer | null = null;
    let frontBuf: ArrayBuffer | null = null;
    let backBuf: ArrayBuffer | null = null;

    if (singlePage) {
      const targetRef = s.relativeRef(backward ? -1 : 1);
      if (!targetRef) return false;
      const targetPm = s.bitmap(targetRef);
      if (!targetPm) return false;
      const curBuf = await this.pixelsOf(this.cur);
      const targetBuf = await this.pixelsOf(targetPm);
      if (!curBuf || !targetBuf) return false;
      leftBuf = curBuf;
      if (backward) {
        rightBuf = curBuf;
        frontBuf = targetBuf;
        backBuf = targetBuf;
      } else {
        rightBuf = targetBuf;
        frontBuf = curBuf;
        backBuf = curBuf;
      }
    } else {
      if (!backward) {
        if (!this.right) return false;
        const backRef = s.relativeRef(2);
        if (!backRef) return false;
        const backPm = s.bitmap(backRef, 'left');
        if (!backPm) return false;
        const underRef = s.relativeRef(3);
        const underPm = underRef ? s.bitmap(underRef, 'right') : null;

        leftBuf = await this.pixelsOf(this.cur);
        frontBuf = await this.pixelsOf(this.right);
        backBuf = await this.pixelsOf(backPm);
        rightBuf = underPm ? await this.pixelsOf(underPm) : this.blankPaperBuffer(w, h, stride, isBgra);
      } else {
        const underRef = s.relativeRef(-2);
        const prevRightRef = s.relativeRef(-1);
        if (!underRef || !prevRightRef) return false;
        const underPm = s.bitmap(underRef, 'left');
        const prevRightPm = s.bitmap(prevRightRef, 'right');
        if (!underPm || !prevRightPm) return false;

        leftBuf = await this.pixelsOf(underPm);
        rightBuf = this.right ? await this.pixelsOf(this.right) : this.blankPaperBuffer(w, h, stride, isBgra);
        frontBuf = await this.pixelsOf(prevRightPm);
        backBuf = await this.pixelsOf(this.cur);
      }
    }

    if (!leftBuf || !rightBuf || !frontBuf || !backBuf) return false;
    const ready = await this.waitGpuSurface();
    if (!ready) return false;

    const totalH = Math.max(1, this.pageH() + this.gpuTopPad() + this.gpuBotPad());
    const topPadFrac = this.gpuTopPad() / totalH;
    const botPadFrac = this.gpuBotPad() / totalH;

    const ok = prismNative.uploadPageCurl(
      leftBuf, rightBuf, frontBuf, backBuf,
      w, h, stride, singlePage, this.theme().dark, isBgra,
      paperR, paperG, paperB, topPadFrac, botPadFrac
    );
    return ok;
  }

  /** 执行 GPU 柔性 3D 翻页动画（硬件 VSync 锁帧 + 三次缓出 + 落定阻尼余振波浪）。 */
  private async animateGpuFlip(shouldComplete: boolean, speed: number): Promise<void> {
    this.stopGpuSync();
    this.gpuAnimating = true;
    const backward = this.gpuBackward;
    const startProg = this.gpuProgress;
    const targetProg = shouldComplete ? 1 : 0;
    const touchY = this.gpuTouchYNorm;
    const speedBoost = Math.min(180, Math.max(0, speed) * 80);
    const duration = shouldComplete
      ? Math.max(400, Math.round(640 - speedBoost))
      : Math.max(240, Math.round(380 - speedBoost * 0.4));
    const settleSign = (!backward ? -1 : 1) * (shouldComplete ? 1 : -1);

    if (shouldComplete) {
      PageTurnFeedback.play(this.getUIContext().getHostContext() as common.UIAbilityContext);
    }

    const startTime = Date.now();
    await new Promise<void>((resolve: () => void): void => {
      let finished = false;
      const done = (): void => {
        if (finished) return;
        finished = true;
        this.stopGpuSync();
        resolve();
      };
      const stepFrame = (): void => {
        if (finished) return;
        const t = Math.min(1, (Date.now() - startTime) / duration);
        const mainT = Math.min(1, t / 0.78);
        const ease = 1 - Math.pow(1 - mainT, 3);
        const currentProg = startProg + (targetProg - startProg) * ease;

        let settleWave = 0;
        if (t > 0.65) {
          const tailT = (t - 0.65) / 0.35;
          settleWave = settleSign * Math.sin(tailT * Math.PI * 2) * Math.exp(-tailT * 2.6);
        }

        this.gpuProgress = currentProg;
        prismNative.setCurlState(currentProg, settleWave, backward, touchY);
        if (t >= 1) {
          done();
        }
      };

      try {
        const sync = displaySync.create();
        sync.setExpectedFrameRateRange({ expected: 120, min: 60, max: 120 });
        sync.on('frame', (_info: displaySync.IntervalInfo): void => {
          stepFrame();
        });
        this.gpuAnimSync = sync;
        sync.start();
      } catch (_e) {
        // 回退定时驱动（如预览器不支持 displaySync）
        const fallback = setInterval((): void => {
          stepFrame();
          if (finished) clearInterval(fallback);
        }, 16);
      }
    });

    if (shouldComplete) {
      const changed = await this.session.step(backward ? -this.stepSize() : this.stepSize());
      await this.sleep(16);
      if (!changed) {
        this.onToast(backward ? '已经是第一页了' : '已经是最后一页了');
      }
    }
    this.gpuCurlActive = false;
    this.gpuPrepared = false;
    this.gpuAnimating = false;
    this.gpuProgress = 0;
  }

  /** 点按 / 轻扫触发的一次性 GPU 柔性 3D 翻页。 */
  private async runGpuFlip(backward: boolean, speed: number): Promise<boolean> {
    if (this.gpuAnimating || this.gpuDragging || this.gpuPreparing) return false;
    this.gpuPreparing = true;
    this.gpuBackward = backward;
    this.gpuProgress = 0.01;
    this.gpuTouchYNorm = 0.55;
    const ok = await this.prepareGpuFlip(backward);
    this.gpuPreparing = false;
    if (!ok) return false;
    this.gpuPrepared = true;
    this.gpuCurlActive = true;
    prismNative.setCurlState(0.01, 0, backward, this.gpuTouchYNorm);
    await this.animateGpuFlip(true, speed);
    return true;
  }

  /** 实时跟手拖动翻页（双页对开 & 单页仿真翻页共用）。 */
  private handleGpuDragMove(dx: number, touchYVp: number): void {
    if (this.gpuAnimating) return;
    const h = Math.max(1, this.pageH());
    const relY = ((touchYVp - this.topPadVp) / h) * 2 - 1;
    this.gpuTouchYNorm = Math.max(-0.85, Math.min(0.85, relY));

    if (!this.gpuDragging) {
      if (Math.abs(dx) < DRAG_SLOP) return;
      const backward = dx > 0;
      if (backward && !this.session.relativeRef(-this.stepSize()) && !this.session.relativeRef(-1)) {
        return;
      }
      if (!backward && !this.session.relativeRef(this.stepSize()) && !this.session.relativeRef(1)) {
        return;
      }
      this.gpuDragging = true;
      this.gpuBackward = backward;
      this.gpuPrepared = false;
      this.gpuPreparing = true;
      this.gpuProgress = 0.01;
      const seq = ++this.gpuDragSeq;
      this.prepareGpuFlip(backward).then((ok: boolean): void => {
        if (seq !== this.gpuDragSeq) return;
        this.gpuPreparing = false;
        if (!ok) {
          this.gpuDragging = false;
          this.gpuCurlActive = false;
          return;
        }
        this.gpuPrepared = true;
        this.gpuCurlActive = true;
        prismNative.setCurlState(this.gpuProgress, 0, this.gpuBackward, this.gpuTouchYNorm);
      }).catch((): void => {
        if (seq !== this.gpuDragSeq) return;
        this.gpuPreparing = false;
        this.gpuDragging = false;
        this.gpuCurlActive = false;
      });
    }

    const span = Math.max(120, this.contentW() * 0.78);
    const raw = this.gpuBackward ? (dx / span) : (-dx / span);
    this.gpuProgress = Math.max(0.01, Math.min(0.99, raw));
    if (this.gpuPrepared) {
      prismNative.setCurlState(this.gpuProgress, 0, this.gpuBackward, this.gpuTouchYNorm);
    }
  }

  private handleGpuDragEnd(dx: number): void {
    this.gpuDragging = false;
    const seq = this.gpuDragSeq;
    const forward = !this.gpuBackward;
    const sameDir = forward ? this.dragVelocity < 0 : this.dragVelocity > 0;
    const fast = sameDir && Math.abs(this.dragVelocity) > 0.35;
    const shouldComplete = this.gpuProgress > 0.30 || fast;
    const speed = Math.abs(this.dragVelocity);

    if (this.gpuPrepared) {
      this.animateGpuFlip(shouldComplete, speed).catch((): void => {});
    } else if (this.gpuPreparing) {
      // 纹理仍在异步读取：如果用户快速划过，直接取消本次准备并退回一次性翻页
      this.gpuDragSeq = seq + 1;
      this.gpuPreparing = false;
      this.gpuCurlActive = false;
      if (shouldComplete || Math.abs(dx) > 40) {
        this.turnBy(forward ? 1 : -1, speed).catch((): void => {});
      }
    }
  }

  private handleGpuDragCancel(): void {
    this.gpuDragging = false;
    this.gpuDragSeq++;
    this.gpuPreparing = false;
    if (this.gpuPrepared) {
      this.animateGpuFlip(false, 0.3).catch((): void => {});
    } else {
      this.gpuCurlActive = false;
      this.gpuPrepared = false;
    }
  }

  private canTurnPrev(): boolean {
    return this.session.pageIndex > 0 || this.session.chapterIndex > 0;
  }

  private canTurnNext(): boolean {
    const s = this.session;
    return s.pageIndex + this.stepSize() < s.pageCount || s.chapterIndex + 1 < s.chapterCount;
  }

  /** 左下 / 右下柔性贝塞尔卷角提示（复刻 HTML corner-peel）。 */
  @Builder
  cornerHint(side: string) {
    if ((side === 'left' && this.canTurnPrev()) || (side === 'right' && this.canTurnNext())) {
      Stack() {
        // 下方露出的下一页底色三角
        Path()
          .width(56)
          .height(56)
          .commands(side === 'right' ? 'M 56 5 L 56 56 L 5 56 Z' : 'M 0 5 L 0 56 L 51 56 Z')
          .fill(this.theme().paper)
        // 卷角下方折痕阴影
        Path()
          .width(56)
          .height(56)
          .commands(side === 'right' ? 'M 56 5 L 56 56 L 5 56 Z' : 'M 0 5 L 0 56 L 51 56 Z')
          .fill(Colors.scrim20)
        // 柔性贝塞尔卷起纸背
        Path()
          .width(56)
          .height(56)
          .commands(side === 'right'
            ? 'M 56 5 C 40 12, 25 15, 12 12 C 15 25, 12 40, 5 56 Q 32 32, 56 5 Z'
            : 'M 0 5 C 16 12, 31 15, 44 12 C 41 25, 44 40, 51 56 Q 24 32, 0 5 Z')
          .fill(this.theme().bar)
          .stroke(this.theme().line)
          .strokeWidth(0.7)
          .shadow({ radius: 7, color: Colors.scrim33, offsetX: side === 'right' ? -3 : 3, offsetY: -3 })
      }
      .width(56)
      .height(56)
      .position({ x: side === 'right' ? this.contentW() - 56 : 0, y: this.pageH() - 56 })
      .scale({
        x: side === 'right' ? this.peelRight : this.peelLeft,
        y: side === 'right' ? this.peelRight : this.peelLeft,
        centerX: side === 'right' ? '100%' : '0%',
        centerY: '100%'
      })
      .opacity(side === 'right' ? this.peelRight : this.peelLeft)
      .onHover((on: boolean): void => {
        if (this.gpuCurlActive || this.gpuAnimating || this.gpuDragging) return;
        this.getUIContext().animateTo({ duration: 200, curve: Curve.EaseOut }, (): void => {
          if (side === 'right') this.peelRight = on ? 1 : 0;
          else this.peelLeft = on ? 1 : 0;
        });
      })
      .onClick((): void => {
        if (side === 'right') this.peelRight = 0;
        else this.peelLeft = 0;
        this.turnBy(side === 'right' ? 1 : -1, 0.8).catch((): void => {});
      })
      .zIndex(10)
      .hitTestBehavior(HitTestMode.Transparent)
    }
  }

  @Builder
  pagedArea() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.cols > 1) {
        // 双页对开：无缝拼接左页 + 右页，由中缝渐变阴影与内折暗角呈现真实书本立体感
        if (this.right) {
          Row() {
            Column() {
              if (this.flippingBack && this.flipUnderLeft) {
                Image(this.flipUnderLeft)
                  .width(this.pageW())
                  .height(this.pageH())
                  .interpolation(ImageInterpolation.None)
                  .draggable(false)
              } else {
                this.curImage()
              }
            }
            .width(this.pageW())
            .height(this.pageH())
            Column() {
              if (this.flippingSpread && this.flipUnder) {
                Image(this.flipUnder)
                  .width(this.pageW())
                  .height(this.pageH())
                  .interpolation(ImageInterpolation.None)
                  .draggable(false)
              } else {
                this.rightImage()
              }
            }
            .width(this.pageW())
            .height(this.pageH())
          }
          if (!this.flippingSpread && !this.flippingBack && !this.gpuCurlActive) {
            this.cornerHint('left')
            this.cornerHint('right')
          }
          // 回退 3D 翻折投射阴影
          if (this.flipShadowLeft > 0.01) {
            Column()
              .width(this.pageW())
              .height(this.pageH())
              .linearGradient({ angle: 90, colors: [[Color.Transparent, 0.35], [Colors.scrim40, 1]] })
              .opacity(this.flipShadowLeft)
              .position({ x: 0, y: 0 })
              .zIndex(6)
              .hitTestBehavior(HitTestMode.None)
          }
          if (this.flipShadowRight > 0.01) {
            Column()
              .width(this.pageW())
              .height(this.pageH())
              .linearGradient({ angle: 270, colors: [[Color.Transparent, 0.35], [Colors.scrim40, 1]] })
              .opacity(this.flipShadowRight)
              .position({ x: this.pageW(), y: 0 })
              .zIndex(6)
              .hitTestBehavior(HitTestMode.None)
          }
          if (this.flippingSpread && this.flipFrom) {
            Image(this.flipFrom)
              .width(this.pageW())
              .height(this.pageH())
              .interpolation(ImageInterpolation.None)
              .draggable(false)
              .position({ x: this.pageW(), y: 0 })
              .rotate({ x: 0, y: 1, z: 0, angle: this.flipAngle, centerX: 0, centerY: '50%', perspective: 1000 })
              .shadow({ radius: 18, color: Colors.scrim33, offsetX: -6, offsetY: 0 })
              .zIndex(8)
          }
          if (this.flippingBack && this.flipFromLeft) {
            Image(this.flipFromLeft)
              .width(this.pageW())
              .height(this.pageH())
              .interpolation(ImageInterpolation.None)
              .draggable(false)
              .position({ x: 0, y: 0 })
              .rotate({ x: 0, y: 1, z: 0, angle: this.flipBackAngle, centerX: '100%', centerY: '50%', perspective: 1000 })
              .shadow({ radius: 18, color: Colors.scrim33, offsetX: 6, offsetY: 0 })
              .zIndex(8)
          }
        } else {
          // 本章只剩单页（如卷扉页/末页）：保持在左页对齐，右页自然留白，与真实实体书和 GPU 翻页完全一致
          Row() {
            Column() {
              this.curImage()
            }
            .width(this.pageW())
            .height(this.pageH())
          }
          .width('100%')
          .justifyContent(FlexAlign.Start)
        }
      } else if (this.cur || this.other) {
        if (topLayer(this.turning, this.programmatic ? 'curl' : this.mode()) === 'cur') {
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
    .opacity(this.pageFade)
    .scale({ x: this.pageScale, y: this.pageScale })
    .translate({ x: this.pageShift })
    .rotate({ x: 0, y: 1, z: 0, angle: this.pageTilt, centerX: '50%', centerY: '50%', perspective: 1200 })
    .margin({ top: this.topPadVp, left: this.pageLeft() })
  }

  @Builder
  scrollArea() {
    List({ scroller: this.scrollScroller }) {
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
    .cachedCount(2)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .onScrollIndex((first: number) => {
      if (this.ready && first !== this.session.pageIndex) {
        this.scrollFromUser = true;
        this.session.setPage(first);
      }
    })
    .margin({ top: this.topPadVp, left: this.pageLeft() })
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.mode() === 'scroll') {
        this.scrollArea()
      } else {
        this.pagedArea()
      }

      // 常驻 GPU 柔性 3D 翻页 Surface：置于根容器以获得上下 3D 拱起溢出空间
      if (this.ready && this.useGpuCurl()) {
        this.gpuCurlLayer()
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
        this.selectionHandleA()
        this.selectionHandleB()
      }

      // 选区操作条 / 已有划线的操作条
      if ((this.selActive || this.editing) && !this.noteEditing) {
        this.selectionToolbar()
      }

      // 脚注浮层卡片
      if (this.footnote) {
        this.footnotePopover()
      }

      // 全屏插图灯箱
      if (this.lightboxOpen) {
        this.imageLightbox()
      }

      // 批注编辑
      if (this.noteEditing && this.editing) {
        Column() {
          this.noteEditor()
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor(Colors.scrim40)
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
  footnotePopover() {
    Column() {
      Column({ space: 10 }) {
        Row() {
          Text(this.footnote ? this.footnote.title : '注释')
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme().ink)
          Blank()
          Text('关闭')
            .fontSize(13)
            .fontColor(this.theme().sub)
            .padding({ left: 8, top: 4, bottom: 4 })
            .onClick((): void => {
              this.footnote = null;
            })
        }
        .width('100%')

        Scroll() {
          Text(this.footnote ? this.footnote.body : '')
            .fontSize(14)
            .lineHeight(22)
            .fontColor(this.theme().ink)
            .width('100%')
        }
        .constraintSize({ maxHeight: 200 })
        .scrollBar(BarState.Off)

        Row({ space: 12 }) {
          Blank()
          Text('跳到正文出处 ›')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(ReaderThemes.accent(this.theme()))
            .padding({ top: 4, bottom: 2 })
            .onClick((): void => {
              const target = this.footnote;
              this.footnote = null;
              if (target && target.chapter >= 0) {
                this.onBeforeJump();
                this.session.goTo(target.chapter, target.offset).catch((): void => {});
              }
            })
        }
        .width('100%')
      }
      .width('88%')
      .constraintSize({ maxWidth: 480 })
      .padding(16)
      .borderRadius(14)
      .backgroundColor(this.theme().bar)
      .border({ width: 0.8, color: this.theme().line })
      .shadow({ radius: 20, color: Colors.scrim33, offsetY: 6 })
      .onClick((): void => {})
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(Colors.scrim20)
    .zIndex(18)
    .onTouch((e: TouchEvent): void => {
      e.stopPropagation();
    })
    .onClick((): void => {
      this.footnote = null;
    })
  }

  @Builder
  imageLightbox() {
    Stack({ alignContent: Alignment.TopEnd }) {
      Column() {
        Image(this.lightboxPath)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .scale({ x: this.lightboxZoom, y: this.lightboxZoom, centerX: '50%', centerY: '50%' })
          .translate({ x: this.lightboxPanX, y: this.lightboxPanY })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .gesture(
        GestureGroup(GestureMode.Exclusive,
          TapGesture({ count: 2 }).onAction((): void => {
            this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, (): void => {
              if (this.lightboxZoom > 1.2) {
                this.lightboxZoom = 1;
                this.lightboxPanX = 0;
                this.lightboxPanY = 0;
              } else {
                this.lightboxZoom = 2.4;
              }
            });
          }),
          TapGesture({ count: 1 }).onAction((): void => {
            this.lightboxOpen = false;
          }),
          PinchGesture({ fingers: 2 })
            .onActionStart((): void => {
              this.lightboxBaseZoom = this.lightboxZoom;
            })
            .onActionUpdate((e: GestureEvent): void => {
              this.lightboxZoom = Math.min(4.5, Math.max(0.8, this.lightboxBaseZoom * e.scale));
              if (this.lightboxZoom <= 1.02) {
                this.lightboxPanX = 0;
                this.lightboxPanY = 0;
              }
            }),
          PanGesture({ fingers: 1, distance: 4, direction: this.lightboxZoom > 1.05 ? PanDirection.All : PanDirection.None })
            .onActionStart((): void => {
              this.lightboxBaseX = this.lightboxPanX;
              this.lightboxBaseY = this.lightboxPanY;
            })
            .onActionUpdate((e: GestureEvent): void => {
              this.lightboxPanX = this.lightboxBaseX + e.offsetX;
              this.lightboxPanY = this.lightboxBaseY + e.offsetY;
            })
        )
      )

      if (this.lightboxAlt) {
        Text(this.lightboxAlt)
          .fontSize(12)
          .fontColor(Color.White)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .borderRadius(12)
          .backgroundColor(Colors.scrim40)
          .position({ x: 16, y: this.topPadVp + 12 })
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }

      SymbolGlyph($r('sys.symbol.xmark_circle_fill'))
        .fontSize(30)
        .fontColor([Color.White])
        .padding(12)
        .margin({ top: this.topPadVp + 4, right: 8 })
        .onClick((): void => {
          this.lightboxOpen = false;
        })
        .accessibilityText('关闭大图')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Colors.nightPaper)
    .zIndex(25)
    .onTouch((e: TouchEvent): void => {
      e.stopPropagation();
    })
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
      this.toolLabel('查词', (): void => this.lookupSelection())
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
    .shadow({ radius: 16, color: Colors.scrim20, offsetY: 4 })
    .position({
      x: Math.max(12, Math.min(this.viewW - 384, this.viewW / 2 - 192)),
      y: this.selActive
        ? (this.selAbove ? Math.max(this.topPadVp + 4, this.handleA.y + this.topPadVp - 84) : this.handleB.y + this.topPadVp + 38)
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
      TextArea({ text: this.noteDraft, placeholder: '写下你的想法…', controller: this.noteCtrl })
        .fontSize(15)
        .height(120)
        .backgroundColor(this.theme().paper)
        .fontColor(this.theme().ink)
        .placeholderColor(this.theme().sub)
        .onChange((v: string): void => {
          this.noteDraft = v;
          this.noteCtrl.caretPosition(v.length);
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
          .backgroundColor(this.theme().dark ? Colors.bluePressed : Colors.blue)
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
