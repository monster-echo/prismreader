import { Colors } from '../common/Colors';
/**
 * 订阅列表：文章流 + 源筛选 + 添加 / OPML / 源管理。
 * 只做「选一篇去读」，排版和阅读交给阅读页。
 */
import { promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { AppStore } from '../services/AppStore';
import { EmptyHint } from '../components/AppWidgets';
import { FeedItemRecord, FeedRecord } from './FeedModel';
import { FeedStore } from './FeedStore';

const FILTER_ALL = 'all';
const FILTER_UNREAD = 'unread';
const FILTER_FEED = 'feed:';

function relativeTime(ms: number): string {
  if (ms <= 0) return '';
  const diff = Date.now() - ms;
  if (diff < 60 * 1000) return '刚刚';
  if (diff < 60 * 60 * 1000) return `${Math.floor(diff / 60000)} 分钟前`;
  if (diff < 24 * 60 * 60 * 1000) return `${Math.floor(diff / 3600000)} 小时前`;
  if (diff < 7 * 24 * 60 * 60 * 1000) return `${Math.floor(diff / 86400000)} 天前`;
  const d = new Date(ms);
  return `${d.getMonth() + 1}月${d.getDate()}日`;
}

function readTextFromUri(uri: string): string {
  try {
    return fs.readTextSync(uri);
  } catch (_e) {
    // 选择器返回的 URI 不一定能直接 readTextSync，退回 fd 读
  }
  try {
    const file = fs.openSync(uri, fs.OpenMode.READ_ONLY);
    try {
      const stat = fs.statSync(file.fd);
      if (stat.size <= 0 || stat.size > 4 * 1024 * 1024) return '';
      const buffer = new ArrayBuffer(stat.size);
      fs.readSync(file.fd, buffer);
      return util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buffer));
    } finally {
      fs.closeSync(file.fd);
    }
  } catch (_e) {
    return '';
  }
}

@ComponentV2
export struct FeedsView {
  @Param query: string = '';
  @Param onOpenArticle: (id: string) => void = (_id: string): void => {};
  @Param onToast: (msg: string) => void = (_msg: string): void => {};

  @Local store: FeedStore = FeedStore.getInstance();
  @Local filter: string = FILTER_ALL;
  @Local sheetOpen: boolean = false;
  @Local panel: string = '';
  @Local addUrl: string = '';
  @Local addError: string = '';
  @Local adding: boolean = false;
  @Local opmlBusy: boolean = false;

  aboutToAppear(): void {
    this.store.init(AppStore.getInstance()).then((): void => {
      this.store.refreshIfStale().catch((): void => {});
    }).catch((): void => {});
  }

  private ctx(): common.UIAbilityContext | null {
    return AppStore.getInstance().getContext();
  }

  private feedName(id: string): string {
    const f = this.store.findFeed(id);
    return f ? f.title : '订阅';
  }

  private filters(): string[] {
    const out: string[] = [FILTER_ALL, FILTER_UNREAD];
    for (let i = 0; i < this.store.feeds.length; i++) out.push(FILTER_FEED + this.store.feeds[i].id);
    return out;
  }

  private filterLabel(id: string): string {
    if (id === FILTER_ALL) return '全部';
    if (id === FILTER_UNREAD) return '未读';
    return this.feedName(id.substring(FILTER_FEED.length));
  }

  private feedOfFilter(): string {
    return this.filter.indexOf(FILTER_FEED) === 0 ? this.filter.substring(FILTER_FEED.length) : '';
  }

  private visibleItems(): FeedItemRecord[] {
    const q = this.query.trim().toLowerCase();
    const feedId = this.feedOfFilter();
    const out: FeedItemRecord[] = [];
    for (let i = 0; i < this.store.items.length; i++) {
      const item = this.store.items[i];
      if (this.filter === FILTER_UNREAD && item.read) continue;
      if (feedId && item.feedId !== feedId) continue;
      if (q) {
        const hay = `${item.title} ${item.summary} ${this.feedName(item.feedId)}`.toLowerCase();
        if (hay.indexOf(q) < 0) continue;
      }
      out.push(item);
    }
    out.sort((a: FeedItemRecord, b: FeedItemRecord): number => b.publishedAt - a.publishedAt);
    return out.slice(0, 300);
  }

  private unreadTotal(): number {
    let n = 0;
    for (let i = 0; i < this.store.feeds.length; i++) n += this.store.unreadOf(this.store.feeds[i].id);
    return n;
  }

  private openAdd(): void {
    this.addUrl = '';
    this.addError = '';
    this.panel = 'add';
    this.sheetOpen = true;
  }

  private openSources(): void {
    this.panel = 'sources';
    this.sheetOpen = true;
  }

  private async add(): Promise<void> {
    if (this.adding) return;
    const url = this.addUrl.trim();
    if (!url) {
      this.addError = '请输入订阅地址';
      return;
    }
    this.adding = true;
    this.addError = '';
    const r = await this.store.addFeed(url);
    this.adding = false;
    if (!r.ok) {
      this.addError = r.message;
      return;
    }
    this.sheetOpen = false;
    this.onToast(r.message);
  }

  private async importOpml(): Promise<void> {
    const ctx = this.ctx();
    if (!ctx || this.opmlBusy) return;
    this.opmlBusy = true;
    try {
      const docPicker = new picker.DocumentViewPicker(ctx);
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      options.fileSuffixFilters = ['OPML|.opml,.xml'];
      const uris = await docPicker.select(options);
      if (!uris || uris.length === 0) return;
      const text = readTextFromUri(uris[0]);
      if (!text) {
        this.onToast('读不到这个 OPML 文件');
        return;
      }
      const r = await this.store.importOpml(text);
      this.onToast(`导入 ${r.added} 个订阅${r.skipped > 0 ? `，跳过 ${r.skipped}` : ''}`);
    } catch (e) {
      this.onToast('导入已取消');
    } finally {
      this.opmlBusy = false;
    }
  }

  private async exportOpml(): Promise<void> {
    const ctx = this.ctx();
    if (!ctx || this.opmlBusy) return;
    if (this.store.feeds.length === 0) {
      this.onToast('还没有订阅可以导出');
      return;
    }
    this.opmlBusy = true;
    try {
      const saver = new picker.DocumentViewPicker(ctx);
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = ['棱镜阅读器订阅.opml'];
      options.fileSuffixChoices = ['.opml'];
      const uris = await saver.save(options);
      if (!uris || uris.length === 0) return;
      const text = this.store.exportOpml();
      const file = await fs.open(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        await fs.write(file.fd, text);
      } finally {
        fs.closeSync(file.fd);
      }
      this.onToast(`已导出 ${this.store.feeds.length} 个订阅`);
    } catch (e) {
      this.onToast('导出已取消');
    } finally {
      this.opmlBusy = false;
    }
  }

  private confirmRemove(feed: FeedRecord): void {
    // 菜单子窗口关闭动画期间不要直接弹 Dialog，否则点击会被吞掉。
    setTimeout((): void => {
      this.getUIContext().getPromptAction().showDialog({
        title: `移除「${feed.title}」？`,
        message: '会删除这个源的订阅记录和已缓存文章；不影响原网站。',
        buttons: [{ text: '移除', color: Colors.danger }, { text: '取消', color: Colors.slate400 }]
      }).then((res: promptAction.ShowDialogSuccessResponse): void => {
        if (res.index === 0) {
          this.store.removeFeed(feed.id).then((): void => {
            if (this.filter === FILTER_FEED + feed.id) this.filter = FILTER_ALL;
            this.onToast('已移除订阅');
          }).catch((): void => this.onToast('移除失败'));
        }
      }).catch((): void => this.onToast('无法打开确认框，请重试'));
    }, 120);
  }

  private toggleRead(item: FeedItemRecord): void {
    this.store.markRead(item.id, !item.read).then((): void => {
      this.onToast(item.read ? '已标为未读' : '已标为已读');
    }).catch((): void => {});
  }

  private star(item: FeedItemRecord): void {
    this.store.toggleStar(item.id).then((): void => {
      this.onToast(item.starred ? '已取消收藏' : '已收藏');
    }).catch((): void => {});
  }

  private deleteItem(item: FeedItemRecord): void {
    this.store.deleteItem(item.id).then((): void => this.onToast('已删除这篇文章')).catch((): void => {});
  }

  @Builder
  chip(id: string) {
    Text(this.filterLabel(id))
      .fontSize(13)
      .fontWeight(this.filter === id ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.filter === id ? Color.White : $r('app.color.text_secondary'))
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .borderRadius(9)
      .backgroundColor(this.filter === id ? $r('app.color.accent_solid') : $r('app.color.bg_secondary'))
      .border({ width: this.filter === id ? 0 : 0.8, color: $r('app.color.border_subtle') })
      .onClick((): void => {
        this.filter = id;
      })
  }

  @Builder
  feedToolbar() {
    Column({ space: 4 }) {
      Row() {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.filters(), (id: string) => {
              this.chip(id)
            }, (id: string): string => id)
          }
          .padding({ left: 16, right: 8 })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .align(Alignment.TopStart)
        .layoutWeight(1)

        if (this.store.refreshing) {
          LoadingProgress().width(20).height(20).color($r('app.color.text_muted'))
            .margin({ left: 4, right: 12 })
        } else {
          Text('刷新')
            .fontSize(13)
            .fontColor($r('app.color.accent_blue'))
            .padding({ left: 8, right: 12, top: 8, bottom: 8 })
            .onClick((): void => {
              this.store.refreshAll().catch((): void => {});
            })
        }
        Text('＋')
          .fontSize(24)
          .fontColor($r('app.color.text_primary'))
          .padding({ left: 8, right: 16, bottom: 2 })
          .accessibilityText('添加订阅')
          .bindMenu([
            { value: '添加订阅源', action: (): void => this.openAdd() },
            { value: '导入 OPML', action: (): void => { this.importOpml(); } },
            { value: '导出 OPML', action: (): void => { this.exportOpml(); } },
            { value: '管理订阅', action: (): void => this.openSources() },
            {
              value: '全部标为已读', action: (): void => {
                this.store.markAllRead('').then((): void => this.onToast('全部已读')).catch((): void => {});
              }
            }
          ])
      }
      .width('100%')

      Row() {
        if (this.store.feeds.length > 0) {
          Text(this.query.trim() ? `搜索到 ${this.visibleItems().length} 篇` : (this.unreadTotal() > 0 ? `${this.unreadTotal()} 篇未读` : '全部已读'))
            .fontSize(12)
            .fontColor($r('app.color.text_muted'))
        }
        Blank()
        if (this.store.message) {
          Text(this.store.message)
            .fontSize(11)
            .fontColor($r('app.color.text_muted'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 2, bottom: 6 })
    }
    .width('100%')
  }

  @Builder
  itemMenu(item: FeedItemRecord) {
    Menu() {
      MenuItem({ content: item.starred ? '取消收藏' : '收藏' })
        .onClick((): void => this.star(item))
      MenuItem({ content: item.read ? '标为未读' : '标为已读' })
        .onClick((): void => this.toggleRead(item))
      MenuItem({ content: '删除这篇文章' })
        .onClick((): void => this.deleteItem(item))
    }
  }

  @Builder
  itemRow(item: FeedItemRecord) {
    Row({ space: 10 }) {
      Column({ space: 4 }) {
        Text(item.title)
          .fontSize(15)
          .fontWeight(item.read ? FontWeight.Normal : FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        if (item.summary) {
          Text(item.summary)
            .fontSize(12)
            .fontColor($r('app.color.text_muted'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
        Row({ space: 6 }) {
          Text(this.feedName(item.feedId))
            .fontSize(11)
            .fontColor($r('app.color.text_muted'))
            .maxLines(1)
          if (item.publishedAt > 0) {
            Text('·').fontSize(11).fontColor($r('app.color.text_muted'))
            Text(relativeTime(item.publishedAt))
              .fontSize(11)
              .fontColor($r('app.color.text_muted'))
          }
          if (item.starred) {
            SymbolGlyph($r('sys.symbol.star_fill'))
              .fontSize(12)
              .fontColor([$r('app.color.accent_blue')])
          }
        }
        .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (!item.read) {
        Row()
          .width(6)
          .height(6)
          .borderRadius(3)
          .backgroundColor($r('app.color.accent_solid'))
      }
    }
    .width('100%')
    .padding({ top: 12, bottom: 12 })
    .onClick((): void => this.onOpenArticle(item.id))
    .bindContextMenu(this.itemMenu(item), ResponseType.LongPress)
  }

  @Builder
  body() {
    if (this.store.loading) {
      Column() {
        LoadingProgress().width(28).height(28).color($r('app.color.text_muted'))
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else if (this.store.feeds.length === 0) {
      EmptyHint({
        icon: $r('sys.symbol.list_bullet'), title: '还没有订阅',
        body: '添加一个 RSS / Atom 地址，或导入 OPML。',
        actionLabel: '添加订阅源', onAction: (): void => this.openAdd()
      })
    } else if (this.visibleItems().length === 0) {
      Column() {
        Text(this.filter === FILTER_UNREAD ? '没有未读文章' : '这里还没有文章')
          .fontSize(14)
          .fontColor($r('app.color.text_muted'))
        if (this.filter !== FILTER_ALL) {
          Text('换个筛选看看')
            .fontSize(12)
            .fontColor($r('app.color.text_muted'))
            .margin({ top: 6 })
            .onClick((): void => {
              this.filter = FILTER_ALL;
            })
        }
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
    } else {
      List() {
        ForEach(this.visibleItems(), (item: FeedItemRecord) => {
          ListItem() {
            this.itemRow(item)
          }
        }, (item: FeedItemRecord): string => `${item.id}:${item.read ? 1 : 0}:${item.starred ? 1 : 0}`)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .divider({ strokeWidth: 0.6, color: $r('app.color.divider'), startMargin: 16, endMargin: 16 })
      .padding({ left: 16, right: 16 })
    }
  }

  @Builder
  addSheet() {
    Column() {
      Row() {
        Text('添加订阅源')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Blank()
        Text('取消')
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: 12, top: 8, bottom: 8 })
          .onClick((): void => {
            this.sheetOpen = false;
          })
      }
      .width('100%')
      .padding({ left: 20, right: 16, top: 14, bottom: 6 })

      Column({ space: 12 }) {
        TextInput({ text: this.addUrl, placeholder: 'https://example.com/feed' })
          .height(46)
          .fontSize(14)
          .backgroundColor($r('app.color.bg_primary'))
          .fontColor($r('app.color.text_primary'))
          .placeholderColor($r('app.color.text_muted'))
          .type(InputType.URL)
          .onChange((v: string): void => {
            this.addUrl = v;
            this.addError = '';
          })
          .onSubmit((): void => {
            this.add();
          })
        Text('可以填 RSS / Atom 地址，也可以填站点首页，我会尝试自动发现。')
          .fontSize(11)
          .fontColor($r('app.color.text_muted'))
          .width('100%')
        if (this.addError) {
          Text(this.addError)
            .fontSize(12)
            .fontColor($r('app.color.danger'))
            .width('100%')
        }
        Button(this.adding ? '正在抓取…' : '添加')
          .width('100%')
          .height(46)
          .fontSize(15)
          .fontColor(Color.White)
          .backgroundColor($r('app.color.accent_solid'))
          .borderRadius(12)
          .enabled(!this.adding && this.addUrl.trim().length > 0)
          .onClick((): void => {
            this.add();
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 10 })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  sourceRow(feed: FeedRecord) {
    Row({ space: 12 }) {
      Column({ space: 3 }) {
        Text(feed.title)
          .fontSize(15)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(feed.error ? `错误：${feed.error}` : feed.url)
          .fontSize(11)
          .fontColor(feed.error ? $r('app.color.danger') : $r('app.color.text_muted'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text(`${this.store.unreadOf(feed.id)}`)
        .fontSize(12)
        .fontColor($r('app.color.text_muted'))
        .fontFeature('"tnum" on')
      SymbolGlyph($r('sys.symbol.trash'))
        .fontSize(17)
        .fontColor([$r('app.color.text_muted')])
        .padding(6)
        .onClick((): void => this.confirmRemove(feed))
        .accessibilityText('移除订阅')
    }
    .width('100%')
    .height(58)
    .padding({ left: 20, right: 12 })
    .onClick((): void => {
      this.filter = FILTER_FEED + feed.id;
      this.sheetOpen = false;
    })
  }

  @Builder
  sourcesSheet() {
    Column() {
      Row() {
        Text('管理订阅')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Blank()
        Text('完成')
          .fontSize(14)
          .fontColor($r('app.color.accent_blue'))
          .padding({ left: 12, top: 8, bottom: 8 })
          .onClick((): void => {
            this.sheetOpen = false;
          })
      }
      .width('100%')
      .padding({ left: 20, right: 16, top: 14, bottom: 6 })

      List() {
        ForEach(this.store.feeds, (feed: FeedRecord) => {
          ListItem() {
            this.sourceRow(feed)
          }
        }, (feed: FeedRecord): string => `${feed.id}:${feed.error}`)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .divider({ strokeWidth: 0.6, color: $r('app.color.divider'), startMargin: 20, endMargin: 20 })

      if (this.store.feeds.length === 0) {
        Text('还没有订阅源。')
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
  panelBody() {
    if (this.panel === 'add') {
      this.addSheet()
    } else {
      this.sourcesSheet()
    }
  }

  build() {
    Column() {
      this.feedToolbar()
      this.body()
    }
    .width('100%')
    .height('100%')
    .bindSheet($$this.sheetOpen, this.panelBody(), {
      height: this.panel === 'add' ? 330 : 560,
      showClose: false,
      dragBar: true,
      backgroundColor: $r('app.color.bg_elevated'),
      onDisappear: (): void => {
        this.panel = '';
      }
    })
  }
}
