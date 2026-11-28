import { promptAction } from '@kit.ArkUI';
import { AppConstants } from '../common/Constants';
import { NavHeaderBar } from '../components/NavHeaderBar';
import { AppStore } from '../services/AppStore';
import { IapActionResult, IapCatalog, IapService } from '../services/IapService';

interface Benefit {
  icon: Resource;
  title: string;
  desc: string;
}

/** Pro 购买页：一次买断，三端通用。只在用户主动进入时展示，不做启动弹窗。 */
@Entry
@ComponentV2
struct ProPage {
  @Local store: AppStore = AppStore.getInstance();
  @Local catalog: IapCatalog | null = null;
  @Local buying: boolean = false;
  @Local note: string = '';

  private benefits: Benefit[] = [
    { icon: $r('sys.symbol.textformat'), title: '导入本机字体', desc: 'TTF / OTF 用于正文' },
    { icon: $r('sys.symbol.rectangle_on_rectangle'), title: 'PDF 智能切白边', desc: '扫描版文献自动去留白' },
    { icon: $r('sys.symbol.moon'), title: 'PDF 夜间反色', desc: '关灯看论文不刺眼' },
    { icon: $r('sys.symbol.doc_text'), title: '笔记导出 Markdown', desc: '导出到 Obsidian / Notion' },
    { icon: $r('sys.symbol.flame'), title: '阅读统计', desc: '每日时长与 20 周热力图' }
  ];

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    const ctx = this.store.getContext();
    if (!ctx) return;
    this.catalog = await IapService.queryProducts(ctx);
  }

  private price(): string {
    return this.catalog ? this.catalog.item.priceText : AppConstants.PRO_PRICE_TEXT;
  }

  private originalPrice(): string {
    return this.catalog ? this.catalog.item.originalPriceText : '';
  }

  private async buy(): Promise<void> {
    if (this.buying) return;
    const ctx = this.store.getContext();
    if (!ctx) return;
    this.buying = true;
    this.note = '正在打开华为收银台…';
    const res: IapActionResult = await IapService.purchase(ctx);
    this.buying = false;
    this.note = res.message;
    if (res.success) {
      await this.store.setProActive(true);
    }
  }

  private async restore(): Promise<void> {
    if (this.buying) return;
    const ctx = this.store.getContext();
    if (!ctx) return;
    this.buying = true;
    this.note = '正在查询当前账号的买断记录…';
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

  private unavailable(): void {
    promptAction.showToast({
      message: '当前设备不支持应用内购买；请在安装华为应用市场的真机上购买或恢复',
      duration: 2600
    });
  }

  @Builder
  hero() {
    Column({ space: 6 }) {
      SymbolGlyph(this.store.isPro ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.crown_fill'))
        .fontSize(34)
        .fontColor(['#FDE68A'])
      Text(this.store.isPro ? '已解锁棱镜阅读 Pro' : '一次买断 · 永久使用')
        .fontSize(21)
        .fontWeight(FontWeight.Bold)
        .fontColor(Color.White)
      Text(this.store.isPro ? '同一华为账号下，手机 / 平板 / 电脑通用' : `${this.price()} · 手机 / 平板 / 鸿蒙电脑三端通用`)
        .fontSize(12)
        .fontColor('#DCE6FA')
    }
    .width('100%')
    .padding({ top: 24, bottom: 24 })
    .borderRadius(16)
    .linearGradient({ angle: 145, colors: [['#1E3A8A', 0.0], ['#2563EB', 1.0]] })
  }

  @Builder
  benefitRow(b: Benefit) {
    Row({ space: 12 }) {
      Column() {
        SymbolGlyph(b.icon)
          .fontSize(19)
          .fontColor([$r('app.color.accent_blue')])
      }
      .width(36)
      .height(36)
      .borderRadius(9)
      .backgroundColor($r('app.color.nav_active_bg'))
      .justifyContent(FlexAlign.Center)

      Column({ space: 2 }) {
        Text(b.title)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
        Text(b.desc)
          .fontSize(12)
          .fontColor($r('app.color.text_muted'))
          .maxLines(1)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ top: 12, bottom: 12 })
  }

  build() {
    Column() {
      NavHeaderBar({
        title: '棱镜阅读 Pro', subtitle: '¥28 一次买断 · 无订阅 · 无广告',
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
              Divider().strokeWidth(0.6).color($r('app.color.divider')).margin({ left: 48 })
            }
          }, (b: Benefit): string => b.title)
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 4, bottom: 4 })
        .margin({ top: 16 })
        .borderRadius(14)
        .backgroundColor($r('app.color.bg_secondary'))
        .border({ width: 0.8, color: $r('app.color.border_subtle') })

        if (!this.store.isPro) {
          Column({ space: 10 }) {
            Row({ space: 8 }) {
              Text(`立即解锁 ${this.price()}`)
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor(Color.White)
              if (this.originalPrice()) {
                Text(this.originalPrice())
                  .fontSize(12)
                  .fontColor(Color.White)
                  .decoration({ type: TextDecorationType.LineThrough, color: '#FFFFFF' })
              }
            }
            .justifyContent(FlexAlign.Center)

            Text(this.unsupported() ? '当前设备不支持内购，请在真机完成购买' : '支付由华为应用内支付完成')
              .fontSize(11)
              .fontColor(Color.White)
          }
          .width('100%')
          .height(56)
          .justifyContent(FlexAlign.Center)
          .borderRadius(12)
          .linearGradient({ angle: 135, colors: [['#B07E1E', 0.0], ['#9A6A12', 1.0]] })
          .margin({ top: 18 })
          .onClick((): void => {
            if (this.unsupported()) {
              this.unavailable();
            } else {
              this.buy();
            }
          })

          Text('恢复购买')
            .fontSize(13)
            .fontColor($r('app.color.accent_blue'))
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: 14, bottom: 14 })
            .onClick((): void => {
              if (this.unsupported()) {
                this.unavailable();
              } else {
                this.restore();
              }
            })
        } else {
          Button('返回书架')
            .width('100%')
            .height(46)
            .fontSize(15)
            .fontColor(Color.White)
            .backgroundColor($r('app.color.accent_blue'))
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

        Text('同一华为账号下手机 / 平板 / 电脑通用 · 退款按华为应用市场规则')
          .fontSize(10)
          .fontColor($r('app.color.text_muted'))
          .textAlign(TextAlign.Center)
          .width('100%')
          .padding({ top: 16, bottom: 30 })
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
