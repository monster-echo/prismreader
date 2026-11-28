import { LegalDocParams, ReaderLaunchParams } from '../common/Types';
import { Layout } from '../common/Layout';
import { PrivacyConsentDialog } from '../components/PrivacyConsentDialog';
import { AppStore } from '../services/AppStore';
import { ShelfPage } from '../shelf/ShelfPage';
import { NotesPage } from '../notes/NotesPage';
import { SettingsPage } from '../settings/SettingsPage';

/**
 * 应用壳：书架 / 笔记 / 我的。
 *
 * 手机与折叠屏用底部 Tab；平板横屏与 2in1（lg / xl）换成左侧栏，内容宽度收在 Layout.contentMax。
 * 首启先过隐私弹窗；系统文件管理器送进来的书在同意后再导入并直接打开。
 */
@Entry
@ComponentV2
struct Index {
  @Local store: AppStore = AppStore.getInstance();
  @Local tab: string = 'shelf';
  @Local ready: boolean = false;
  @Local showPrivacy: boolean = false;
  @Local toast: string = '';

  private toastTimer: number = -1;

  aboutToAppear(): void {
    this.boot();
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
    if (!this.store.settings.privacyAccepted) {
      this.showPrivacy = true;
    } else {
      this.consumeOpen();
    }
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
    if (!this.ready || this.showPrivacy) return;
    const id = this.store.openRequest;
    if (!id) return;
    this.store.clearOpenRequest();
    this.openBook(id, -1, -1);
  }

  private openBook(bookId: string, chapter: number, start: number): void {
    const params: ReaderLaunchParams = { bookId: bookId, chapter: chapter, start: start };
    this.getUIContext().getRouter().pushUrl({ url: 'pages/ReaderPage', params: params }).catch((): void => {
      this.say('无法打开阅读页');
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

  private onAccept(): void {
    this.store.acceptPrivacyPolicy().then((): void => {
      this.showPrivacy = false;
      this.say('书架已就绪');
      this.consumeOpen();
    }).catch((): void => {
      this.say('初始化失败，请重启应用');
    });
  }

  private onDecline(): void {
    const ctx = this.store.getContext();
    if (ctx) {
      ctx.terminateSelf().catch((): void => {});
    }
  }

  private openLegal(doc: string): void {
    const p: LegalDocParams = { docType: doc === 'agreement' ? 'agreement' : 'privacy' };
    this.getUIContext().getRouter().pushUrl({ url: 'pages/LegalPage', params: p }).catch((): void => {});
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
        Text('棱镜阅读')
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
    .height(56 + this.store.navBarVp)
    .padding({ bottom: this.store.navBarVp })
    .backgroundColor($r('app.color.bg_secondary'))
    .border({ width: { top: 0.6 }, color: $r('app.color.border_subtle') })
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
            Row() {
              this.currentPage()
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

      if (this.toast) {
        Text(this.toast)
          .fontSize(13)
          .fontColor(Color.White)
          .backgroundColor('#E61A1D24')
          .padding({ left: 16, right: 16, top: 9, bottom: 9 })
          .borderRadius(10)
          .margin({ bottom: 96 })
          .maxLines(2)
          .textAlign(TextAlign.Center)
          .constraintSize({ maxWidth: '86%' })
          .zIndex(40)
      }

      if (this.showPrivacy) {
        PrivacyConsentDialog({
          onAccept: (): void => this.onAccept(),
          onDecline: (): void => this.onDecline(),
          onOpenDoc: (doc: string): void => this.openLegal(doc)
        })
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg_primary'))
  }
}
