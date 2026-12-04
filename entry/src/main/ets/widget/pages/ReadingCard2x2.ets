import { Colors } from '../../common/Colors';

const cardStorage = new LocalStorage();

/** 2×2 阅读进度卡：当前书、章节、进度，点按回到上次阅读位置。 */
@Entry(cardStorage)
@Component
struct ReadingCard2x2 {
  @LocalStorageProp('hasBook') hasBook: boolean = false;
  @LocalStorageProp('title') title: string = '棱镜阅读器';
  @LocalStorageProp('chapter') chapter: string = '选一本书开始';
  @LocalStorageProp('progressText') progressText: string = '';
  @LocalStorageProp('progress') progress: number = 0;
  @LocalStorageProp('bookId') bookId: string = '';

  build() {
    Column({ space: 8 }) {
      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.book_open_fill')).fontSize(18).fontColor([Colors.blueSoft])
        Text('棱镜阅读器').fontSize(12).fontColor(Colors.blueSoft)
      }
      .width('100%')

      Text(this.hasBook ? this.title : '选一本书开始')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor(Colors.inkOnNight)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      Text(this.hasBook ? this.chapter : '书架上还没有书')
        .fontSize(12)
        .fontColor(Colors.slate300)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      Blank().layoutWeight(1)

      Row({ space: 8 }) {
        Row() {
          Row()
            .width(`${Math.max(0, Math.min(100, this.progress))}%`)
            .height(4)
            .borderRadius(2)
            .backgroundColor(Colors.blueSoft)
        }
        .layoutWeight(1)
        .height(4)
        .borderRadius(2)
        .backgroundColor(Colors.nightLine)
        Text(this.progressText).fontSize(11).fontColor(Colors.slate300)
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .padding(16)
    .alignItems(HorizontalAlign.Start)
    .borderRadius(22)
    .linearGradient({ angle: 145, colors: [[Colors.nightCard, 0], [Colors.night, 1]] })
    .onClick(() => {
      postCardAction(this, {
        action: 'router',
        abilityName: 'EntryAbility',
        params: { bookId: this.bookId }
      });
    })
  }
}
