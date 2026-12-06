import { Colors } from '../common/Colors';
import { common } from '@kit.AbilityKit';
import { TocEntry } from '../book/Blocks';
import { VariantMode } from '../book/Variant';
import { AnnotationRecord, PageMode } from '../book/Model';
import { ReaderSettings, ReaderTheme } from '../common/Types';
import { ThemeManager } from '../common/ThemeManager';
import { AppStore } from '../services/AppStore';
import { VariantService } from '../services/VariantService';
import { FontOption } from '../services/FontManager';
import { ReaderSession } from './ReaderSession';
import { ReaderThemes } from './ReaderThemes';

/**
 * 阅读页的底部面板：目录 / 进度 / 排版 / 主题 / 搜索 / 书签与划线。
 * 全部使用阅读主题色板（纸色、墨色），与正文一致；不依赖 App 深浅色。
 */

/** 面板标题栏（含关闭）。 */
@ComponentV2
export struct SheetHeader {
  @Param @Require theme: ReaderTheme;
  @Param title: string = '';
  @Param inset: number = 20;
  @Param onClose: () => void = () => {};

  build() {
    Row() {
      Text(this.title)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor(this.theme.ink)
      Blank()
      Text('完成')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(ReaderThemes.accent(this.theme))
        .padding({ left: 12, top: 8, bottom: 8 })
        .onClick(() => this.onClose())
    }
    .width('100%')
    .padding({ left: this.inset, right: Math.max(4, this.inset - 8), top: 16, bottom: 8 })
  }
}

@ComponentV2
export struct SheetLabel {
  @Param @Require theme: ReaderTheme;
  @Param text: string = '';
  @Param value: string = '';

  build() {
    Row() {
      Text(this.text)
        .fontSize(13)
        .fontColor(this.theme.sub)
      Blank()
      if (this.value) {
        Text(this.value)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.theme.ink)
          .fontFeature('"tnum" on')
      }
    }
    .width('100%')
    .padding({ top: 8, bottom: 2 })
  }
}

@ComponentV2
export struct Chip {
  @Param @Require theme: ReaderTheme;
  @Param label: string = '';
  @Param selected: boolean = false;
  @Param onTap: () => void = () => {};

  build() {
    Text(this.label)
      .fontSize(13)
      .fontWeight(this.selected ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.selected ? this.theme.paper : this.theme.ink)
      .textAlign(TextAlign.Center)
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .borderRadius(9)
      .constraintSize({ minWidth: 52 })
      .backgroundColor(this.selected ? ReaderThemes.accent(this.theme) : this.theme.paper)
      .border({ width: this.selected ? 0 : 0.8, color: this.theme.line })
      .onClick(() => this.onTap())
  }
}

@ComponentV2
export struct ThemeSlider {
  @Param @Require theme: ReaderTheme;
  @Param value: number = 0;
  @Param min: number = 0;
  @Param max: number = 1;
  @Param step: number = 0.01;
  @Param onChange: (v: number) => void = () => {};

  build() {
    Slider({ value: this.value, min: this.min, max: this.max, step: this.step, style: SliderStyle.OutSet })
      .selectedColor(ReaderThemes.accent(this.theme))
      .trackColor(this.theme.line)
      .blockColor(this.theme.dark ? Colors.slate200 : Colors.white)
      .trackThickness(3)
      .width('100%')
      .onChange((v: number): void => this.onChange(v))
  }
}

// ------------------------------------------------------------------ 目录

@ComponentV2
export struct TocSheet {
  @Param @Require session: ReaderSession;
  @Param @Require theme: ReaderTheme;
  @Param onBeforeJump: () => void = () => {};
  @Param onClose: () => void = () => {};

  build() {
    Column() {
      SheetHeader({ theme: this.theme, title: '目录', onClose: () => this.onClose() })
      List() {
        ForEach(this.session.toc(), (e: TocEntry, i: number) => {
          ListItem() {
            Row() {
              Column()
                .width(3)
                .height(16)
                .borderRadius(2)
                .backgroundColor(e.chapter === this.session.chapterIndex ? ReaderThemes.accent(this.theme) : Color.Transparent)
              Text(e.title)
                .fontSize(e.level === 0 ? 15 : 13)
                .fontWeight(e.chapter === this.session.chapterIndex ? FontWeight.Medium : FontWeight.Normal)
                .fontColor(e.chapter === -1 ? this.theme.sub : (e.chapter === this.session.chapterIndex ? ReaderThemes.accent(this.theme) : this.theme.ink))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
                .margin({ left: 8 })
            }
            .width('100%')
            .padding({ left: 12 + e.level * 16, right: 20, top: 11, bottom: 11 })
            .onClick(() => {
              if (e.chapter < 0) return;
              this.onBeforeJump();
              this.session.goToAnchor(e.chapter, e.fragment);
              this.onClose();
            })
          }
        }, (e: TocEntry, i: number): string => `${i}_${e.chapter}_${e.title}`)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .divider({ strokeWidth: 0.6, color: this.theme.line, startMargin: 12 + 0, endMargin: 20 })
    }
    .width('100%')
    .height('100%')
  }
}

// ------------------------------------------------------------------ 进度

@ComponentV2
export struct ProgressSheet {
  @Param @Require session: ReaderSession;
  @Param @Require theme: ReaderTheme;
  @Param etaLabel: string = '';
  @Param autoReading: boolean = false;
  @Param autoReadSec: number = 8;
  @Param onBeforeJump: () => void = () => {};
  @Param onToggleAutoRead: () => void = () => {};
  @Param onAutoReadSec: (sec: number) => void = () => {};
  @Param onClose: () => void = () => {};

  build() {
    Column({ space: 4 }) {
      SheetHeader({ theme: this.theme, title: '进度', inset: 0, onClose: () => this.onClose() })
      Text(this.session.chapterTitle)
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.theme.ink)
        .width('100%')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .padding({ top: 10 })
      if (this.etaLabel) {
        Text(this.etaLabel)
          .fontSize(12)
          .fontColor(this.theme.sub)
          .width('100%')
          .padding({ top: 2, bottom: 2 })
      }
      SheetLabel({ theme: this.theme, text: '本章', value: `${this.session.pageIndex + 1} / ${this.session.pageCount} 页` })
      ThemeSlider({
        theme: this.theme, value: this.session.pageIndex, min: 0, max: Math.max(1, this.session.pageCount - 1), step: 1,
        onChange: (v: number): void => {
          this.session.setPage(Math.round(v));
        }
      })
      SheetLabel({ theme: this.theme, text: '全书', value: `${Math.round(this.session.progress * 100)}%` })
      ThemeSlider({
        theme: this.theme, value: this.session.progress, min: 0, max: 1, step: 0.001,
        onChange: (v: number): void => {
          this.pending = v;
        }
      })
      Row({ space: 12 }) {
        Button('上一章')
          .layoutWeight(1)
          .height(38)
          .fontSize(14)
          .fontColor(this.theme.ink)
          .backgroundColor(this.theme.paper)
          .borderRadius(10)
          .onClick(() => {
            this.onBeforeJump();
            this.session.goTo(Math.max(0, this.session.chapterIndex - 1), 0);
          })
        Button('下一章')
          .layoutWeight(1)
          .height(38)
          .fontSize(14)
          .fontColor(this.theme.ink)
          .backgroundColor(this.theme.paper)
          .borderRadius(10)
          .onClick(() => {
            this.onBeforeJump();
            this.session.goTo(this.session.chapterIndex + 1, 0);
          })
      }
      .width('100%')
      .padding({ top: 10 })

      Row({ space: 10 }) {
        Text('自动阅读')
          .fontSize(13)
          .fontColor(this.theme.sub)
        if (this.autoReading) {
          Text(`${this.autoReadSec} 秒`)
            .fontSize(12)
            .fontColor(this.theme.ink)
            .fontFeature('"tnum" on')
        }
        Blank()
        if (this.autoReading) {
          Text('－')
            .fontSize(15)
            .fontColor(this.theme.ink)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .backgroundColor(this.theme.paper)
            .borderRadius(6)
            .onClick((): void => this.onAutoReadSec(Math.max(3, this.autoReadSec - 2)))
          Text('＋')
            .fontSize(15)
            .fontColor(this.theme.ink)
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .backgroundColor(this.theme.paper)
            .borderRadius(6)
            .onClick((): void => this.onAutoReadSec(Math.min(30, this.autoReadSec + 2)))
        }
        Chip({
          theme: this.theme,
          label: this.autoReading ? '停止' : '开启',
          selected: this.autoReading,
          onTap: (): void => {
            this.onToggleAutoRead();
            if (!this.autoReading) this.onClose();
          }
        })
      }
      .width('100%')
      .padding({ top: 12, bottom: 20 })
    }
    .width('100%')
    .padding({ left: 20, right: 20 })
    .backgroundColor(this.theme.bar)
    .onDisAppear((): void => this.flushPending())
  }

  @Local pending: number = -1;

  private flushPending(): void {
    if (this.pending >= 0) {
      this.onBeforeJump();
      this.session.goToProgress(this.pending);
      this.pending = -1;
    }
  }
}

// ------------------------------------------------------------------ 排版

@ComponentV2
export struct TypographySheet {
  @Param @Require session: ReaderSession;
  @Param @Require theme: ReaderTheme;
  @Param @Require settings: ReaderSettings;
  @Param fontOptions: FontOption[] = [];
  @Param onRequestPro: (feature: string) => void = () => {};
  @Param onImportFont: () => void = () => {};
  @Param onClose: () => void = () => {};

  private apply(): void {
    this.session.applyTypography({
      fontPx: this.settings.fontSizeVp * this.density(),
      lineScale: this.settings.lineHeight,
      paraGapPx: this.settings.paragraphSpacingVp * this.density(),
      indent: this.settings.indent,
      justify: this.settings.align === 'justify',
      fontFamily: '',
      ink: this.theme.ink,
      sub: this.theme.sub,
      accent: ReaderThemes.accent(this.theme)
    }, this.settings.fontFamily, this.settings.customFonts);
    VariantService.init(this.getUIContext().getHostContext() as common.UIAbilityContext);
    this.session.setVariant(VariantService.dictFor(this.settings.variant));
    this.session.refresh();
    this.store.settingsChanged();
  }

  @Local store: AppStore = AppStore.getInstance();

  private variantOptions(): VariantOption[] {
    return [
      { id: 'off', label: '原文' },
      { id: 't2s', label: '转简体' },
      { id: 's2t', label: '转繁体' }
    ];
  }

  private density(): number {
    return this.getUIContext().vp2px(1);
  }

  build() {
    Scroll() {
      Column({ space: 2 }) {
        SheetHeader({ theme: this.theme, title: '排版', inset: 0, onClose: () => this.onClose() })
        SheetLabel({ theme: this.theme, text: '字号', value: `${this.settings.fontSizeVp}` })
        Row({ space: 14 }) {
          Text('A')
            .fontSize(13)
            .fontColor(this.theme.ink)
            .width(20)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.settings.fontSizeVp = ReaderSettings.clampFontSize(this.settings.fontSizeVp - 1);
              this.apply();
            })
          Column() {
            ThemeSlider({
              theme: this.theme, value: this.settings.fontSizeVp, min: 14, max: 32, step: 1,
              onChange: (v: number): void => {
                this.settings.fontSizeVp = ReaderSettings.clampFontSize(v);
                this.apply();
              }
            })
          }
          .layoutWeight(1)
          Text('A')
            .fontSize(22)
            .fontColor(this.theme.ink)
            .width(26)
            .textAlign(TextAlign.Center)
            .onClick(() => {
              this.settings.fontSizeVp = ReaderSettings.clampFontSize(this.settings.fontSizeVp + 1);
              this.apply();
            })
        }
        .width('100%')
        .padding({ top: 10, bottom: 4 })

        SheetLabel({ theme: this.theme, text: '行距', value: `${this.settings.lineHeight.toFixed(2)}` })
        ThemeSlider({
          theme: this.theme, value: this.settings.lineHeight, min: 1.3, max: 2.2, step: 0.05,
          onChange: (v: number): void => {
            this.settings.lineHeight = ReaderSettings.clampLineHeight(v);
            this.apply();
          }
        })
        SheetLabel({ theme: this.theme, text: '段间距', value: `${this.settings.paragraphSpacingVp}` })
        ThemeSlider({
          theme: this.theme, value: this.settings.paragraphSpacingVp, min: 0, max: 24, step: 1,
          onChange: (v: number): void => {
            this.settings.paragraphSpacingVp = Math.round(v);
            this.apply();
          }
        })
        SheetLabel({ theme: this.theme, text: '页边距', value: `${this.settings.marginHVp}` })
        ThemeSlider({
          theme: this.theme, value: this.settings.marginHVp, min: 8, max: 48, step: 1,
          onChange: (v: number): void => {
            this.settings.marginHVp = Math.round(v);
            this.apply();
          }
        })

        SheetLabel({ theme: this.theme, text: '对齐' })
        Row({ space: 8 }) {
          Chip({ theme: this.theme, label: '两端对齐', selected: this.settings.align === 'justify', onTap: (): void => {
            this.settings.align = 'justify';
            this.apply();
          } })
          Chip({ theme: this.theme, label: '左对齐', selected: this.settings.align === 'left', onTap: (): void => {
            this.settings.align = 'left';
            this.apply();
          } })
          Blank()
          Text('段首缩进')
            .fontSize(13)
            .fontColor(this.theme.sub)
          Toggle({ type: ToggleType.Switch, isOn: this.settings.indent })
            .selectedColor(ReaderThemes.accent(this.theme))
            .onChange((on: boolean): void => {
              this.settings.indent = on;
              this.apply();
            })
        }
        .width('100%')
        .padding({ top: 8 })

        SheetLabel({ theme: this.theme, text: '翻页' })
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.pageModes(), (m: PageModeOption) => {
            Column() {
              Chip({ theme: this.theme, label: m.label, selected: this.settings.pageMode === m.id, onTap: (): void => {
                this.settings.pageMode = m.id as PageMode;
                this.apply();
              } })
            }
            .margin({ right: 8, bottom: 8 })
          }, (m: PageModeOption): string => m.id)
        }
        .width('100%')
        .padding({ top: 8 })

        SheetLabel({ theme: this.theme, text: '繁简' })
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(this.variantOptions(), (m: VariantOption) => {
            Column() {
              Chip({ theme: this.theme, label: m.label, selected: this.settings.variant === m.id, onTap: (): void => {
                this.settings.variant = m.id;
                this.apply();
              } })
            }
            .margin({ right: 8, bottom: 8 })
          }, (m: VariantOption): string => m.id)
        }
        .width('100%')
        .padding({ top: 8 })

        SheetLabel({ theme: this.theme, text: '字体', value: this.fontName() })
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.fontOptions, (f: FontOption) => {
              Chip({ theme: this.theme, label: f.name, selected: this.settings.fontFamily === f.id, onTap: (): void => {
                if (f.pro && !this.store.isPro) {
                  this.onRequestPro('导入自定义字体');
                  return;
                }
                this.settings.fontFamily = f.id;
                this.apply();
              } })
            }, (f: FontOption): string => f.id)
            Chip({ theme: this.theme, label: this.store.isPro ? '＋ 导入字体' : '＋ 导入字体 PRO', selected: false, onTap: (): void => {
              if (!this.store.isPro) {
                this.onRequestPro('导入自定义字体');
                return;
              }
              this.onImportFont();
            } })
          }
          .padding({ top: 8, bottom: 8 })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .align(Alignment.TopStart)
        .width('100%')
        Blank().height(28)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 20, right: 20, bottom: 18 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .align(Alignment.TopStart)
    .backgroundColor(this.theme.bar)
  }

  private pageModes(): PageModeOption[] {
    const list: PageModeOption[] = [
      { id: 'cover', label: '覆盖' },
      { id: 'slide', label: '平移' },
      { id: 'curl', label: '翻转' },
      { id: 'scroll', label: '上下滚动' }
    ];
    return list;
  }

  private fontName(): string {
    for (let i = 0; i < this.fontOptions.length; i++) {
      if (this.fontOptions[i].id === this.settings.fontFamily) return this.fontOptions[i].name;
    }
    return '系统默认';
  }
}

interface PageModeOption {
  id: string;
  label: string;
}

interface VariantOption {
  id: VariantMode;
  label: string;
}

// ------------------------------------------------------------------ 主题

@ComponentV2
export struct ThemeSheet {
  @Param @Require session: ReaderSession;
  @Param @Require theme: ReaderTheme;
  @Param @Require settings: ReaderSettings;
  @Param screenBrightness: number = -1;
  @Param onBrightness: (v: number) => void = () => {};
  @Param onThemeChanged: () => void = () => {};
  @Param onClose: () => void = () => {};

  private pick(id: string): void {
    this.settings.readerTheme = id;
    this.settings.followSystemTheme = false;
    this.store.settingsChanged();
    this.onThemeChanged();
  }

  @Local store: AppStore = AppStore.getInstance();

  build() {
    Column({ space: 4 }) {
      SheetHeader({ theme: this.theme, title: '护眼主题', inset: 0, onClose: () => this.onClose() })
      Row({ space: 10 }) {
        ForEach(ReaderThemes.ALL, (t: ReaderTheme) => {
          Column({ space: 6 }) {
            Column()
              .width(62)
              .height(40)
              .borderRadius(8)
              .backgroundColor(t.paper)
              .border({
                width: this.settings.readerTheme === t.id && !this.settings.followSystemTheme ? 2 : 0.8,
                color: this.settings.readerTheme === t.id && !this.settings.followSystemTheme ? ReaderThemes.accent(this.theme) : this.theme.line
              })
            Text(t.name)
              .fontSize(12)
              .fontColor(this.theme.sub)
          }
          .onClick(() => this.pick(t.id))
        }, (t: ReaderTheme): string => t.id)
      }
      .width('100%')
      .padding({ top: 10 })
      Row() {
        Text('跟随系统深浅色')
          .fontSize(13)
          .fontColor(this.theme.sub)
        Blank()
        Toggle({ type: ToggleType.Switch, isOn: this.settings.followSystemTheme })
          .selectedColor(ReaderThemes.accent(this.theme))
          .onChange((on: boolean): void => {
            this.settings.followSystemTheme = on;
            this.store.settingsChanged();
            this.onThemeChanged();
          })
      }
      .width('100%')
      .padding({ top: 10 })
      SheetLabel({ theme: this.theme, text: '屏幕亮度', value: this.screenBrightness < 0 ? '跟随系统' : `${Math.round(this.screenBrightness * 100)}%` })
      Row({ space: 12 }) {
        SymbolGlyph($r('sys.symbol.sun_min'))
          .fontSize(16)
          .fontColor([this.theme.sub])
        Column() {
          ThemeSlider({
            theme: this.theme, value: this.screenBrightness < 0 ? 0.5 : this.screenBrightness, min: 0.08, max: 1, step: 0.01,
            onChange: (v: number): void => this.onBrightness(v)
          })
        }
        .layoutWeight(1)
        SymbolGlyph($r('sys.symbol.sun_max'))
          .fontSize(20)
          .fontColor([this.theme.sub])
      }
      .width('100%')
      .padding({ top: 10, bottom: 28 })
    }
    .width('100%')
    .padding({ left: 20, right: 20, bottom: 8 })
    .backgroundColor(this.theme.bar)
  }
}

// ------------------------------------------------------------------ 搜索

@ComponentV2
export struct SearchSheet {
  @Param @Require session: ReaderSession;
  @Param @Require theme: ReaderTheme;
  @Param initial: string = '';
  @Param onBeforeJump: () => void = () => {};
  @Param onClose: () => void = () => {};
  @Local query: string = '';
  @Local submitted: boolean = false;

  aboutToAppear(): void {
    this.query = this.initial;
    if (this.query) {
      this.run();
    }
  }

  private run(): void {
    const q = this.query.trim();
    if (!q) return;
    this.submitted = true;
    this.session.search(q);
  }

  build() {
    Column() {
      SheetHeader({ theme: this.theme, title: '全文搜索', onClose: () => this.onClose() })
      Row({ space: 8 }) {
        TextInput({ text: this.query, placeholder: '搜索书里的词或句子' })
          .fontSize(15)
          .height(40)
          .layoutWeight(1)
          .backgroundColor(this.theme.paper)
          .fontColor(this.theme.ink)
          .placeholderColor(this.theme.sub)
          .caretColor(ReaderThemes.accent(this.theme))
          .onChange((v: string): void => {
            this.query = v;
          })
          .onSubmit((): void => this.run())
        Button('搜索')
          .height(40)
          .fontSize(14)
          .fontColor(this.theme.paper)
          .backgroundColor(ReaderThemes.accent(this.theme))
          .borderRadius(10)
          .onClick(() => this.run())
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 6, bottom: 8 })
      if (this.session.searching) {
        Row({ space: 8 }) {
          LoadingProgress().width(18).height(18).color(this.theme.sub)
          Text(`正在搜索… 已找到 ${this.session.searchHits.length} 处`)
            .fontSize(12)
            .fontColor(this.theme.sub)
        }
        .width('100%')
        .padding({ left: 16, bottom: 6 })
      } else if (this.submitted && this.session.searchDone && this.session.searchHits.length === 0) {
        Text('没有找到')
          .fontSize(13)
          .fontColor(this.theme.sub)
          .width('100%')
          .padding(16)
      }
      List() {
        ForEach(this.session.searchHits, (h: SearchHitLike, i: number) => {
          ListItem() {
            Column({ space: 4 }) {
              Text(this.session.sectionTitle(h.chapter))
                .fontSize(11)
                .fontColor(this.theme.sub)
              Text() {
                Span(h.before)
                Span(h.match)
                  .fontColor(ReaderThemes.accent(this.theme))
                  .fontWeight(FontWeight.Medium)
                Span(h.after)
              }
              .fontSize(14)
              .lineHeight(20)
              .fontColor(this.theme.ink)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ left: 16, right: 16, top: 10, bottom: 10 })
            .onClick(() => {
              this.onBeforeJump();
              this.session.goTo(h.chapter, h.start);
              this.onClose();
            })
          }
        }, (h: SearchHitLike, i: number): string => `${i}_${h.chapter}_${h.start}`)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .divider({ strokeWidth: 0.6, color: this.theme.line, startMargin: 16, endMargin: 16 })
    }
    .width('100%')
    .height('100%')
  }
}

interface SearchHitLike {
  chapter: number;
  start: number;
  before: string;
  match: string;
  after: string;
}

// ------------------------------------------------------------------ 书签与划线

@ComponentV2
export struct MarksSheet {
  @Param @Require session: ReaderSession;
  @Param @Require theme: ReaderTheme;
  @Param bookId: string = '';
  @Param isPdf: boolean = false;
  @Param onBeforeJump: () => void = () => {};
  @Param onJumpPdf: (page: number) => void = () => {};
  @Param onClose: () => void = () => {};
  @Local store: AppStore = AppStore.getInstance();

  private list(): AnnotationRecord[] {
    return this.store.annotationsFor(this.bookId).slice().sort((a: AnnotationRecord, b: AnnotationRecord): number => {
      if (a.type === 'bookmark' && b.type !== 'bookmark') return -1;
      if (b.type === 'bookmark' && a.type !== 'bookmark') return 1;
      return a.chapter !== b.chapter ? a.chapter - b.chapter : a.start - b.start;
    });
  }

  build() {
    Column() {
      SheetHeader({ theme: this.theme, title: '书签与划线', onClose: () => this.onClose() })
      if (this.list().length === 0) {
        Column({ space: 8 }) {
          SymbolGlyph($r('sys.symbol.bookmark'))
            .fontSize(32)
            .fontColor([this.theme.sub])
          Text(this.isPdf ? '长按正文可高亮摘录，顶栏可加书签' : '长按正文可以划线，顶栏可以加书签')
            .fontSize(13)
            .fontColor(this.theme.sub)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        List() {
          ForEach(this.list(), (a: AnnotationRecord) => {
            ListItem() {
              Row({ space: 10 }) {
                Column()
                  .width(4)
                  .height(a.type === 'bookmark' ? 18 : 34)
                  .borderRadius(2)
                  .backgroundColor(a.type === 'bookmark' ? ReaderThemes.accent(this.theme) : ReaderThemes.markSwatch(a.color))
                Column({ space: 3 }) {
                  Text(this.isPdf ? `第 ${a.chapter + 1} 页` : this.session.sectionTitle(a.chapter))
                    .fontSize(11)
                    .fontColor(this.theme.sub)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  if (a.type !== 'bookmark') {
                    Text(a.quoteText)
                      .fontSize(14)
                      .lineHeight(20)
                      .fontColor(this.theme.ink)
                      .maxLines(3)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  } else if (a.quoteText) {
                    Text(a.quoteText)
                      .fontSize(13)
                      .lineHeight(18)
                      .fontColor(this.theme.ink)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  if (a.noteText) {
                    Text(`批注：${a.noteText}`)
                      .fontSize(13)
                      .lineHeight(18)
                      .fontColor(this.theme.sub)
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                SymbolGlyph($r('sys.symbol.trash'))
                  .fontSize(18)
                  .fontColor([this.theme.sub])
                  .padding(8)
                  .onClick(() => {
                    this.store.removeAnnotation(a.id).catch((): void => {});
                  })
                  .accessibilityText('删除')
              }
              .width('100%')
              .padding({ left: 16, right: 8, top: 12, bottom: 12 })
              .alignItems(VerticalAlign.Top)
              .onClick(() => {
                this.onBeforeJump();
                if (this.isPdf) {
                  this.onJumpPdf(a.chapter);
                } else {
                  this.session.goTo(a.chapter, a.start);
                }
                this.onClose();
              })
            }
          }, (a: AnnotationRecord): string => a.id)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .divider({ strokeWidth: 0.6, color: this.theme.line, startMargin: 30, endMargin: 16 })
      }
    }
    .width('100%')
    .height('100%')
  }
}

/** 阅读页实际使用的主题：跟随系统时，系统深色用夜间主题。 */
export function resolveReaderTheme(settings: ReaderSettings): ReaderTheme {
  if (settings.followSystemTheme) {
    if (ThemeManager.isEffectiveDark()) return ReaderThemes.byId(ReaderThemes.DARK);
    return ReaderThemes.byId(settings.readerTheme === ReaderThemes.DARK ? ReaderThemes.PAPER : settings.readerTheme);
  }
  return ReaderThemes.byId(settings.readerTheme);
}
