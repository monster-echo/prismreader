/**
 * 首次启动的隐私同意弹窗（上架必需）。
 *
 * 三条权限用「图标 + 一行结论」表达，正文留在《隐私政策》里；
 * 这样首屏不堆法务文本，同时政策全文仍然一点即达、同意按钮独立。
 */
@ComponentV2
export struct PrivacyConsentDialog {
  @Param onAccept: () => void = () => {};
  @Param onDecline: () => void = () => {};
  @Param onOpenDoc: (docType: string) => void = (docType: string) => {};

  @Builder
  feature(icon: Resource, title: string, desc: string) {
    Row({ space: 12 }) {
      Column() {
        SymbolGlyph(icon)
          .fontSize(18)
          .fontColor([$r('app.color.accent_blue')])
      }
      .width(36)
      .height(36)
      .borderRadius(10)
      .backgroundColor($r('app.color.nav_active_bg'))
      .justifyContent(FlexAlign.Center)

      Column({ space: 2 }) {
        Text(title)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
        Text(desc)
          .fontSize(11)
          .fontColor($r('app.color.text_muted'))
          .maxLines(1)
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
  }

  build() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor($r('app.color.scrim_backdrop'))
        .backdropBlur(12)

      Column() {
        Row({ space: 12 }) {
          Image($r('app.media.ic_brand_reader'))
            .width(48)
            .height(48)
            .borderRadius(12)
          Column({ space: 3 }) {
            Text('开始使用棱镜阅读')
              .fontSize(19)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
            Text('书籍与笔记只保存在本机')
              .fontSize(12)
              .fontColor($r('app.color.text_muted'))
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')

        Column({ space: 16 }) {
          this.feature($r('sys.symbol.lock_fill'), '只存本机', '书籍、进度、划线不上传')
          this.feature($r('sys.symbol.folder_fill'), '只读你选的文件', '不扫描其他目录')
          this.feature($r('sys.symbol.wifi'), '联网仅用于内购', '阅读全程离线')
        }
        .width('100%')
        .margin({ top: 22, bottom: 20 })

        Divider()
          .strokeWidth(0.6)
          .color($r('app.color.divider'))

        // 审核要求：政策全文可点击查看，同意按钮独立且默认不勾选
        Text() {
          Span('继续即表示同意 ')
          Span('《用户协议》')
            .fontColor($r('app.color.accent_blue'))
            .onClick(() => this.onOpenDoc('agreement'))
          Span(' 与 ')
          Span('《隐私政策》')
            .fontColor($r('app.color.accent_blue'))
            .onClick(() => this.onOpenDoc('privacy'))
        }
        .fontSize(12)
        .lineHeight(18)
        .fontColor($r('app.color.text_muted'))
        .width('100%')
        .margin({ top: 16, bottom: 18 })

        Row({ space: 12 }) {
          Button('暂不使用')
            .layoutWeight(1)
            .height(44)
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
            .backgroundColor($r('app.color.bg_primary'))
            .borderRadius(10)
            .onClick(() => this.onDecline())

          Button('同意并继续')
            .layoutWeight(1)
            .height(44)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White)
            .backgroundColor($r('app.color.accent_blue'))
            .borderRadius(10)
            .onClick(() => this.onAccept())
        }
        .width('100%')
      }
      .width('90%')
      .constraintSize({ maxWidth: 420 })
      .padding(24)
      .borderRadius(20)
      .backgroundColor($r('app.color.bg_elevated'))
      .border({ width: 0.8, color: $r('app.color.border_subtle') })
      .shadow({ radius: 24, color: '#33000000', offsetY: 8 })
      .transition(TransitionEffect.OPACITY
        .combine(TransitionEffect.scale({ x: 0.96, y: 0.96 }))
        .animation({ duration: 180, curve: Curve.EaseOut }))
    }
    .width('100%')
    .height('100%')
  }
}
