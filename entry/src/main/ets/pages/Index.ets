import { Colors } from '../common/Colors';
import { ReaderLaunchParams } from '../common/Types';
import { Layout } from '../common/Layout';
import { TtsMiniBar } from '../components/TtsMiniBar';
import { TtsPanel } from '../components/TtsPanel';
import { ReaderTheme } from '../common/Types';
import { ThemeManager } from '../common/ThemeManager';
import { TtsController } from '../services/TtsController';
import { FeedStore } from '../feeds/FeedStore';
import { AppStore } from '../services/AppStore';
import { ShelfPage } from '../shelf/ShelfPage';
import { NotesPage } from '../notes/NotesPage';
import { SettingsPage } from '../settings/SettingsPage';

/**
 * 应用壳：书架 / 笔记 / 我的。
 *
 * 手机与折叠屏用底部 Tab；平板横屏与 2in1（lg / xl）换成左侧栏，内容宽度收在 Layout.contentMax。
 * 隐私声明由平台隐私托管在启动前展示；系统文件管理器送进来的书直接导入并打开。
 */
@Entry
@ComponentV2
struct Index {
  @Local store: AppStore = AppStore.getInstance();
  @Local tab: string = 'shelf';
  @Local ready: boolean = false;
  @Local toast: string = '';
  @Local tts: TtsController = TtsController.getInstance();
  @Local ttsOpen: boolean = false;

  private toastTimer: number = -1;

  aboutToAppear(): void {
    const ctx = this.store.getContext();
    if (ctx) TtsController.getInstance().init(ctx, this.store);
    this.boot();
  }

  @Monitor('tts.active')
  onTtsActive(): void {
    if (!this.tts.active) this.ttsOpen = false;
  }

  aboutToDisappear(): void {
    if (this.toastTimer >= 0) clearTimeout(this.toastTimer);
  }

  private async boot(): Promise<void> {
    for (let i = 0; i < 60; i++) {
      if (this.store.initialized) break;
      await new Promise<void>((resolve: () => void): void => {
        setTimeout(resolve, 100);
      });
    }
    this.ready = true;
    FeedStore.getInstance().init(this.store).catch((): void => {});
    this.consumeOpen();
  }

  @Monitor('store.openRequest')
  onOpenRequest(): void {
    this.consumeOpen();
  }

  @Monitor('store.importMessage')
  onImportMessage(): void {
    if (this.store.importMessage) {
      this.say(this.store.importMessage);
    }
  }

  private consumeOpen(): void {
    if (!this.ready) return;
    const id = this.store.openRequest;
    if (!id) return;
    this.store.clearOpenRequest();
    this.openBook(id, -1, -1);
  }

  private openBook(bookId: string, chapter: number, start: number): void {
    // 订阅文章的划线笔记用 feed:<itemId> 作为书 id：从笔记页点回来要回到文章阅读页
    if (bookId.indexOf('feed:') === 0) {
      this.openArticle(bookId.substring(5));
      return;
    }
    const params: ReaderLaunchParams = { bookId: bookId, chapter: chapter, start: start };
    this.getUIContext().getRouter().pushUrl({ url: 'pages/ReaderPage', params: params }).catch((): void => {
      this.say('无法打开阅读页');
    });
  }

  private openArticle(id: string): void {
    const params: ReaderLaunchParams = { bookId: '', chapter: 0, start: 0, articleId: id };
    this.getUIContext().getRouter().pushUrl({ url: 'pages/ReaderPage', params: params }).catch((): void => {
      this.say('无法打开文章');
    });
  }

  private openPro(): void {
    this.getUIContext().getRouter().pushUrl({ url: 'pages/ProPage' }).catch((): void => {
      this.say('无法打开购买页');
    });
  }

  private say(msg: string): void {
    this.toast = msg;
    if (this.toastTimer >= 0) clearTimeout(this.toastTimer);
    this.toastTimer = setTimeout((): void => {
      this.toast = '';
    }, 2200);
  }

  onBackPress(): boolean {
    if (this.tab !== 'shelf') {
      this.tab = 'shelf';
      return true;
    }
    return false;
  }

  // ------------------------------------------------------------------ 壳

  private wide(): boolean {
    return this.store.currentBreakpoint === 'lg' || this.store.currentBreakpoint === 'xl';
  }

  private appTheme(): ReaderTheme {
    const dark = ThemeManager.isEffectiveDark();
    return {
      id: 'app', name: 'App',
      paper: dark ? Colors.night : Colors.paper,
      ink: dark ? Colors.inkOnNight : Colors.ink,
      sub: dark ? Colors.slate300 : Colors.slate500,
      bar: dark ? Colors.nightCard : Colors.white,
      line: dark ? Colors.nightLineSoft : Colors.lineSoft,
      dark: dark
    };
  }

  /** 宽屏时内容不超过 contentMax，剩余空间左右均分，避免书架贴着侧栏、右侧一大片空白。 */
  private contentPad(): number {
    const sidebar = this.store.currentBreakpoint === 'xl'
      ? Layout.SIDEBAR_XL : Math.max(Layout.SIDEBAR_LG, Layout.sidebarWidth(this.store.currentBreakpoint, false));
    const available = this.store.windowWidthVp - sidebar;
    return Math.max(0, Math.floor((available - Layout.contentMax(this.store.currentBreakpoint)) / 2));
  }

  @Builder
  navItem(id: string, icon: Resource, label: string) {
    Row({ space: 10 }) {
      SymbolGlyph(icon)
        .fontSize(21)
        .fontColor([this.tab === id ? $r('app.color.accent_blue') : $r('app.color.text_muted')])
      Text(label)
        .fontSize(14)
        .fontWeight(this.tab === id ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.tab === id ? $r('app.color.text_primary') : $r('app.color.text_secondary'))
    }
    .width('100%')
    .height(44)
    .padding({ left: 14 })
    .borderRadius(10)
    .backgroundColor(this.tab === id ? $r('app.color.nav_active_bg') : Color.Transparent)
    .onClick((): void => {
      this.tab = id;
    })
  }

  @Builder
  sidebar() {
    Column() {
      Row({ space: 9 }) {
        Image($r('app.media.ic_brand_reader'))
          .width(30)
          .height(30)
          .borderRadius(8)
        Text('棱镜阅读器')
          .fontSize(16)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
      }
      .width('100%')
      .padding({ left: 14, top: 16, bottom: 22 })

      this.navItem('shelf', $r('sys.symbol.book_open_fill'), '书架')
      this.navItem('notes', $r('sys.symbol.square_and_pencil'), '笔记')
      this.navItem('settings', $r('sys.symbol.person_fill'), '我的')

      Blank()
    }
    .width(Layout.sidebarWidth(this.store.currentBreakpoint, false))
    .height('100%')
    .padding({ left: 10, right: 10 })
    .backgroundColor($r('app.color.bg_secondary'))
    .border({ width: { right: 0.6 }, color: $r('app.color.border_subtle') })
  }

  @Builder
  tabBar() {
    Row() {
      this.tabItem('shelf', $r('sys.symbol.book_open_fill'), '书架')
      this.tabItem('notes', $r('sys.symbol.square_and_pencil'), '笔记')
      this.tabItem('settings', $r('sys.symbol.person_fill'), '我的')
    }
    .width('100%')
    .height(56)
    .backgroundColor($r('app.color.bg_secondary'))
    .border({ width: { top: 0.6 }, color: $r('app.color.border_subtle') })
    // 背景铺到手势条下面；内容只用 56vp，不再叠加 navBarVp（会变成双层空白）
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }

  @Builder
  tabItem(id: string, icon: Resource, label: string) {
    Column({ space: 3 }) {
      SymbolGlyph(icon)
        .fontSize(21)
        .fontColor([this.tab === id ? $r('app.color.accent_blue') : $r('app.color.text_muted')])
      Text(label)
        .fontSize(12)
        .fontWeight(this.tab === id ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.tab === id ? $r('app.color.accent_blue') : $r('app.color.text_muted'))
    }
    .layoutWeight(1)
    .height(56)
    .justifyContent(FlexAlign.Center)
    .onClick((): void => {
      this.tab = id;
    })
    .accessibilityText(label)
  }

  @Builder
  currentPage() {
    if (this.tab === 'shelf') {
      ShelfPage({
        onOpenBook: (id: string): void => this.openBook(id, -1, -1),
        onOpenArticle: (id: string): void => this.openArticle(id),
        onToast: (msg: string): void => this.say(msg)
      })
    } else if (this.tab === 'notes') {
      NotesPage({
        onOpenAt: (bookId: string, chapter: number, start: number): void => this.openBook(bookId, chapter, start),
        onOpenPro: (): void => this.openPro(),
        onGoShelf: (): void => {
          this.tab = 'shelf';
        },
        onToast: (msg: string): void => this.say(msg)
      })
    } else {
      SettingsPage({
        onToast: (msg: string): void => this.say(msg),
        onOpenPro: (): void => this.openPro()
      })
    }
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      if (this.ready) {
        if (this.wide()) {
          Row() {
            this.sidebar()
            Column() {
              Column() {
                this.currentPage()
              }
              .layoutWeight(1)
              .width('100%')
              if (this.tts.active) {
                TtsMiniBar({
                  tts: this.tts, theme: this.appTheme(),
                  onOpen: (): void => {
                    this.ttsOpen = true;
                  },
                  onClose: (): void => this.tts.stop()
                })
              }
            }
            .layoutWeight(1)
            .height('100%')
            .padding({ left: this.contentPad(), right: this.contentPad() })
          }
          .width('100%')
          .height('100%')
        } else {
          Column() {
            Column() {
              this.currentPage()
            }
            .layoutWeight(1)
            .width('100%')
            if (this.tts.active) {
              TtsMiniBar({
                tts: this.tts, theme: this.appTheme(),
                onOpen: (): void => {
                  this.ttsOpen = true;
                },
                onClose: (): void => this.tts.stop()
              })
            }
            this.tabBar()
          }
          .width('100%')
          .height('100%')
        }
      } else {
        Column({ space: 14 }) {
          Image($r('app.media.ic_brand_reader'))
            .width(56)
            .height(56)
            .borderRadius(14)
          LoadingProgress().width(24).height(24).color($r('app.color.text_muted'))
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      }

      if (this.ttsOpen && this.tts.active) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(Colors.scrim40)
          .zIndex(30)
          .onClick((): void => {
            this.ttsOpen = false;
          })
        Column() {
          TtsPanel({
            tts: this.tts, theme: this.appTheme(),
            onClose: (): void => {
              this.ttsOpen = false;
            }
          })
        }
        .width('100%')
        .height(560)
        .position({ x: 0, y: this.store.windowHeightVp - 560 })
        .backgroundColor(this.appTheme().bar)
        .borderRadius({ topLeft: 18, topRight: 18 })
        .clip(true)
        .zIndex(31)
      }

      if (this.toast) {
        Text(this.toast)
          .fontSize(13)
          .fontColor(Color.White)
          .backgroundColor(Colors.glassInk)
          .padding({ left: 16, right: 16, top: 9, bottom: 9 })
          .borderRadius(10)
          .margin({ bottom: 96 })
          .maxLines(2)
          .textAlign(TextAlign.Center)
          .constraintSize({ maxWidth: '86%' })
          .zIndex(40)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg_primary'))
  }
}
