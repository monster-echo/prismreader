import { BookRecord, formatBookSize, formatPercent } from '../book/Model';
import { formatLabel, shelfSubtitle } from '../book/ShelfLogic';
import { pickPaletteColor } from '../book/ColorUtil';

/**
 * 书架 / 笔记 / 我的共用的轻组件。只做「一行文字 / 一个封面」这类原语，
 * 页面自己的业务文案留在页面里，避免这里长成第二个设计系统。
 */

const COVER_PALETTE: string[] = ['#1E3A8A', '#334155', '#0F766E', '#92400E', '#5B21B6', '#9F1239', '#1D4ED8', '#0E7490'];

@ComponentV2
export struct SectionLabel {
  @Param title: string = '';

  build() {
    Text(this.title)
      .fontSize(12)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_muted'))
      .width('100%')
      .padding({ top: 24, bottom: 8 })
  }
}

@ComponentV2
export struct ProTag {
  build() {
    Text('PRO')
      .fontSize(9)
      .fontWeight(FontWeight.Bold)
      .fontColor(Color.White)
      .backgroundColor($r('app.color.accent_gold'))
      .borderRadius(4)
      .padding({ left: 4, right: 4, top: 1, bottom: 1 })
      .margin({ left: 6 })
  }
}

/** 设置页的一行：左侧文字，右侧值 / 箭头。整行可点。 */
@ComponentV2
export struct SettingsNavRow {
  @Param label: string = '';
  @Param value: string = '';
  @Param pro: boolean = false;
  @Param danger: boolean = false;
  @Param last: boolean = false;
  @Param onTap: () => void = () => {};

  build() {
    Row({ space: 8 }) {
      Text(this.label)
        .fontSize(15)
        .fontColor(this.danger ? $r('app.color.danger') : $r('app.color.text_primary'))
      if (this.pro) {
        ProTag()
      }
      Blank()
      if (this.value) {
        Text(this.value)
          .fontSize(13)
          .fontColor($r('app.color.text_muted'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .constraintSize({ maxWidth: 180 })
      }
      Image($r('app.media.ic_chevron_right'))
        .width(14)
        .height(14)
        .fillColor($r('app.color.text_muted'))
    }
    .width('100%')
    .height(52)
    .padding({ left: 16, right: 16 })
    .border({ width: { bottom: this.last ? 0 : 0.6 }, color: $r('app.color.divider') })
    .onClick(() => this.onTap())
    .accessibilityText(this.label)
  }
}

/** 设置页的开关行。 */
@ComponentV2
export struct SettingsSwitchRow {
  @Param label: string = '';
  @Param desc: string = '';
  @Param checked: boolean = false;
  @Param last: boolean = false;
  @Param onChanged: (on: boolean) => void = () => {};

  build() {
    Row({ space: 10 }) {
      Column({ space: 2 }) {
        Text(this.label)
          .fontSize(15)
          .fontColor($r('app.color.text_primary'))
        if (this.desc) {
          Text(this.desc)
            .fontSize(12)
            .fontColor($r('app.color.text_muted'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: this.checked })
        .selectedColor($r('app.color.accent_blue'))
        .onChange((on: boolean): void => this.onChanged(on))
    }
    .width('100%')
    .constraintSize({ minHeight: 52 })
    .padding({ left: 16, right: 16, top: 8, bottom: 8 })
    .border({ width: { bottom: this.last ? 0 : 0.6 }, color: $r('app.color.divider') })
  }
}

/**
 * 书封：优先显示导入时生成的封面图；取不到时按书名稳定挑一个深色渐变兜底，
 * 保证离线、换机恢复备份、封面文件丢失时书架也不会出现白块。
 */
@ComponentV2
export struct BookCover {
  @Param @Require book: BookRecord;
  @Param w: number = 96;
  @Param h: number = 134;
  @Param radius: number = 8;
  @Local failed: boolean = false;

  private base(): string {
    return pickPaletteColor(this.book.id + this.book.title, COVER_PALETTE);
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        Blank()
        Text(this.book.title)
          .fontSize(Math.max(10, Math.round(this.w / 8)))
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .maxLines(3)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .width('100%')
      .height('100%')
      .padding(Math.max(5, Math.round(this.w / 12)))
      .alignItems(HorizontalAlign.Start)
      .linearGradient({ angle: 145, colors: [[this.base(), 0.0], ['#111827', 1.0]] })

      if (this.book.coverPath && !this.failed) {
        Image('file://' + this.book.coverPath)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .draggable(false)
          .onError((): void => {
            this.failed = true;
          })
      }

      Row() {
        Text(formatLabel(this.book.format))
          .fontSize(8)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .backgroundColor('#66000000')
          .borderRadius(3)
          .padding({ left: 4, right: 4, top: 1, bottom: 1 })
        Blank()
        if (this.book.missing) {
          Text('失效')
            .fontSize(8)
            .fontColor('#FFFFFF')
            .backgroundColor('#CCB3261E')
            .borderRadius(3)
            .padding({ left: 4, right: 4, top: 1, bottom: 1 })
        }
      }
      .width('100%')
      .padding(4)
    }
    .width(this.w)
    .height(this.h)
    .borderRadius(this.radius)
    .clip(true)
  }
}

/** 书架卡片下方的一行副标题：进度 / 作者 / 大小。 */
export function bookSubtitle(book: BookRecord): string {
  const text = shelfSubtitle(book);
  if (text === '已读 100%') return '已读完';
  if (book.format === 'pdf' && book.lastReadAt > 0 && book.progress > 0) {
    return `${formatPercent(book.progress)} · ${formatBookSize(book.fileSize)}`;
  }
  return text;
}

@ComponentV2
export struct EmptyHint {
  @Param icon: Resource = $r('sys.symbol.book_open_fill');
  @Param title: string = '';
  @Param body: string = '';
  @Param actionLabel: string = '';
  @Param onAction: () => void = () => {};

  build() {
    Column({ space: 10 }) {
      SymbolGlyph(this.icon)
        .fontSize(34)
        .fontColor([$r('app.color.text_muted')])
      Text(this.title)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
      if (this.body) {
        Text(this.body)
          .fontSize(13)
          .lineHeight(20)
          .fontColor($r('app.color.text_muted'))
          .textAlign(TextAlign.Center)
          .width('86%')
      }
      if (this.actionLabel) {
        Button(this.actionLabel)
          .height(44)
          .fontSize(14)
          .fontColor(Color.White)
          .backgroundColor($r('app.color.accent_blue'))
          .borderRadius(10)
          .margin({ top: 6 })
          .onClick(() => this.onAction())
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 300 })
    .justifyContent(FlexAlign.Center)
    .padding({ left: 24, right: 24, bottom: 40 })
  }
}
