import { ReaderTheme } from '../common/Types';
import { TtsController, TtsVoice } from '../services/TtsController';
import { ReaderThemes } from '../reader/ReaderThemes';

/**
 * 听书面板：阅读器和全局迷你条共用。
 * 只放真正影响听感的控制：播放、上一章/下一章、音色、定时。
 */
@ComponentV2
export struct TtsPanel {
  @Param @Require tts: TtsController;
  @Param @Require theme: ReaderTheme;
  @Param onClose: () => void = () => {};

  @Builder
  voiceChip(v: TtsVoice) {
    Text(v.installed ? v.label : `${v.label} ↓`)
      .fontSize(12)
      .fontWeight(this.tts.voicePerson === v.person ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.tts.voicePerson === v.person ? this.theme.paper : this.theme.ink)
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .borderRadius(9)
      .backgroundColor(this.tts.voicePerson === v.person ? ReaderThemes.accent(this.theme) : this.theme.paper)
      .border({ width: 0.8, color: this.theme.line })
      .onClick((): void => this.tts.setVoice(v.person))
  }

  @Builder
  sleepChip(minutes: number, label: string) {
    Text(label)
      .fontSize(12)
      .fontWeight(this.tts.sleepMinutes === minutes ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.tts.sleepMinutes === minutes ? this.theme.paper : this.theme.ink)
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .borderRadius(9)
      .backgroundColor(this.tts.sleepMinutes === minutes ? ReaderThemes.accent(this.theme) : this.theme.paper)
      .border({ width: 0.8, color: this.theme.line })
      .onClick((): void => this.tts.setSleep(minutes))
  }

  build() {
    Scroll() {
      Column({ space: 16 }) {
        Row() {
          Text('听书')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.theme.ink)
          Blank()
          Text('停止')
            .fontSize(13)
            .fontColor(this.theme.sub)
            .padding({ left: 10, right: 10, top: 8, bottom: 8 })
            .onClick((): void => {
              this.tts.stop();
              this.onClose();
            })
          Text('收起')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(ReaderThemes.accent(this.theme))
            .padding({ left: 12, top: 8, bottom: 8 })
            .onClick((): void => this.onClose())
        }
        .width('100%')

        Row({ space: 12 }) {
          if (this.tts.coverPath) {
            Image(`file://${this.tts.coverPath}`)
              .width(42)
              .height(58)
              .borderRadius(5)
              .objectFit(ImageFit.Cover)
          }
          Column({ space: 3 }) {
            Text(this.tts.bookTitle)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.theme.ink)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(this.tts.chapterTitle)
              .fontSize(12)
              .fontColor(this.theme.sub)
              .maxLines(1)
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')

        Column({ space: 6 }) {
          Text(this.tts.sentenceText || (this.tts.loading ? '正在准备文本…' : '还没有开始朗读'))
            .fontSize(14)
            .lineHeight(22)
            .fontColor(this.theme.ink)
            .maxLines(4)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          if (this.tts.sentenceCount > 0) {
            Text(`第 ${this.tts.sentenceIndex + 1} / ${this.tts.sentenceCount} 句`)
              .fontSize(11)
              .fontColor(this.theme.sub)
              .width('100%')
          }
        }
        .width('100%')
        .padding(12)
        .borderRadius(12)
        .backgroundColor(this.theme.paper)
        .border({ width: 0.8, color: this.theme.line })

        Row() {
          SymbolGlyph($r('sys.symbol.backward_end_fill'))
            .fontSize(20)
            .fontColor([this.theme.ink])
            .width(48)
            .height(48)
            .onClick((): void => this.tts.previousChapter())
            .accessibilityText('上一章')

          Blank()

          Button({ type: ButtonType.Circle }) {
            SymbolGlyph(this.tts.playing ? $r('sys.symbol.pause_fill') : $r('sys.symbol.play_fill'))
              .fontSize(26)
              .fontColor([this.theme.paper])
          }
          .width(56)
          .height(56)
          .backgroundColor(ReaderThemes.accent(this.theme))
          .onClick((): void => {
            if (this.tts.loading) return;
            this.tts.toggle();
          })
          .accessibilityText(this.tts.playing ? '暂停' : '播放')

          Blank()

          SymbolGlyph($r('sys.symbol.forward_end_fill'))
            .fontSize(20)
            .fontColor([this.theme.ink])
            .width(48)
            .height(48)
            .onClick((): void => this.tts.nextChapter())
            .accessibilityText('下一章')
        }
        .width('100%')

        if (this.tts.error) {
          Text(this.tts.error)
            .fontSize(12)
            .fontColor($r('app.color.danger'))
            .width('100%')
        }

        Column({ space: 8 }) {
          Text('声音')
            .fontSize(12)
            .fontColor(this.theme.sub)
            .width('100%')
          Scroll() {
            Row({ space: 8 }) {
              ForEach(this.tts.voices, (v: TtsVoice) => {
                this.voiceChip(v)
              }, (v: TtsVoice): string => `${v.person}`)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .align(Alignment.TopStart)
          .width('100%')
          if (this.tts.voiceDownloading) {
            Text(`正在下载 ${this.tts.voiceDownloadLabel} · ${this.tts.voiceDownloadProgress}%`)
              .fontSize(11)
              .fontColor(this.theme.sub)
          }
        }
        .width('100%')

        Column({ space: 6 }) {
          Row() {
            Text('语速')
              .fontSize(12)
              .fontColor(this.theme.sub)
            Blank()
            Text(`${this.tts.rate.toFixed(1)}×`)
              .fontSize(12)
              .fontColor(this.theme.ink)
          }
          .width('100%')
          Slider({ value: this.tts.rate, min: 0.6, max: 1.6, step: 0.1 })
            .width('100%')
            .selectedColor(ReaderThemes.accent(this.theme))
            .trackColor(this.theme.line)
            .onChange((value: number, mode: SliderChangeMode): void => {
              this.tts.setRate(value, mode === SliderChangeMode.End || mode === SliderChangeMode.Click);
            })
            .accessibilityText('语速')
          Row() {
            Text('音调')
              .fontSize(12)
              .fontColor(this.theme.sub)
            Blank()
            Text(this.tts.pitch.toFixed(2))
              .fontSize(12)
              .fontColor(this.theme.ink)
          }
          .width('100%')
          Slider({ value: this.tts.pitch, min: 0.7, max: 1.3, step: 0.05 })
            .width('100%')
            .selectedColor(ReaderThemes.accent(this.theme))
            .trackColor(this.theme.line)
            .onChange((value: number, mode: SliderChangeMode): void => {
              this.tts.setPitch(value, mode === SliderChangeMode.End || mode === SliderChangeMode.Click);
            })
            .accessibilityText('音调')
        }
        .width('100%')

        Column({ space: 8 }) {
          Text(this.tts.sleepMinutes > 0
            ? `定时 · 剩余 ${Math.max(0, Math.ceil(this.tts.sleepRemainSec / 60))} 分钟`
            : '定时关闭')
            .fontSize(12)
            .fontColor(this.theme.sub)
            .width('100%')
          Row({ space: 8 }) {
            this.sleepChip(0, '关')
            this.sleepChip(15, '15 分钟')
            this.sleepChip(30, '30 分钟')
            this.sleepChip(60, '60 分钟')
          }
          .width('100%')
        }
        .width('100%')

        Text('退出阅读器或切到后台后继续播放')
          .fontSize(11)
          .fontColor(this.theme.sub)
          .width('100%')
          .padding({ top: 2, bottom: 20 })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 16 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.TopStart)
  }
}
