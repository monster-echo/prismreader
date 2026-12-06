import { Colors } from '../common/Colors';
import { pasteboard } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';
import { BookRecord, ShelfGroup, formatPercent } from '../book/Model';
import {
  GROUP_FILTER_PREFIX,
  SUBJECT_FILTER_PREFIX,
  SubjectCount,
  UNCATEGORIZED_FILTER,
  continueCandidate,
  filterBooks,
  formatLabel,
  searchBooks,
  sortBooks,
  subjectCounts,
  uncategorizedCount
} from '../book/ShelfLogic';
import { cleanSubjects } from '../book/Subjects';
import { TtsController } from '../services/TtsController';
import { Layout } from '../common/Layout';
import { AppConstants } from '../common/Constants';
import { AppStore } from '../services/AppStore';
import { WifiTransfer } from '../services/WifiTransfer';
import { BookCover, EmptyHint, bookSubtitle } from '../components/AppWidgets';
import { FeedsView } from '../feeds/FeedsView';

/**
 * 书架首页。
 *
 * 「继续阅读」永远只推一本；筛选与搜索叠加；长按书籍给出管理动作，
 * 导入按钮只有两个入口（选文件 / 授权文件夹），不做多级菜单。
 */
@ComponentV2
export struct ShelfPage {
  @Param onOpenBook: (bookId: string) => void = (bookId: string): void => {};
  @Param onOpenArticle: (id: string) => void = (id: string): void => {};
  @Param onToast: (msg: string) => void = (msg: string): void => {};

  @Local store: AppStore = AppStore.getInstance();
  @Local mode: string = 'books';
  @Local tts: TtsController = TtsController.getInstance();
  @Local query: string = '';
  @Local searchOpen: boolean = false;
  @Local filter: string = 'all';
  @Local contentW: number = 328;
  @Local sheetOpen: boolean = false;
  @Local panel: string = '';
  @Local groupBook: BookRecord | null = null;
  @Local pendingGroups: string[] = [];
  @Local newGroupName: string = '';
  @Local manageGroups: boolean = false;
  @Local metaBook: BookRecord | null = null;
  @Local metaTitle: string = '';
  @Local metaAuthor: string = '';
  @Local metaSubjects: string = '';
  @Local wifi: WifiTransfer = WifiTransfer.getInstance();
  @Local batchMode: boolean = false;
  @Local selectedIds: string[] = [];
  @Local batchGrouping: boolean = false;
  @Local pendingDeleteBook: BookRecord | null = null;
  @Local pendingBatchDeleteCount: number = 0;

  aboutToDisappear(): void {
    this.wifi.stop().catch((): void => {});
  }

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
    const out: string[] = ['all', 'reading', 'finished', 'epub', 'txt', 'pdf', 'md', 'cbz', 'mobi', 'subjects'];
    for (let i = 0; i < this.store.groups.length; i++) {
      out.push(GROUP_FILTER_PREFIX + this.store.groups[i].id);
    }
    return out;
  }

  private subjectName(): string {
    if (this.filter.indexOf(SUBJECT_FILTER_PREFIX) === 0) {
      return this.filter.substring(SUBJECT_FILTER_PREFIX.length);
    }
    if (this.filter === UNCATEGORIZED_FILTER) return '未分类';
    return '';
  }

  /** 让卡片跟着进度 / 分类变化重建；只按 id 做 key 时，听书推进的进度不会刷新。 */
  private bookKey(b: BookRecord): string {
    return `${b.id}:${b.progress.toFixed(3)}:${b.lastReadAt}:${b.finished ? 1 : 0}:${b.missing ? 1 : 0}:${b.title}:${b.subjects.join(',')}`;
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
    if (id === 'txt') return 'TXT';
    if (id === 'pdf') return 'PDF';
    if (id === 'md') return 'MD';
    if (id === 'cbz') return 'CBZ';
    if (id === 'mobi') return 'MOBI';
    if (id === 'subjects') return this.subjectName() || '分类';
    const gid = id.substring(GROUP_FILTER_PREFIX.length);
    for (let i = 0; i < this.store.groups.length; i++) {
      if (this.store.groups[i].id === gid) return this.store.groups[i].name;
    }
    return '分组';
  }

  private toggleBatchMode(): void {
    this.batchMode = !this.batchMode;
    this.selectedIds = [];
  }

  private isSelected(id: string): boolean {
    return this.selectedIds.indexOf(id) >= 0;
  }

  private toggleSelectBook(id: string): void {
    const at = this.selectedIds.indexOf(id);
    if (at >= 0) {
      const next = this.selectedIds.slice();
      next.splice(at, 1);
      this.selectedIds = next;
    } else {
      this.selectedIds = this.selectedIds.concat([id]);
    }
  }

  private selectAllVisible(): void {
    const vis = this.visible();
    if (this.selectedIds.length === vis.length && vis.length > 0) {
      this.selectedIds = [];
      return;
    }
    this.selectedIds = vis.map((b: BookRecord): string => b.id);
  }

  private openWifiTransfer(): void {
    const ctx = this.store.getContext();
    if (!ctx) return;
    this.panel = 'wifi';
    this.sheetOpen = true;
    this.wifi.start(ctx, this.store).catch((): void => {});
  }

  private copyWifiUrl(): void {
    if (!this.wifi.url) return;
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.wifi.url);
      pasteboard.getSystemPasteboard().setData(data).then((): void => {
        this.onToast('传书地址已复制');
      }).catch((): void => {});
    } catch (_e) {
      // ignore
    }
  }

  private async batchFinishSelected(): Promise<void> {
    if (this.selectedIds.length === 0) return;
    const n = this.selectedIds.length;
    await this.store.markBooksFinished(this.selectedIds, true);
    this.selectedIds = [];
    this.batchMode = false;
    this.onToast(`已将 ${n} 本设为已读完`);
  }

  private openBatchGroups(): void {
    if (this.selectedIds.length === 0) {
      this.onToast('请先选择书籍');
      return;
    }
    this.batchGrouping = true;
    this.groupBook = null;
    this.manageGroups = false;
    this.pendingGroups = [];
    this.newGroupName = '';
    this.panel = 'groups';
    this.sheetOpen = true;
  }

  private batchDeleteSelected(): void {
    if (this.selectedIds.length === 0) return;
    this.pendingDeleteBook = null;
    this.pendingBatchDeleteCount = this.selectedIds.length;
  }

  private async executePendingDelete(): Promise<void> {
    const single = this.pendingDeleteBook;
    const batchCount = this.pendingBatchDeleteCount;
    this.pendingDeleteBook = null;
    this.pendingBatchDeleteCount = 0;
    if (single) {
      try {
        await this.store.removeBook(single.id, true);
        this.onToast('已移除');
      } catch (_e) {
        this.onToast('移除失败');
      }
      return;
    }
    if (batchCount > 0 && this.selectedIds.length > 0) {
      const ids = this.selectedIds.slice();
      this.selectedIds = [];
      this.batchMode = false;
      try {
        await this.store.removeBooks(ids, true);
        this.onToast(`已移除 ${ids.length} 本书`);
      } catch (_e) {
        this.onToast('移除失败');
      }
    }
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
        title: '暂不可用',
        message: '可以改用「选择书籍文件」一次导入一本或多本书。',
        buttons: [{ text: '选择文件', color: Colors.blue }, { text: '取消', color: Colors.slate400 }]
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
    // 使用页面内确认弹层代替子窗口 PromptAction，避免与长按菜单退场动画竞争导致点击无反应
    this.pendingBatchDeleteCount = 0;
    this.pendingDeleteBook = b;
  }

  private async startListening(b: BookRecord): Promise<void> {
    if (this.tts.active && this.tts.bookId === b.id) {
      this.tts.toggle();
      return;
    }
    await this.tts.startAt(b, b.locator.chapter, b.locator.start);
    if (!this.tts.active && this.tts.error) this.onToast(this.tts.error);
  }

  private openGroups(b: BookRecord | null): void {
    this.groupBook = b;
    this.manageGroups = b === null;
    this.pendingGroups = b ? b.groupIds.slice() : [];
    this.newGroupName = '';
    this.panel = 'groups';
    this.sheetOpen = true;
  }

  private openSubjects(): void {
    this.panel = 'subjects';
    this.sheetOpen = true;
  }

  private openMeta(b: BookRecord): void {
    this.metaBook = b;
    this.metaTitle = b.title;
    this.metaAuthor = b.author;
    this.metaSubjects = b.subjects.join('、');
    this.panel = 'meta';
    this.sheetOpen = true;
  }

  private closePanel(): void {
    // 先只收起，内容留到 onDisappear 再清；立刻清空会留下一个白色空 Sheet
    this.sheetOpen = false;
  }

  private async saveMeta(): Promise<void> {
    const b = this.metaBook;
    if (!b) return;
    await this.store.updateBookMeta(b.id, this.metaTitle, this.metaAuthor, cleanSubjects([this.metaSubjects]));
    this.closePanel();
    this.onToast('书籍信息已更新');
  }

  private pickSubject(name: string): void {
    this.filter = name === 'all' ? 'all' : (name === UNCATEGORIZED_FILTER ? UNCATEGORIZED_FILTER : SUBJECT_FILTER_PREFIX + name);
    this.closePanel();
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
      buttons: [{ text: '删除', color: Colors.danger }, { text: '取消', color: Colors.slate400 }]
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
    if (this.batchGrouping && this.selectedIds.length > 0) {
      await this.store.addBooksToGroup(this.selectedIds, this.pendingGroups);
      this.onToast(`已将 ${this.selectedIds.length} 本加入分组`);
      this.batchGrouping = false;
      this.selectedIds = [];
      this.batchMode = false;
      this.closePanel();
      return;
    }
    const b = this.groupBook;
    if (b) {
      await this.store.setBookGroups(b.id, this.pendingGroups);
      this.onToast('分组已更新');
    }
    this.closePanel();
  }

  // ------------------------------------------------------------------ 视图

  @Builder
  headerTitle() {
    Text('棱镜阅读器')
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
        Search({ value: this.query, placeholder: this.mode === 'feeds' ? '搜索订阅文章' : '搜索书名或作者' })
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
      Row({ space: 2 }) {
        this.headerTitle()
        Blank()
        this.iconAction($r('sys.symbol.magnifyingglass'), this.mode === 'feeds' ? '搜索订阅文章' : '搜索书籍',
          (): void => {
            this.searchOpen = true;
          })
        if (this.mode === 'books') {
          Text(this.batchMode ? '完成' : '管理')
            .fontSize(14)
            .fontWeight(this.batchMode ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(this.batchMode ? $r('app.color.accent_blue') : $r('app.color.text_secondary'))
            .padding({ left: 8, right: 8, top: 10, bottom: 10 })
            .onClick((): void => this.toggleBatchMode())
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
            },
            {
              value: 'Wi-Fi 局域网传书', action: (): void => {
                this.openWifiTransfer();
              }
            }
          ])
        }
      }
      .width('100%')
      .padding({ left: 16, right: 12, top: 8, bottom: 8 })
    }
  }


  @Builder
  modeItem(id: string, label: string) {
    Text(label)
      .fontSize(13)
      .fontWeight(this.mode === id ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.mode === id ? $r('app.color.accent_blue') : $r('app.color.text_secondary'))
      .padding({ left: 14, right: 14, top: 6, bottom: 6 })
      .borderRadius(8)
      .backgroundColor(this.mode === id ? $r('app.color.nav_active_bg') : Color.Transparent)
      .onClick((): void => {
        this.mode = id;
        this.searchOpen = false;
        this.query = '';
        this.batchMode = false;
        this.selectedIds = [];
      })
  }

  @Builder
  segmentBar() {
    Row({ space: 2 }) {
      this.modeItem('books', '书')
      this.modeItem('feeds', '订阅')
      Blank()
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 0, bottom: 8 })
  }

  @Builder
  chips() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(this.filterChips(), (id: string) => {
          Text(this.chipLabel(id))
            .fontSize(13)
            .fontWeight((id === 'subjects' ? this.subjectName() !== '' : this.filter === id) ? FontWeight.Medium : FontWeight.Normal)
            .fontColor((id === 'subjects' ? this.subjectName() !== '' : this.filter === id) ? Color.White : $r('app.color.text_secondary'))
            .padding({ left: 12, right: 12, top: 8, bottom: 8 })
            .borderRadius(9)
            .backgroundColor((id === 'subjects' ? this.subjectName() !== '' : this.filter === id) ? $r('app.color.accent_solid') : $r('app.color.bg_secondary'))
            .border({ width: (id === 'subjects' ? this.subjectName() !== '' : this.filter === id) ? 0 : 0.8, color: $r('app.color.border_subtle') })
            .onClick((): void => {
              if (id === 'subjects') {
                this.openSubjects();
                return;
              }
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
    .align(Alignment.TopStart)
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
              .backgroundColor($r('app.color.accent_solid'))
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
      Stack({ alignContent: Alignment.TopEnd }) {
        BookCover({ book: b, w: this.coverW(), h: Math.round(this.coverW() * 1.38), radius: 8 })
          .width(this.coverW())
        if (this.batchMode) {
          SymbolGlyph(this.isSelected(b.id) ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
            .fontSize(22)
            .fontColor([this.isSelected(b.id) ? $r('app.color.accent_blue') : Color.White])
            .padding(6)
            .backgroundColor(Colors.glassInk)
            .borderRadius(14)
            .margin(6)
        }
      }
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
    .onClick((): void => {
      if (this.batchMode) {
        this.toggleSelectBook(b.id);
      } else {
        this.open(b);
      }
    })
    .bindContextMenu(this.bookMenu(b), ResponseType.LongPress)
  }

  @Builder
  listItem(b: BookRecord) {
    Row({ space: 12 }) {
      if (this.batchMode) {
        SymbolGlyph(this.isSelected(b.id) ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
          .fontSize(20)
          .fontColor([this.isSelected(b.id) ? $r('app.color.accent_blue') : $r('app.color.text_muted')])
      }
      BookCover({ book: b, w: 44, h: 60, radius: 5 })
      Column({ space: 3 }) {
        Text(b.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`${formatLabel(b.format)} · ${b.author || bookSubtitle(b)}`)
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
    .onClick((): void => {
      if (this.batchMode) {
        this.toggleSelectBook(b.id);
      } else {
        this.open(b);
      }
    })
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
      MenuItem({ content: this.tts.active && this.tts.bookId === b.id ? (this.tts.playing ? '暂停朗读' : '继续朗读') : '听书' })
        .onClick((): void => {
          this.startListening(b);
        })
      MenuItem({ content: '编辑信息…' })
        .onClick((): void => this.openMeta(b))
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
            }, (b: BookRecord): string => this.bookKey(b))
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
            }, (b: BookRecord): string => this.bookKey(b))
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
              this.closePanel();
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
          .backgroundColor($r('app.color.accent_solid'))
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

  @Builder
  subjectRow(label: string, count: number, selected: boolean, onTap: () => void) {
    Row({ space: 10 }) {
      SymbolGlyph(selected ? $r('sys.symbol.checkmark_circle_fill') : $r('sys.symbol.circle'))
        .fontSize(20)
        .fontColor([selected ? $r('app.color.accent_blue') : $r('app.color.text_muted')])
      Text(label)
        .fontSize(15)
        .fontColor($r('app.color.text_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      Text(`${count}`)
        .fontSize(12)
        .fontColor($r('app.color.text_muted'))
        .fontFeature('"tnum" on')
    }
    .width('100%')
    .height(50)
    .padding({ left: 20, right: 20 })
    .onClick((): void => onTap())
  }

  @Builder
  subjectSheet() {
    Column() {
      Row() {
        Text('按内容分类')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Blank()
        Text('完成')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.accent_blue'))
          .padding({ left: 12, top: 8, bottom: 8 })
          .onClick((): void => this.closePanel())
      }
      .width('100%')
      .padding({ left: 20, right: 12, top: 14, bottom: 6 })

      List() {
        ListItem() {
          this.subjectRow('全部内容', this.store.books.length, this.filter === 'all', (): void => {
            this.pickSubject('all');
          })
        }
        ListItem() {
          this.subjectRow('未分类', uncategorizedCount(this.store.books), this.filter === UNCATEGORIZED_FILTER,
            (): void => {
              this.pickSubject(UNCATEGORIZED_FILTER);
            })
        }
        ForEach(subjectCounts(this.store.books), (s: SubjectCount) => {
          ListItem() {
            this.subjectRow(s.name, s.count,
              this.filter === SUBJECT_FILTER_PREFIX + s.name, (): void => {
                this.pickSubject(s.name);
              })
          }
        }, (s: SubjectCount): string => s.name)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .divider({ strokeWidth: 0.6, color: $r('app.color.divider'), startMargin: 20, endMargin: 20 })

      if (subjectCounts(this.store.books).length === 0) {
        Text('长按书籍 → 编辑信息，可以添加内容分类。')
          .fontSize(12)
          .fontColor($r('app.color.text_muted'))
          .width('100%')
          .textAlign(TextAlign.Center)
          .padding({ top: 18, bottom: 24 })
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  metaField(label: string, value: string, placeholder: string, onChange: (v: string) => void) {
    Column({ space: 6 }) {
      Text(label)
        .fontSize(12)
        .fontColor($r('app.color.text_muted'))
      TextInput({ text: value, placeholder: placeholder })
        .height(42)
        .fontSize(15)
        .backgroundColor($r('app.color.bg_primary'))
        .fontColor($r('app.color.text_primary'))
        .placeholderColor($r('app.color.text_muted'))
        .onChange((v: string): void => onChange(v))
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  metaSheet() {
    Column() {
      Row() {
        Text('书籍信息')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Blank()
        Text('保存')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.metaTitle.trim() ? $r('app.color.accent_blue') : $r('app.color.text_muted'))
          .padding({ left: 12, top: 8, bottom: 8 })
          .onClick((): void => {
            if (this.metaTitle.trim()) this.saveMeta();
          })
      }
      .width('100%')
      .padding({ left: 20, right: 12, top: 14, bottom: 6 })

      Column({ space: 16 }) {
        this.metaField('书名', this.metaTitle, '书名', (v: string): void => {
          this.metaTitle = v;
        })
        this.metaField('作者', this.metaAuthor, '作者', (v: string): void => {
          this.metaAuthor = v;
        })
        this.metaField('内容分类', this.metaSubjects, '历史、技术、文学', (v: string): void => {
          this.metaSubjects = v;
        })
        Text('用顿号或逗号分隔；分类会出现在书架筛选中。')
          .fontSize(11)
          .fontColor($r('app.color.text_muted'))
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 12 })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  wifiSheet() {
    Column({ space: 14 }) {
      Row() {
        Text('Wi-Fi 局域网传书')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Blank()
        Text('停止服务')
          .fontSize(14)
          .fontColor($r('app.color.accent_blue'))
          .padding({ left: 12, top: 8, bottom: 8 })
          .onClick((): void => {
            this.wifi.stop().catch((): void => {});
            this.closePanel();
          })
      }
      .width('100%')

      Text('保持电脑和本机在同一局域网，在浏览器打开下面地址即可拖入 EPUB / TXT / PDF / Markdown / CBZ / MOBI：')
        .fontSize(13)
        .lineHeight(20)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')

      if (this.wifi.error) {
        Text(this.wifi.error)
          .fontSize(13)
          .fontColor($r('app.color.danger'))
          .width('100%')
      } else if (this.wifi.running && this.wifi.url) {
        Row({ space: 10 }) {
          Text(this.wifi.url)
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.accent_blue'))
            .layoutWeight(1)
          Button('复制地址')
            .height(34)
            .fontSize(12)
            .fontColor(Color.White)
            .backgroundColor($r('app.color.accent_solid'))
            .borderRadius(8)
            .onClick((): void => this.copyWifiUrl())
        }
        .width('100%')
        .padding(14)
        .borderRadius(12)
        .backgroundColor($r('app.color.bg_secondary'))
        .border({ width: 0.8, color: $r('app.color.border_subtle') })
      } else {
        Row({ space: 8 }) {
          LoadingProgress().width(18).height(18).color($r('app.color.text_muted'))
          Text('正在开启局域网传书服务…').fontSize(13).fontColor($r('app.color.text_muted'))
        }
      }

      if (this.wifi.receivedCount > 0) {
        Text(`本次已接收 ${this.wifi.receivedCount} 本${this.wifi.lastBook ? ' · 最近：' + this.wifi.lastBook : ''}`)
          .fontSize(12)
          .fontColor($r('app.color.success'))
          .width('100%')
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 20, right: 20, top: 14, bottom: 24 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  batchBar() {
    Row({ space: 8 }) {
      Text(this.selectedIds.length === this.visible().length && this.visible().length > 0 ? '取消全选' : '全选')
        .fontSize(13)
        .fontColor($r('app.color.accent_blue'))
        .padding({ left: 4, right: 6, top: 8, bottom: 8 })
        .onClick((): void => this.selectAllVisible())
      Text(`已选 ${this.selectedIds.length} 本`)
        .fontSize(12)
        .fontColor($r('app.color.text_muted'))
        .layoutWeight(1)
      Button('加分组')
        .height(34)
        .fontSize(12)
        .fontColor($r('app.color.text_primary'))
        .backgroundColor($r('app.color.bg_primary'))
        .border({ width: 0.8, color: $r('app.color.border_subtle') })
        .borderRadius(8)
        .enabled(this.selectedIds.length > 0)
        .onClick((): void => this.openBatchGroups())
      Button('标已读')
        .height(34)
        .fontSize(12)
        .fontColor($r('app.color.text_primary'))
        .backgroundColor($r('app.color.bg_primary'))
        .border({ width: 0.8, color: $r('app.color.border_subtle') })
        .borderRadius(8)
        .enabled(this.selectedIds.length > 0)
        .onClick((): void => {
          this.batchFinishSelected().catch((): void => {});
        })
      Button('移除')
        .height(34)
        .fontSize(12)
        .fontColor(Color.White)
        .backgroundColor($r('app.color.danger_solid'))
        .borderRadius(8)
        .enabled(this.selectedIds.length > 0)
        .onClick((): void => this.batchDeleteSelected())
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 8, bottom: 10 })
    .backgroundColor($r('app.color.bg_secondary'))
    .border({ width: { top: 0.8 }, color: $r('app.color.divider') })
  }

  @Builder
  panelBody() {
    if (this.panel === 'groups') {
      this.groupSheet()
    } else if (this.panel === 'subjects') {
      this.subjectSheet()
    } else if (this.panel === 'meta') {
      this.metaSheet()
    } else if (this.panel === 'wifi') {
      this.wifiSheet()
    }
  }

  @Builder
  deleteConfirmOverlay() {
    Column() {
      Column({ space: 12 }) {
        Text(this.pendingDeleteBook
          ? `移除《${this.pendingDeleteBook.title}》？`
          : `移除选中的 ${this.pendingBatchDeleteCount} 本书？`)
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .width('100%')
        Text(this.pendingDeleteBook
          ? '会删除书架记录、划线与本机书籍副本；原文件（如果是从文件夹授权导入）不受影响。'
          : '会从书架移除并清理应用内副本与笔记。')
          .fontSize(13)
          .lineHeight(20)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
        Row({ space: 10 }) {
          Button('取消')
            .layoutWeight(1)
            .height(40)
            .fontSize(14)
            .fontColor($r('app.color.text_primary'))
            .backgroundColor($r('app.color.bg_primary'))
            .border({ width: 0.8, color: $r('app.color.border_subtle') })
            .borderRadius(10)
            .onClick((): void => {
              this.pendingDeleteBook = null;
              this.pendingBatchDeleteCount = 0;
            })
          Button('移除')
            .layoutWeight(1)
            .height(40)
            .fontSize(14)
            .fontColor(Color.White)
            .backgroundColor($r('app.color.danger_solid'))
            .borderRadius(10)
            .onClick((): void => {
              this.executePendingDelete().catch((): void => {});
            })
        }
        .width('100%')
        .padding({ top: 4 })
      }
      .width('86%')
      .constraintSize({ maxWidth: 380 })
      .padding(20)
      .borderRadius(16)
      .backgroundColor($r('app.color.bg_elevated'))
      .border({ width: 0.8, color: $r('app.color.border_subtle') })
      .shadow({ radius: 24, color: Colors.scrim20, offsetY: 6 })
      .onClick((): void => {})
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(Colors.scrim40)
    .onClick((): void => {
      this.pendingDeleteBook = null;
      this.pendingBatchDeleteCount = 0;
    })
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      Column() {
        this.header()
        this.segmentBar()
        if (this.mode === 'books') {
          this.chips()
          this.body()
          if (this.batchMode) {
            this.batchBar()
          }
        } else {
          Column() {
            FeedsView({
              query: this.query,
              onOpenArticle: (id: string): void => this.onOpenArticle(id),
              onToast: (msg: string): void => this.onToast(msg)
            })
          }
          .width('100%')
          .layoutWeight(1)
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor($r('app.color.bg_primary'))

      if (this.pendingDeleteBook || this.pendingBatchDeleteCount > 0) {
        this.deleteConfirmOverlay()
      }
    }
    .width('100%')
    .height('100%')
    .bindSheet($$this.sheetOpen, this.panelBody(), {
      height: this.panel === 'wifi' ? 320 : (this.panel === 'meta' ? 480 : 560),
      showClose: false,
      dragBar: true,
      backgroundColor: $r('app.color.bg_elevated'),
      onDisappear: (): void => {
        if (this.panel === 'wifi') {
          this.wifi.stop().catch((): void => {});
        }
        this.groupBook = null;
        this.metaBook = null;
        this.batchGrouping = false;
        this.panel = '';
      }
    })
  }
}
