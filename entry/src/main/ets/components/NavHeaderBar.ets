/**
 * 独立页面的顶栏：返回、标题 / 副标题、右侧可选动作。
 * 返回与 chevron 用 16×16vp 的 SVG 资源 + fillColor（应用市场评审按图标实际占位验收，SymbolGlyph 的 chevron 占位偏小）。
 */
@ComponentV2
export struct NavHeaderBar {
  @Param title: string = '';
  @Param subtitle: string = '';
  @Param rightLabel: string = '';
  @Param onBack: () => void = () => {};
  @Param onRightAction: () => void = () => {};

  build() {
    Row({ space: 10 }) {
      Button({ type: ButtonType.Circle }) {
        Image($r('app.media.ic_chevron_left'))
          .width(16)
          .height(16)
          .fillColor($r('app.color.text_primary'))
      }
      .width(38)
      .height(38)
      .backgroundColor($r('app.color.bg_elevated'))
      .border({ width: 0.8, color: $r('app.color.fill_strong') })
      .accessibilityText('返回')
      .onClick(() => this.onBack())

      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.subtitle) {
          Text(this.subtitle)
            .fontSize(11)
            .fontColor($r('app.color.text_body_muted'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.rightLabel) {
        Button(this.rightLabel)
          .height(36)
          .padding({ left: 14, right: 14 })
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.accent_blue'))
          .backgroundColor($r('app.color.nav_active_bg'))
          .borderRadius(10)
          .border({ width: 0.6, color: $r('app.color.nav_active_border') })
          .onClick(() => this.onRightAction())
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 10, bottom: 10 })
    .backgroundColor($r('app.color.bg_primary'))
    .border({ width: { bottom: 0.6 }, color: $r('app.color.border_subtle') })
  }
}
