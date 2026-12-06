import { LegalDocParams } from '../common/Types';
import { AppConstants } from '../common/Constants';
import { NavHeaderBar } from '../components/NavHeaderBar';

interface LegalSection {
  title: string;
  body: string;
}

/** 隐私政策 / 用户协议。纯本地应用，文本必须与应用的真实行为逐条对应。 */
@Entry
@ComponentV2
struct LegalPage {
  @Local docType: string = 'privacy';

  aboutToAppear(): void {
    const p = this.getUIContext().getRouter().getParams() as LegalDocParams | undefined;
    this.docType = p && p.docType === 'agreement' ? 'agreement' : 'privacy';
  }

  private title(): string {
    return this.docType === 'agreement' ? '用户协议' : '隐私政策';
  }

  private sections(): LegalSection[] {
    if (this.docType === 'agreement') {
      return [
        {
          title: '1. 这是什么',
          body: '棱镜阅读器是一款本地优先的电子书与订阅阅读工具，支持导入你合法拥有的 EPUB / TXT / PDF / Markdown / CBZ / MOBI 文件，也支持你手动添加 RSS / Atom 订阅。应用不提供书城、不提供书源、不提供任何第三方书籍下载链接，不内置任何订阅源或推荐榜单，也不预置有版权争议的示例内容。'
        },
        {
          title: '2. 书籍版权',
          body: '你导入的书籍、添加的订阅文章，版权归原作者与出版方所有。订阅只把公开文章抓取到你本机阅读，请勿用于转载或再分发；请确认你对导入文件拥有合法使用权，因使用来源不明的文件产生的纠纷由使用者自行承担。'
        },
        {
          title: '3. Pro 买断',
          body: 'Pro 为一次性买断（具体价格以华为应用市场为准），非订阅、不自动续费。权益绑定购买时的华为账号，可在该账号下的手机、平板与鸿蒙电脑上恢复。退款与开票按华为应用市场规则处理。'
        },
        {
          title: '4. 你的数据',
          body: '书架、阅读进度、书签、划线与批注只保存在本机应用沙盒内。卸载应用会删除这些数据；请定期在「我的 → 导出备份」保存一份 JSON 备份。备份文件由你选择保存位置，应用不会上传。'
        },
        {
          title: '5. 可用性与责任',
          body: '我们会尽力保证排版与解析的准确性，但受文件本身、系统字体与设备能力影响，个别书籍可能无法完整呈现。因设备损坏、系统清理或误删导致的数据丢失，应用无法恢复，请以备份为准。'
        },
        {
          title: '6. 变更与联系',
          body: `协议可能随版本更新调整，更新后会标注日期。继续使用即视为接受更新后的条款。如有疑问，请联系 ${AppConstants.SUPPORT_EMAIL}。`
        }
      ];
    }
    return [
      {
        title: '1. 我们收集什么',
        body: '不主动收集。棱镜阅读器没有自有账号体系与统计分析/广告 SDK。你导入的书籍、阅读位置、书签、划线批注、生词本与阅读时长默认全部保存在这台设备的应用沙盒内；仅当你主动配置第三方 WebDAV 网盘时，阅读记录备份才会按你的配置加密传输到你自己的网盘。'
      },
      {
        title: '2. 权限与用途',
        body: '文件访问：只读取你在系统文件选择器中主动选中的书籍、文件夹或 OPML 文件；授权会被持久化，以便重启后继续打开，你可以随时在系统设置中撤销。\n振动：长按选中文字时给出一次轻反馈，可在系统权限中关闭。\n网络与局域网：仅在添加/刷新订阅、查词本地词库未收录时查询在线词典、主动开启 Wi-Fi 局域网传书、同步你自行配置的 WebDAV 网盘或购买/恢复 Pro 时使用。'
      },
      {
        title: '3. 第三方服务',
        body: 'Pro 购买由华为应用内支付（HUAWEI IAP）处理，支付信息由华为按其隐私政策收集与处理，应用只接收「是否已购买」的结果，不接触你的银行卡或支付账号。你添加的订阅源由对应站点提供，其内容与隐私政策由该站点负责；应用不内置订阅源、不做推荐。'
      },
      {
        title: '4. 备份文件',
        body: '你在「我的 → 导出备份」生成的 JSON 包含书架记录、进度、书签、划线、批注、分组、阅读时长与偏好设置，不包含书籍文件本身。文件保存在你选择的位置，其安全由你自行保管。'
      },
      {
        title: '5. 删除数据',
        body: '在书架长按书籍可移除单本及其笔记；在订阅页可移除订阅源或清空缓存；卸载应用会删除全部本地数据。应用没有服务端副本，因此删除后无法由我们恢复。'
      },
      {
        title: '6. 未成年人',
        body: '应用不面向未成年人单独收集任何信息，也不包含社交、支付引导或个性化推荐。'
      },
      {
        title: '7. 联系我们',
        body: `隐私相关问题请联系 ${AppConstants.SUPPORT_EMAIL}。本政策更新于 ${AppConstants.POLICY_UPDATED_DATE}。`
      }
    ];
  }

  build() {
    Column() {
      NavHeaderBar({
        title: this.title(), subtitle: `更新于 ${AppConstants.POLICY_UPDATED_DATE}`,
        onBack: (): void => {
          this.getUIContext().getRouter().back();
        }
      })
      Row() {
        Scroll() {
          Column({ space: 16 }) {
            ForEach(this.sections(), (s: LegalSection) => {
              Column({ space: 6 }) {
                Text(s.title)
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary'))
                Text(s.body)
                  .fontSize(13)
                  .lineHeight(21)
                  .fontColor($r('app.color.text_secondary'))
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }, (s: LegalSection): string => s.title)
            Text(AppConstants.SUPPORT_EMAIL)
              .fontSize(12)
              .fontColor($r('app.color.text_muted'))
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: 12, bottom: 30 })
          }
          .width('100%')
          .padding({ left: 24, right: 24, top: 8 })
        }
        .width('100%')
        .height('100%')
        .constraintSize({ maxWidth: 760 })
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .align(Alignment.TopStart)
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg_primary'))
  }
}
