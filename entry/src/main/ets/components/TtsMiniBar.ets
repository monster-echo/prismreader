import { ReaderTheme } from '../common/Types';
import { TtsController } from '../services/TtsController';
import { ReaderThemes } from '../reader/ReaderThemes';

/** 全局听书迷你条：阅读器外的任何页面都能看到，点开是完整面板。 */
@ComponentV2
export struct TtsMiniBar {
  @Param @Require tts: TtsController;
  @Param @Require theme: ReaderTheme;
  @Param onOpen: () => void = () => {};
  @Param onClose: () => void = () => {};

  build() {
    Column() {
      Row({ space: 6 }) {
        Row({ space: 10 }) {
          if (this.tts.coverPath) {
            Image(`file://${this.tts.coverPath}`)
              .width(32)
              .height(44)
              .borderRadius(4)
              .objectFit(ImageFit.Cover)
          } else {
            Column() {
              SymbolGlyph($r('sys.symbol.book_open_fill'))
                .fontSize(18)
                .fontColor([this.theme.sub])
            }
            .width(32)
            .height(44)
            .borderRadius(4)
            .backgroundColor(this.theme.paper)
            .justifyContent(FlexAlign.Center)
          }

          Column({ space: 2 }) {
            Text(this.tts.bookTitle)
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme.ink)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(`${this.tts.chapterTitle} · ${this.tts.playing ? '朗读中' : '已暂停'}`)
              .fontSize(11)
              .fontColor(this.theme.sub)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .layoutWeight(1)
        .height('100%')
        .alignItems(VerticalAlign.Center)
        .onClick((): void => this.onOpen())

        Column() {
          SymbolGlyph(this.tts.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
            .fontSize(20)
            .fontColor([this.theme.ink])
        }
        .width(44)
        .height(44)
        .borderRadius(22)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .onClick((): void => this.tts.toggle())
        .accessibilityText(this.tts.playing ? '暂停朗读' : '继续朗读')

        Column() {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize(16)
            .fontColor([this.theme.sub])
        }
        .width(40)
        .height(44)
        .borderRadius(20)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .onClick((): void => this.onClose())
        .accessibilityText('停止朗读')
      }
      .width('100%')
      .height(56)
      .padding({ left: 12, right: 8 })
      .alignItems(VerticalAlign.Center)

      Row()
        .width(`${Math.max(2, Math.round(this.tts.bookProgress * 100))}%`)
        .height(2)
        .backgroundColor(ReaderThemes.accent(this.theme))
    }
    .width('100%')
    .backgroundColor(this.theme.bar)
    .border({ width: { top: 0.6 }, color: this.theme.line })
  }
}
