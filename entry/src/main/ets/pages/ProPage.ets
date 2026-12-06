import { Colors } from '../common/Colors';
import { AppConstants } from '../common/Constants';
import { NavHeaderBar } from '../components/NavHeaderBar';
import { AppStore } from '../services/AppStore';
import { IapActionResult, IapCatalog, IapService } from '../services/IapService';

interface Benefit {
  icon: Resource;
  title: string;
}

/** Pro 购买页：一次买断，三端通用。只在用户主动进入时展示，不做启动弹窗。 */
@Entry
@ComponentV2
struct ProPage {
  @Local store: AppStore = AppStore.getInstance();
  @Local catalog: IapCatalog | null = null;
  @Local loading: boolean = true;
  @Local buying: boolean = false;
  @Local note: string = '';

  private benefits: Benefit[] = [
    { icon: $r('sys.symbol.textformat'), title: '导入本机字体' },
    { icon: $r('sys.symbol.rectangle_on_rectangle'), title: 'PDF 智能切白边' },
    { icon: $r('sys.symbol.moon'), title: 'PDF 夜间反色' },
    { icon: $r('sys.symbol.doc_text'), title: '笔记导出 Markdown' },
    { icon: $r('sys.symbol.flame'), title: '阅读统计' }
  ];

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    const ctx = this.store.getContext();
    if (!ctx) return;
    this.loading = true;
    const catalog = await IapService.queryProducts(ctx);
    this.catalog = catalog;
    this.loading = false;
    if (!this.store.isPro && IapService.isSupported()) {
      const silentRestore = await IapService.restorePurchases(ctx);
      if (silentRestore.success) {
        await this.store.setProActive(true);
        this.note = silentRestore.message;
        return;
      }
    }
    if (!catalog.available && catalog.error) {
      this.note = catalog.error;
    }
  }

  private price(): string {
    return this.catalog && this.catalog.fromStore ? this.catalog.item.priceText : '';
  }

  private available(): boolean {
    return this.catalog !== null && this.catalog.available;
  }

  private async buy(): Promise<void> {
    if (this.buying) return;
    const ctx = this.store.getContext();
    if (!ctx) return;
    if (!this.available()) {
      this.note = this.catalog?.error || '商品暂不可用，请稍后重试';
      return;
    }
    this.buying = true;
    this.note = '正在处理…';
    const res: IapActionResult = await IapService.purchase(ctx);
    this.buying = false;
    this.note = res.message;
    if (res.success) {
      await this.store.setProActive(true);
    } else if (res.alreadyOwned) {
      await this.restore();
    }
  }

  private async restore(): Promise<void> {
    if (this.buying) return;
    const ctx = this.store.getContext();
    if (!ctx) return;
    this.buying = true;
    this.note = '正在恢复…';
    const res = await IapService.restorePurchases(ctx);
    this.buying = false;
    this.note = res.message;
    if (res.success) {
      await this.store.setProActive(true);
    }
  }

  private unsupported(): boolean {
    return !IapService.isSupported();
  }

  @Builder
  hero() {
    Column({ space: 6 }) {
      SymbolGlyph(this.store.isPro ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.crown_fill'))
        .fontSize(34)
        .fontColor([Colors.goldLight])
      Text(this.store.isPro ? '已解锁棱镜阅读器 Pro' : '一次买断 · 永久使用')
        .fontSize(21)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
      Text(this.store.isPro ? '已解锁' : (this.price() ? `${this.price()} · 三端通用` : '三端通用'))
        .fontSize(12)
        .fontColor(Colors.bluePale)
    }
    .width('100%')
    .padding({ top: 24, bottom: 24 })
    .borderRadius(16)
    .linearGradient({ angle: 145, colors: [[Colors.blueDeep, 0.0], [Colors.blue, 1.0]] })
  }

  @Builder
  benefitRow(b: Benefit) {
    Row({ space: 12 }) {
      Column() {
        SymbolGlyph(b.icon)
          .fontSize(22)
          .fontColor([$r('app.color.accent_blue')])
      }
      .width(44)
      .height(44)
      .borderRadius(14)
      .backgroundColor($r('app.color.nav_active_bg'))
      .justifyContent(FlexAlign.Center)

      Text(b.title)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ top: 12, bottom: 12 })
  }

  private buyLabel(): string {
    if (this.buying) return '处理中…';
    if (this.loading) return '正在获取商品…';
    if (!this.available()) return '暂不可用';
    return this.price() ? `立即解锁 ${this.price()}` : '立即解锁';
  }

  build() {
    Column() {
      NavHeaderBar({
        title: '棱镜阅读器 Pro', subtitle: '一次买断 · 永久使用',
        onBack: (): void => {
          this.getUIContext().getRouter().back();
        }
      })

      Row() {
        this.content()
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg_primary'))
  }

  @Builder
  content() {
    Scroll() {
      Column() {
        this.hero()

        Column() {
          ForEach(this.benefits, (b: Benefit, i: number) => {
            this.benefitRow(b)
            if (i < this.benefits.length - 1) {
              Divider().strokeWidth(0.6).color($r('app.color.divider')).margin({ left: 56 })
            }
          }, (b: Benefit): string => b.title)
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 8 })
        .margin({ top: 16 })
        .borderRadius(20)
        .backgroundColor($r('app.color.bg_secondary'))
        .border({ width: 0.8, color: $r('app.color.border_subtle') })

        if (!this.store.isPro) {
          if (this.available()) {
            Button(this.buyLabel())
              .width('100%')
              .height(50)
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor(Color.White)
              .borderRadius(14)
              .linearGradient({ angle: 135, colors: [[Colors.goldDeep, 0.0], [Colors.gold, 1.0]] })
              .enabled(!this.buying)
              .margin({ top: 18 })
              .onClick((): void => {
                this.buy();
              })
          } else {
            Button(this.buyLabel())
              .width('100%')
              .height(50)
              .fontSize(16)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_secondary'))
              .backgroundColor($r('app.color.fill_subtle'))
              .borderRadius(14)
              .enabled(false)
              .margin({ top: 18 })
              .accessibilityText('暂不可用')
          }

          if (!this.unsupported() && !this.available() && !this.loading) {
            Text('重试')
              .fontSize(13)
              .fontColor($r('app.color.accent_blue'))
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: 10, bottom: 4 })
              .onClick((): void => {
                this.load();
              })
          }

          if (!this.unsupported()) {
            Text('恢复购买')
              .fontSize(13)
              .fontColor($r('app.color.accent_blue'))
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: 14, bottom: 14 })
              .onClick((): void => {
                this.restore();
              })
          }
        } else {
          Button('返回书架')
            .width('100%')
            .height(46)
            .fontSize(15)
            .fontColor(Color.White)
            .backgroundColor($r('app.color.accent_solid'))
            .borderRadius(12)
            .margin({ top: 18 })
            .onClick((): void => {
              this.getUIContext().getRouter().back();
            })
        }

        if (this.note) {
          Text(this.note)
            .fontSize(12)
            .lineHeight(18)
            .fontColor(this.store.isPro ? $r('app.color.success') : $r('app.color.text_secondary'))
            .textAlign(TextAlign.Center)
            .width('100%')
            .padding({ top: 10 })
        }

      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 8 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .align(Alignment.TopStart)
  }
}
