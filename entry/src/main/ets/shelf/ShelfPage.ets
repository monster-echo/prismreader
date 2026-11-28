import { promptAction } from '@kit.ArkUI';
import { BookRecord, ShelfGroup, formatPercent } from '../book/Model';
import { GROUP_FILTER_PREFIX, continueCandidate, filterBooks, searchBooks, sortBooks } from '../book/ShelfLogic';
import { Layout } from '../common/Layout';
import { AppConstants } from '../common/Constants';
import { AppStore } from '../services/AppStore';
import { BookCover, EmptyHint, bookSubtitle } from '../components/AppWidgets';

/**
 * 书架首页。
 *
 * 「继续阅读」永远只推一本；筛选与搜索叠加；长按书籍给出管理动作，
 * 导入按钮只有两个入口（选文件 / 授权文件夹），不做多级菜单。
 */
@ComponentV2
export struct ShelfPage {
  @Param onOpenBook: (bookId: string) => void = (bookId: string): void => {};
  @Param onToast: (msg: string) => void = (msg: string): void => {};

  @Local store: AppStore = AppStore.getInstance();
  @Local query: string = '';
  @Local searchOpen: boolean = false;
  @Local filter: string = 'all';
  @Local contentW: number = 328;
  @Local groupOpen: boolean = false;
  @Local groupBook: BookRecord | null = null;
  @Local pendingGroups: string[] = [];
  @Local newGroupName: string = '';
  @Local manageGroups: boolean = false;

  // ------------------------------------------------------------------ 数据

  private visible(): BookRecord[] {
    const filtered = filterBooks(this.store.books, this.filter);
    const searched = this.query.trim() ? searchBooks(filtered, this.query) : filtered;
    return sortBooks(searched, this.store.settings.shelfSort);
  }

  private columns(): number {
    return Layout.shelfColumns(this.contentW, this.store.currentBreakpoint);
  }

  private coverW(): number {
    const gap = Layout.shelfGap(this.store.currentBreakpoint);
    return Math.max(64, Math.floor((this.contentW - gap * (this.columns() - 1)) / this.columns()));
  }

  private next(): BookRecord | null {
    if (this.filter !== 'all' || this.query.trim()) return null;
    return continueCandidate(this.store.books);
  }

  private filterChips(): string[] {
    const out: string[] = ['all', 'reading', 'finished', 'epub', 'pdf', 'txt'];
    for (let i = 0; i < this.store.groups.length; i++) {
      out.push(GROUP_FILTER_PREFIX + this.store.groups[i].id);
    }
    return out;
  }

  private sortLabel(): string {
    const s = this.store.settings.shelfSort;
    if (s === 'added') return '加入时间';
    if (s === 'title') return '书名';
    return '最近阅读';
  }

  private chipLabel(id: string): string {
    if (id === 'all') return '全部';
    if (id === 'reading') return '在读';
    if (id === 'finished') return '已读完';
    if (id === 'epub') return 'EPUB';
    if (id === 'pdf') return 'PDF';
    if (id === 'txt') return 'TXT';
    const gid = id.substring(GROUP_FILTER_PREFIX.length);
    for (let i = 0; i < this.store.groups.length; i++) {
      if (this.store.groups[i].id === gid) return this.store.groups[i].name;
    }
    return '分组';
  }

  // ------------------------------------------------------------------ 动作

  private async importFiles(): Promise<void> {
    const n = await this.store.importPickedFiles();
    if (n > 0) {
      this.onToast(`已导入 ${n} 本`);
    } else if (this.store.importMessage) {
      this.onToast(this.store.importMessage);
    }
  }

  private async importFolder(): Promise<void> {
    const n = await this.store.importFolder();
    if (n === -1) {
      promptAction.showDialog({
        title: '当前设备不支持选择文件夹',
        message: '可以改用「选择书籍文件」一次导入一本或多本书。',
        buttons: [{ text: '选择文件', color: '#2563EB' }, { text: '取消', color: '#6B7280' }]
      }).then((res: promptAction.ShowDialogSuccessResponse): void => {
        if (res.index === 0) {
          this.importFiles();
        }
      }).catch((): void => {});
    } else if (n > 0) {
      this.onToast(`已索引 ${n} 本`);
    } else if (this.store.importMessage) {
      this.onToast(this.store.importMessage);
    }
  }

  private open(b: BookRecord): void {
    if (b.missing) {
      this.onToast('文件已移动或授权失效，请重新导入同一文件接回进度');
      return;
    }
    this.onOpenBook(b.id);
  }

  private toggleFinished(b: BookRecord): void {
    this.store.markFinished(b.id, !b.finished).then((): void => {
      this.onToast(!b.finished ? '已标记读完' : '已移回在读');
    }).catch((): void => this.onToast('操作失败'));
  }

  private confirmDelete(b: BookRecord): void {
    promptAction.showDialog({
      title: `移除《${b.title}》？`,
      message: '会删除书架记录、划线与本机书籍副本；原文件（如果是从文件夹授权导入）不受影响。',
      buttons: [{ text: '移除', color: '#C81E1E' }, { text: '取消', color: '#6B7280' }]
    }).then((res: promptAction.ShowDialogSuccessResponse): void => {
      if (res.index === 0) {
        this.store.removeBook(b.id, true).then((): void => this.onToast('已移除')).catch((): void => this.onToast('移除失败'));
      }
    }).catch((): void => {});
  }

  private openGroups(b: BookRecord | null): void {
    this.groupBook = b;
    this.manageGroups = b === null;
    this.pendingGroups = b ? b.groupIds.slice() : [];
    this.newGroupName = '';
    this.groupOpen = true;
  }

  private toggleGroup(g: ShelfGroup): void {
    const at = this.pendingGroups.indexOf(g.id);
    if (at >= 0) {
      this.pendingGroups.splice(at, 1);
    } else {
      this.pendingGroups.push(g.id);
    }
  }

  private async createGroup(): Promise<void> {
    const name = this.newGroupName.trim();
    if (!name) return;
    const g = await this.store.addGroup(name);
    this.newGroupName = '';
    if (!this.manageGroups) {
      this.pendingGroups.push(g.id);
    }
    this.onToast(`已新建「${g.name}」`);
  }

  private async deleteGroup(g: ShelfGroup): Promise<void> {
    const res = await promptAction.showDialog({
      title: `删除分组「${g.name}」？`,
      message: '书籍本身不会被删除，只是不再属于这个分组。',
      buttons: [{ text: '删除', color: '#C81E1E' }, { text: '取消', color: '#6B7280' }]
    });
    if (res.index === 0) {
      await this.store.removeGroup(g.id);
      this.pendingGroups = this.pendingGroups.filter((id: string): boolean => id !== g.id);
      if (this.filter === GROUP_FILTER_PREFIX + g.id) {
        this.filter = 'all';
      }
      this.onToast('分组已删除');
    }
  }

  private async commitGroups(): Promise<void> {
    const b = this.groupBook;
    if (b) {
      await this.store.setBookGroups(b.id, this.pendingGroups);
      this.onToast('分组已更新');
    }
    this.groupOpen = false;
  }

  // ------------------------------------------------------------------ 视图

  @Builder
  headerTitle() {
    Text('棱镜阅读')
      .fontSize(26)
      .fontWeight(FontWeight.Bold)
      .fontColor($r('app.color.text_primary'))
  }

  @Builder
  iconAction(symbol: Resource, label: string, action: () => void) {
    SymbolGlyph(symbol)
      .fontSize(21)
      .fontColor([$r('app.color.text_primary')])
      .width(44)
      .height(44)
      .onClick(() => action())
      .accessibilityText(label)
  }

  @Builder
  header() {
    if (this.searchOpen) {
      Row({ space: 8 }) {
        Search({ value: this.query, placeholder: '搜索书名或作者' })
          .height(40)
          .layoutWeight(1)
          .backgroundColor($r('app.color.bg_secondary'))
          .placeholderColor($r('app.color.text_muted'))
          .textFont({ size: 15 })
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
      Row({ space: 2 }) {
        this.headerTitle()
        Blank()
        this.iconAction($r('sys.symbol.magnifyingglass'), '搜索书籍', (): void => {
          this.searchOpen = true;
        })
        Column() {
          SymbolGlyph(this.store.settings.shelfGrid ? $r('sys.symbol.list_bullet') : $r('sys.symbol.square_grid_2x2'))
            .fontSize(21)
            .fontColor([$r('app.color.text_primary')])
        }
        .width(44)
        .height(44)
        .justifyContent(FlexAlign.Center)
        .onClick((): void => {
          this.store.settings.shelfGrid = !this.store.settings.shelfGrid;
          this.store.settingsChanged();
        })
        .accessibilityText(this.store.settings.shelfGrid ? '切换列表' : '切换网格')
        Column() {
          SymbolGlyph($r('sys.symbol.plus'))
            .fontSize(22)
            .fontColor([$r('app.color.text_primary')])
        }
        .width(44)
        .height(44)
        .justifyContent(FlexAlign.Center)
        .accessibilityText('导入书籍')
        .bindMenu([
          {
            value: '选择书籍文件', action: (): void => {
              this.importFiles();
            }
          },
          {
            value: '授权本地书库文件夹', action: (): void => {
              this.importFolder();
            }
          }
        ])
      }
      .width('100%')
      .padding({ left: 16, right: 12, top: 8, bottom: 8 })
    }
  }

  @Builder
  chips() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(this.filterChips(), (id: string) => {
          Text(this.chipLabel(id))
            .fontSize(13)
            .fontWeight(this.filter === id ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.filter === id ? Color.White : $r('app.color.text_secondary'))
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .borderRadius(9)
            .backgroundColor(this.filter === id ? $r('app.color.accent_blue') : $r('app.color.bg_secondary'))
            .border({ width: this.filter === id ? 0 : 0.8, color: $r('app.color.border_subtle') })
            .onClick((): void => {
              this.filter = id;
            })
        }, (id: string): string => id)
        Text('＋')
          .fontSize(14)
          .fontColor($r('app.color.text_muted'))
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .borderRadius(9)
          .border({ width: 0.8, color: $r('app.color.border_subtle') })
          .onClick((): void => this.openGroups(null))
          .accessibilityText('管理分组')
      }
      .padding({ left: 16, right: 16, top: 4, bottom: 8 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
  }

  /**
   * 不把 BookRecord 当 @Builder 参数：V2 的 Builder 参数是值捕获，
   * 读完回来时卡片会停在旧进度（进度条 0% / 网格 21%）。这里直接读 this.next()。
   */
  @Builder
  continueCard() {
    if (this.next()) {
      Row({ space: 12 }) {
        BookCover({ book: this.next() as BookRecord, w: 48, h: 66, radius: 6 })
        Column({ space: 3 }) {
          Text('继续阅读')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.accent_blue'))
          Text((this.next() as BookRecord).title)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(`${(this.next() as BookRecord).chapterTitle || '第 1 章'} · ${formatPercent((this.next() as BookRecord).progress)}`)
            .fontSize(12)
            .fontColor($r('app.color.text_muted'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Row() {
            Row()
              .height(2)
              .width(`${Math.max(2, Math.round((this.next() as BookRecord).progress * 100))}%`)
              .backgroundColor($r('app.color.accent_blue'))
          }
          .width('100%')
          .height(2)
          .borderRadius(1)
          .backgroundColor($r('app.color.divider'))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .padding(16)
      .borderRadius(12)
      .backgroundColor($r('app.color.bg_secondary'))
      .border({ width: 0.8, color: $r('app.color.border_subtle') })
      .margin({ bottom: 12 })
      .onClick((): void => this.open(this.next() as BookRecord))
    }
  }

  @Builder
  gridItem(b: BookRecord) {
    Column({ space: 8 }) {
      BookCover({ book: b, w: this.coverW(), h: Math.round(this.coverW() * 1.38), radius: 8 })
        .width(this.coverW())
      Text(b.title)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .lineHeight(18)
      Text(bookSubtitle(b))
        .fontSize(12)
        .fontColor($r('app.color.text_muted'))
        .maxLines(1)
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onClick((): void => this.open(b))
    .bindContextMenu(this.bookMenu(b), ResponseType.LongPress)
  }

  @Builder
  listItem(b: BookRecord) {
    Row({ space: 12 }) {
      BookCover({ book: b, w: 44, h: 60, radius: 5 })
      Column({ space: 3 }) {
        Text(b.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(b.author || bookSubtitle(b))
          .fontSize(12)
          .fontColor($r('app.color.text_muted'))
          .maxLines(1)
        if (b.lastReadAt > 0 && b.progress > 0) {
          Text(`${b.chapterTitle || ''} · ${formatPercent(b.progress)}`)
            .fontSize(11)
            .fontColor($r('app.color.text_muted'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      if (b.finished) {
        Text('已读完')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.success'))
      } else if (b.progress > 0) {
        Text(formatPercent(b.progress))
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_secondary'))
          .fontFeature('"tnum" on')
      }
    }
    .width('100%')
    .padding({ top: 12, bottom: 12 })
    .onClick((): void => this.open(b))
    .bindContextMenu(this.bookMenu(b), ResponseType.LongPress)
  }

  /** 导入中的骨架：不写「正在解析 N 本」，用一块占位封面 + 原生 Loading 表达。 */
  @Builder
  skeletonItem() {
    Column({ space: 8 }) {
      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width('100%')
          .height('100%')
          .borderRadius(8)
          .backgroundColor($r('app.color.fill_subtle'))
        LoadingProgress()
          .width(22)
          .height(22)
          .color($r('app.color.text_muted'))
      }
      .width(this.coverW())
      .height(Math.round(this.coverW() * 1.38))
      Row()
        .width('68%')
        .height(10)
        .borderRadius(5)
        .backgroundColor($r('app.color.fill_subtle'))
      Row()
        .width('38%')
        .height(8)
        .borderRadius(4)
        .backgroundColor($r('app.color.fill_subtle'))
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  skeletonList() {
    Row({ space: 12 }) {
      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width('100%')
          .height('100%')
          .borderRadius(5)
          .backgroundColor($r('app.color.fill_subtle'))
        LoadingProgress()
          .width(18)
          .height(18)
          .color($r('app.color.text_muted'))
      }
      .width(44)
      .height(60)
      Column({ space: 8 }) {
        Row().width('62%').height(10).borderRadius(5).backgroundColor($r('app.color.fill_subtle'))
        Row().width('36%').height(8).borderRadius(4).backgroundColor($r('app.color.fill_subtle'))
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ top: 12, bottom: 12 })
  }

  @Builder
  bookMenu(b: BookRecord) {
    Menu() {
      MenuItem({ content: b.finished ? '标记为在读' : '标记已读完' })
        .onClick((): void => this.toggleFinished(b))
      MenuItem({ content: '移动到分组…' })
        .onClick((): void => this.openGroups(b))
      MenuItem({ content: '移除…' })
        .onClick((): void => this.confirmDelete(b))
    }
  }

  @Builder
  body() {
    Scroll() {
      Column() {
        if (this.next()) {
          this.continueCard()
        }
        Row() {
          Text(this.query.trim() ? `搜索结果 · ${this.visible().length} 本` : '本地书库')
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_muted'))
          Blank()
          Row({ space: 3 }) {
            Text(this.sortLabel())
              .fontSize(11)
              .fontColor($r('app.color.text_muted'))
            Image($r('app.media.ic_chevron_right'))
              .width(11)
              .height(11)
              .fillColor($r('app.color.text_muted'))
              .rotate({ angle: 90 })
          }
          .padding({ top: 8, bottom: 8 })
          .bindMenu([
            {
              value: '最近阅读', action: (): void => {
                this.store.settings.shelfSort = 'recent';
                this.store.settingsChanged();
              }
            },
            {
              value: '加入时间', action: (): void => {
                this.store.settings.shelfSort = 'added';
                this.store.settingsChanged();
              }
            },
            {
              value: '书名', action: (): void => {
                this.store.settings.shelfSort = 'title';
                this.store.settingsChanged();
              }
            }
          ])
        }
        .width('100%')
        .padding({ top: 24, bottom: 8 })
        if (this.visible().length === 0) {
          Column() {
            if (this.store.books.length === 0) {
              EmptyHint({
                icon: $r('sys.symbol.book_open_fill'), title: '书架还是空的',
                body: '从本机导入 EPUB / TXT / PDF。',
                actionLabel: '选择书籍文件', onAction: (): void => {
                  this.importFiles();
                }
              })
            } else {
              EmptyHint({
                icon: $r('sys.symbol.magnifyingglass'), title: '没有符合条件的书',
                body: '换个关键词或筛选条件。',
                actionLabel: '清除筛选', onAction: (): void => {
                  this.query = '';
                  this.filter = 'all';
                }
              })
            }
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        } else if (this.store.settings.shelfGrid) {
          Grid() {
            if (this.store.importing > 0) {
              GridItem() {
                this.skeletonItem()
              }
            }
            ForEach(this.visible(), (b: BookRecord) => {
              GridItem() {
                this.gridItem(b)
              }
            }, (b: BookRecord): string => b.id)
          }
          .columnsTemplate(`repeat(${this.columns()}, 1fr)`)
          .columnsGap(Layout.shelfGap(this.store.currentBreakpoint))
          .rowsGap(16)
          .width('100%')
          .layoutDirection(GridDirection.Row)
        } else {
          Column() {
            if (this.store.importing > 0) {
              this.skeletonList()
            }
            ForEach(this.visible(), (b: BookRecord) => {
              this.listItem(b)
            }, (b: BookRecord): string => b.id)
          }
          .width('100%')
        }
        Blank().height(24)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
      .onAreaChange((_o: Area, n: Area): void => {
        // onAreaChange 给的是含 padding 的边框宽；书架左右各 16，不扣掉会让封面宽出一圈、
        // 把 Grid 的 columnsGap 挤没（两本书贴在一起）
        const w = Math.max(0, Number(n.width) - 32);
        if (w > 0 && Math.abs(w - this.contentW) > 1) this.contentW = w;
      })
    }
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .align(Alignment.TopStart)
  }

  @Builder
  groupSheet() {
    Column() {
      Row() {
        Text(this.manageGroups ? '管理分组' : '移动到分组')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Blank()
        Text(this.manageGroups ? '完成' : '保存')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.accent_blue'))
          .padding({ left: 12, top: 8, bottom: 8 })
          .onClick((): void => {
            if (this.manageGroups) {
              this.groupOpen = false;
            } else {
              this.commitGroups();
            }
          })
      }
      .width('100%')
      .padding({ left: 20, right: 12, top: 14, bottom: 6 })

      Row({ space: 8 }) {
        TextInput({ text: this.newGroupName, placeholder: '新分组名，例如「技术书」' })
          .fontSize(14)
          .height(38)
          .layoutWeight(1)
          .backgroundColor($r('app.color.bg_primary'))
          .fontColor($r('app.color.text_primary'))
          .placeholderColor($r('app.color.text_muted'))
          .onChange((v: string): void => {
            this.newGroupName = v;
          })
        Button('新建')
          .height(38)
          .fontSize(13)
          .fontColor(Color.White)
          .backgroundColor($r('app.color.accent_blue'))
          .borderRadius(9)
          .enabled(this.newGroupName.trim().length > 0)
          .onClick((): void => {
            this.createGroup();
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 8, bottom: 8 })

      List() {
        ForEach(this.store.groups, (g: ShelfGroup) => {
          ListItem() {
            Row({ space: 10 }) {
              SymbolGlyph(this.manageGroups || this.pendingGroups.indexOf(g.id) >= 0
                ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
                .fontSize(20)
                .fontColor([this.manageGroups || this.pendingGroups.indexOf(g.id) >= 0
                  ? $r('app.color.accent_blue') : $r('app.color.text_muted')])
              Text(g.name)
                .fontSize(15)
                .fontColor($r('app.color.text_primary'))
                .layoutWeight(1)
              if (this.manageGroups) {
                SymbolGlyph($r('sys.symbol.trash'))
                  .fontSize(17)
                  .fontColor([$r('app.color.text_muted')])
                  .padding(6)
                  .onClick((): void => {
                    this.deleteGroup(g);
                  })
                  .accessibilityText('删除分组')
              }
            }
            .width('100%')
            .height(50)
            .padding({ left: 20, right: 16 })
            .onClick((): void => {
              if (this.manageGroups) return;
              this.toggleGroup(g);
            })
          }
        }, (g: ShelfGroup): string => g.id)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .divider({ strokeWidth: 0.6, color: $r('app.color.divider'), startMargin: 20, endMargin: 20 })

      if (this.store.groups.length === 0) {
        Text('还没有分组。')
          .fontSize(13)
          .fontColor($r('app.color.text_muted'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 24, bottom: 24 })
      }
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Column() {
      this.header()
      this.chips()
      this.body()
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg_primary'))
    .bindSheet($$this.groupOpen, this.groupSheet(), {
      detents: [SheetSize.FIT_CONTENT, SheetSize.LARGE],
      showClose: false,
      dragBar: true,
      backgroundColor: $r('app.color.bg_elevated'),
      onDisappear: (): void => {
        this.groupBook = null;
      }
    })
  }
}
