import { Colors } from '../common/Colors';
import { common } from '@kit.AbilityKit';
import { AnnotationRecord, BookRecord, dayKey, formatDate, formatDuration } from '../book/Model';
import { AppStore } from '../services/AppStore';
import { ThemeManager } from '../common/ThemeManager';
import { NotesExportService } from '../services/NotesExportService';
import { EmptyHint, ProTag } from '../components/AppWidgets';
import { ReaderThemes } from '../reader/ReaderThemes';
import { FeedStore } from '../feeds/FeedStore';

interface BookNotes {
  book: BookRecord;
  items: AnnotationRecord[];
  newest: number;
}

/** 笔记与阅读统计。划线的落点锚点是「章 + 字符偏移」，所以从笔记能精确跳回原文。 */
@ComponentV2
export struct NotesPage {
  @Param onOpenAt: (bookId: string, chapter: number, start: number) => void =
    (bookId: string, chapter: number, start: number): void => {};
  @Param onOpenPro: () => void = (): void => {};
  @Param onGoShelf: () => void = (): void => {};
  @Param onToast: (msg: string) => void = (msg: string): void => {};

  @Local store: AppStore = AppStore.getInstance();
  @Local tab: string = 'notes';
  @Local query: string = '';
  @Local searchOpen: boolean = false;
  @Local color: string = 'all';
  @Local previewOpen: boolean = false;
  @Local previewBook: BookRecord | null = null;
  @Local previewText: string = '';
  @Local busy: boolean = false;

  private ctx(): common.UIAbilityContext | null {
    return this.store.getContext();
  }

  // ------------------------------------------------------------------ 笔记

  private allMarks(): AnnotationRecord[] {
    const out: AnnotationRecord[] = [];
    for (let i = 0; i < this.store.annotations.length; i++) {
      const a = this.store.annotations[i];
      if (a.type === 'bookmark') continue;
      if (this.color !== 'all' && a.color !== this.color) continue;
      if (this.query.trim()) {
        const q = this.query.trim().toLowerCase();
        const hay = `${a.quoteText}\n${a.noteText}`.toLowerCase();
        if (hay.indexOf(q) < 0) continue;
      }
      out.push(a);
    }
    return out;
  }

  /** 订阅文章的笔记没有 book 记录，用文章元信息拼一个只读的伪书，保证笔记可见、可跳回。 */
  private feedBook(id: string): BookRecord | null {
    if (id.indexOf('feed:') !== 0) return null;
    const feeds = FeedStore.getInstance();
    const item = feeds.findItem(id.substring(5));
    if (!item) return null;
    const feed = feeds.findFeed(item.feedId);
    return {
      id: id,
      title: item.title,
      author: item.author || (feed ? feed.title : '订阅'),
      format: 'txt',
      uri: '',
      localPath: '',
      fileHash: '',
      fileSize: 0,
      coverPath: '',
      description: feed ? feed.title : '',
      subjects: ['订阅'],
      groupIds: [],
      progress: item.progress,
      locator: { chapter: 0, start: item.position, page: 0, excerpt: '' },
      chapterTitle: '',
      totalReadMs: 0,
      lastReadAt: item.fetchedAt,
      addedAt: item.fetchedAt,
      finished: false,
      fromFolder: false,
      missing: false
    };
  }

  private groups(): BookNotes[] {
    const marks = this.allMarks();
    const map: Map<string, BookNotes> = new Map();
    for (let i = 0; i < marks.length; i++) {
      const a = marks[i];
      let book: BookRecord | null = this.store.findBook(a.bookId) || null;
      if (!book) book = this.feedBook(a.bookId);
      if (!book) continue;
      let group = map.get(a.bookId);
      if (!group) {
        group = { book: book, items: [], newest: 0 };
        map.set(a.bookId, group);
      }
      group.items.push(a);
      if (a.createdAt > group.newest) group.newest = a.createdAt;
    }
    const out: BookNotes[] = [];
    map.forEach((g: BookNotes): void => {
      g.items.sort((a: AnnotationRecord, b: AnnotationRecord): number => {
        return a.chapter !== b.chapter ? a.chapter - b.chapter : a.start - b.start;
      });
      out.push(g);
    });
    out.sort((a: BookNotes, b: BookNotes): number => b.newest - a.newest);
    return out;
  }

  private totalMarks(): number {
    let n = 0;
    for (let i = 0; i < this.store.annotations.length; i++) {
      if (this.store.annotations[i].type !== 'bookmark') n++;
    }
    return n;
  }

  private exportBook(g: BookNotes): void {
    if (!this.store.isPro) {
      this.previewBook = g.book;
      this.previewText = NotesExportService.markdownOf(g.book, g.items);
      this.previewOpen = true;
      return;
    }
    this.saveBook(g);
  }

  private async saveBook(g: BookNotes): Promise<void> {
    const ctx = this.ctx();
    if (!ctx || this.busy) return;
    this.busy = true;
    const res = await NotesExportService.save(ctx, g.book, g.items);
    this.busy = false;
    this.onToast(res.message);
  }

  // ------------------------------------------------------------------ 统计

  private totalMs(): number {
    let sum = 0;
    for (let i = 0; i < this.store.readStats.length; i++) sum += this.store.readStats[i].ms;
    return sum;
  }

  private todayMs(): number {
    return this.store.readMsOf(dayKey(Date.now()));
  }

  private last7Ms(): number {
    let sum = 0;
    const now = Date.now();
    for (let i = 0; i < 7; i++) {
      sum += this.store.readMsOf(dayKey(now - i * 86400000));
    }
    return sum;
  }

  private streak(): number {
    let n = 0;
    const now = Date.now();
    for (let i = 0; i < 400; i++) {
      if (this.store.readMsOf(dayKey(now - i * 86400000)) > 0) {
        n++;
      } else if (i > 0 || this.store.readMsOf(dayKey(now)) > 0) {
        break;
      }
    }
    return n;
  }

  /** 热力图起点：20 周前的周一。 */
  private heatStart(): number {
    const now = new Date();
    now.setHours(0, 0, 0, 0);
    const dow = (now.getDay() + 6) % 7;
    return now.getTime() - (19 * 7 + dow) * 86400000;
  }

  private cellMs(week: number, day: number): number {
    return this.store.readMsOf(dayKey(this.heatStart() + (week * 7 + day) * 86400000));
  }

  private heatColor(ms: number): string {
    if (ms <= 0) return ThemeManager.isEffectiveDark() ? Colors.nightElevated : Colors.paperMuted;
    if (ms < 5 * 60000) return Colors.blueLighter;
    if (ms < 15 * 60000) return Colors.blueLight;
    if (ms < 30 * 60000) return Colors.blueBright;
    return Colors.blueStrong;
  }

  private weeks(): number[] {
    const out: number[] = [];
    for (let i = 0; i < 20; i++) out.push(i);
    return out;
  }

  private weekdays(): number[] {
    const out: number[] = [];
    for (let i = 0; i < 7; i++) out.push(i);
    return out;
  }

  // ------------------------------------------------------------------ 视图

  @Builder
  header() {
    if (this.searchOpen) {
      Row({ space: 8 }) {
        Search({ value: this.query, placeholder: '搜索摘录或批注' })
          .height(40)
          .layoutWeight(1)
          .backgroundColor($r('app.color.bg_elevated'))
          .fontColor($r('app.color.text_primary'))
          .placeholderColor($r('app.color.text_muted'))
          .placeholderFont({ size: 15 })
          .searchIcon({ color: $r('app.color.text_muted'), size: 18 })
          .caretStyle({ color: $r('app.color.accent_blue') })
          .textFont({ size: 15 })
          .border({ width: 1, color: $r('app.color.field_border') })
          .onChange((v: string): void => {
            this.query = v;
          })
        Text('取消')
          .fontSize(14)
          .fontColor($r('app.color.accent_blue'))
          .padding({ left: 4, right: 4, top: 8, bottom: 8 })
          .onClick((): void => {
            this.searchOpen = false;
            this.query = '';
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 8, bottom: 8 })
    } else {
      Row() {
        Text('笔记')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Blank()
        Text(`${this.totalMarks()} 条`)
          .fontSize(12)
          .fontColor($r('app.color.text_muted'))
          .fontFeature('"tnum" on')
          .margin({ right: 6 })
        SymbolGlyph($r('sys.symbol.magnifyingglass'))
          .fontSize(21)
          .fontColor([$r('app.color.text_primary')])
          .width(40)
          .height(40)
          .onClick((): void => {
            this.searchOpen = true;
          })
          .accessibilityText('搜索笔记')
      }
      .width('100%')
      .padding({ left: 16, right: 12, top: 8, bottom: 8 })
    }
  }

  @Builder
  segment() {
    Row({ space: 4 }) {
      this.segmentItem('notes', '划线')
      this.segmentItem('stats', '统计')
    }
    .width('100%')
    .padding(4)
    .borderRadius(11)
    .backgroundColor($r('app.color.fill_subtle'))
  }

  @Builder
  segmentItem(id: string, label: string) {
    Text(label)
      .fontSize(13)
      .fontWeight(this.tab === id ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.tab === id ? $r('app.color.text_primary') : $r('app.color.text_muted'))
      .textAlign(TextAlign.Center)
      .layoutWeight(1)
      .height(36)
      .borderRadius(8)
      .backgroundColor(this.tab === id ? $r('app.color.bg_elevated') : Color.Transparent)
      .onClick((): void => {
        this.tab = id;
      })
  }

  @Builder
  colorChips() {
    Scroll() {
      Row({ space: 7 }) {
        this.colorChip('all', '全部', Colors.line)
        this.colorChip('yellow', '黄', ReaderThemes.markSwatch('yellow'))
        this.colorChip('green', '绿', ReaderThemes.markSwatch('green'))
        this.colorChip('blue', '蓝', ReaderThemes.markSwatch('blue'))
        this.colorChip('pink', '粉', ReaderThemes.markSwatch('pink'))
      }
      .padding({ top: 2, bottom: 2 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .align(Alignment.TopStart)
    .width('100%')
    .margin({ top: 8 })
  }

  @Builder
  colorChip(id: string, label: string, swatch: string) {
    Row({ space: 5 }) {
      Column()
        .width(8)
        .height(8)
        .borderRadius(4)
        .backgroundColor(swatch)
      Text(label)
        .fontSize(12)
        .fontColor(this.color === id ? Color.White : $r('app.color.text_secondary'))
    }
    .height(32)
    .padding({ left: 12, right: 12 })
    .borderRadius(8)
    .backgroundColor(this.color === id ? $r('app.color.accent_solid') : $r('app.color.bg_secondary'))
    .border({ width: 0.8, color: $r('app.color.border_subtle') })
    .onClick((): void => {
      this.color = id;
    })
  }

  @Builder
  markRow(a: AnnotationRecord) {
    Row({ space: 10 }) {
      Column()
        .width(3)
        .height(a.noteText ? 52 : 36)
        .borderRadius(2)
        .backgroundColor(ReaderThemes.markSwatch(a.color))
      Column({ space: 3 }) {
        if (a.quoteText) {
          Text(a.quoteText)
            .fontSize(14)
            .lineHeight(21)
            .fontColor($r('app.color.text_primary'))
            .maxLines(4)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
        if (a.noteText) {
          Text(a.noteText)
            .fontSize(13)
            .lineHeight(19)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(3)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
        Text(`第 ${a.chapter + 1} 章 · ${formatDate(a.createdAt)}`)
          .fontSize(12)
          .fontColor($r('app.color.text_muted'))
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .onClick((): void => {
      this.onOpenAt(a.bookId, a.chapter, a.start);
    })
  }

  @Builder
  bookGroup(g: BookNotes) {
    Column() {
      Row({ space: 8 }) {
        Text(g.book.title)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Row({ space: 3 }) {
          SymbolGlyph($r('sys.symbol.square_and_arrow_down_1'))
            .fontSize(15)
            .fontColor([$r('app.color.accent_blue')])
          Text('导出')
            .fontSize(12)
            .fontColor($r('app.color.accent_blue'))
          if (!this.store.isPro) {
            ProTag()
          }
        }
        .padding({ left: 8, right: 2, top: 4, bottom: 4 })
        .onClick((): void => this.exportBook(g))
      }
      .width('100%')
      .padding({ left: 16, right: 12, top: 12, bottom: 8 })

      Column() {
        ForEach(g.items, (a: AnnotationRecord, i: number) => {
          if (i > 0) {
            Divider().strokeWidth(0.6).color($r('app.color.divider')).margin({ left: 14, right: 14 })
          }
          this.markRow(a)
        }, (a: AnnotationRecord): string => a.id)
      }
      .width('100%')
    }
    .width('100%')
    .borderRadius(12)
    .backgroundColor($r('app.color.bg_secondary'))
    .border({ width: 0.8, color: $r('app.color.border_subtle') })
    .margin({ bottom: 12 })
  }

  @Builder
  notesList() {
    Scroll() {
      Column() {
        if (this.totalMarks() === 0) {
          Column() {
            EmptyHint({
              icon: $r('sys.symbol.square_and_pencil'), title: '还没有划线',
              body: '长按正文划线，批注会汇总在这里。',
              actionLabel: '去书架', onAction: (): void => this.onGoShelf()
            })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        } else if (this.groups().length === 0) {
          Column() {
            EmptyHint({
              icon: $r('sys.symbol.magnifyingglass'), title: '没有匹配的笔记',
              body: '换个关键词或颜色。',
              actionLabel: '清除筛选', onAction: (): void => {
                this.query = '';
                this.color = 'all';
              }
            })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        } else {
          ForEach(this.groups(), (g: BookNotes) => {
            this.bookGroup(g)
          }, (g: BookNotes): string => g.book.id)
          Blank().height(24)
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .align(Alignment.TopStart)
  }

  @Builder
  statCard(label: string, value: string) {
    Column({ space: 4 }) {
      Text(value)
        .fontSize(19)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .fontFeature('"tnum" on')
        .maxLines(1)
      Text(label)
        .fontSize(11)
        .fontColor($r('app.color.text_muted'))
    }
    .layoutWeight(1)
    .padding({ left: 12, right: 12, top: 14, bottom: 14 })
    .borderRadius(12)
    .backgroundColor($r('app.color.bg_secondary'))
    .border({ width: 0.8, color: $r('app.color.border_subtle') })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  statsBody() {
    Scroll() {
      Column() {
        Row({ space: 10 }) {
          this.statCard('今日', formatDuration(this.todayMs()))
          this.statCard('近 7 天', formatDuration(this.last7Ms()))
          this.statCard('连续', `${this.streak()} 天`)
        }
        .width('100%')

        if (!this.store.isPro) {
          Column({ space: 12 }) {
            SymbolGlyph($r('sys.symbol.crown'))
              .fontSize(30)
              .fontColor([$r('app.color.accent_gold')])
            Text('阅读统计是 Pro 功能')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
            Text('今日、连续天数与 20 周热力图。')
              .fontSize(13)
              .fontColor($r('app.color.text_muted'))
              .textAlign(TextAlign.Center)
              .width('100%')
            Button('解锁 Pro')
              .height(40)
              .fontSize(14)
              .fontColor(Color.White)
              .backgroundColor($r('app.color.accent_gold_solid'))
              .borderRadius(10)
              .onClick((): void => this.onOpenPro())
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 28, bottom: 28 })
          .margin({ top: 12 })
          .borderRadius(14)
          .backgroundColor($r('app.color.bg_secondary'))
          .border({ width: 0.8, color: $r('app.color.border_subtle') })
        } else {
          Column({ space: 12 }) {
            Row() {
              Text('最近 20 周')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_primary'))
              Blank()
              Text(`累计 ${formatDuration(this.totalMs())}`)
                .fontSize(11)
                .fontColor($r('app.color.text_muted'))
            }
            .width('100%')

            Row({ space: 3 }) {
              ForEach(this.weeks(), (w: number) => {
                Column({ space: 3 }) {
                  ForEach(this.weekdays(), (d: number) => {
                    Column()
                      .width(12)
                      .height(12)
                      .borderRadius(2.5)
                      .backgroundColor(this.heatColor(this.cellMs(w, d)))
                  }, (d: number): string => `${w}_${d}`)
                }
              }, (w: number): string => `${w}`)
            }
            .width('100%')
            .justifyContent(FlexAlign.SpaceBetween)

            Row({ space: 5 }) {
              Text('少')
                .fontSize(10)
                .fontColor($r('app.color.text_muted'))
              Column().width(10).height(10).borderRadius(2).backgroundColor(Colors.blueLighter)
              Column().width(10).height(10).borderRadius(2).backgroundColor(Colors.blueLight)
              Column().width(10).height(10).borderRadius(2).backgroundColor(Colors.blueBright)
              Column().width(10).height(10).borderRadius(2).backgroundColor(Colors.blueStrong)
              Text('多')
                .fontSize(10)
                .fontColor($r('app.color.text_muted'))
              Blank()
              Text('每格 1 天')
                .fontSize(10)
                .fontColor($r('app.color.text_muted'))
            }
            .width('100%')
          }
          .width('100%')
          .padding(16)
          .margin({ top: 12 })
          .borderRadius(14)
          .backgroundColor($r('app.color.bg_secondary'))
          .border({ width: 0.8, color: $r('app.color.border_subtle') })

          if (this.totalMs() === 0) {
            Text('还没有阅读记录。')
              .fontSize(12)
              .fontColor($r('app.color.text_muted'))
              .width('100%')
              .textAlign(TextAlign.Center)
              .padding({ top: 18 })
          }
        }
        Blank().height(24)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .align(Alignment.TopStart)
  }

  @Builder
  exportSheet() {
    Column() {
      Row() {
        Column({ space: 2 }) {
          Text(this.previewBook ? this.previewBook.title : '导出笔记')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text('导出为 Markdown · 免费版可预览')
            .fontSize(11)
            .fontColor($r('app.color.text_muted'))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Text('关闭')
          .fontSize(14)
          .fontColor($r('app.color.text_muted'))
          .padding({ left: 12, top: 8, bottom: 8 })
          .onClick((): void => {
            this.previewOpen = false;
          })
      }
      .width('100%')
      .padding({ left: 20, right: 16, top: 14, bottom: 8 })

      Scroll() {
        Text(this.previewText)
          .fontSize(11)
          .lineHeight(17)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .padding(14)
      }
      .layoutWeight(1)
      .margin({ left: 20, right: 20 })
      .borderRadius(10)
      .backgroundColor($r('app.color.bg_primary'))
      .scrollBar(BarState.Off)
      .align(Alignment.TopStart)

      Row({ space: 10 }) {
        Button('解锁 Pro 导出')
          .layoutWeight(1)
          .height(44)
          .fontSize(14)
          .fontColor(Color.White)
          .backgroundColor($r('app.color.accent_gold_solid'))
          .borderRadius(10)
          .onClick((): void => {
            this.previewOpen = false;
            this.onOpenPro();
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 12, bottom: 28 })
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Column() {
      this.header()
      Column({ space: 0 }) {
        this.segment()
      }
      .padding({ left: 16, right: 16, top: 8, bottom: 8 })

      if (this.tab === 'notes') {
        if (!this.searchOpen) {
          this.colorChips()
          Blank().height(6)
        }
        this.notesList()
      } else {
        this.statsBody()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg_primary'))
    .bindSheet($$this.previewOpen, this.exportSheet(), {
      detents: [SheetSize.FIT_CONTENT, SheetSize.LARGE],
      showClose: false,
      dragBar: true,
      backgroundColor: $r('app.color.bg_elevated')
    })
  }
}
