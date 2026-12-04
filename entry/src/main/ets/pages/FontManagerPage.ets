import { Colors } from '../common/Colors';
import { common } from '@kit.AbilityKit';
import { promptAction } from '@kit.ArkUI';
import { CustomFont } from '../book/Model';
import { NavHeaderBar } from '../components/NavHeaderBar';
import { AppStore } from '../services/AppStore';
import { FontManager, FontOption } from '../services/FontManager';

/** 字体管理：内置字体直接切换；本机 TTF / OTF 导入是 Pro 权益，文件复制进沙盒后随备份恢复。 */
@Entry
@ComponentV2
struct FontManagerPage {
  @Local store: AppStore = AppStore.getInstance();
  @Local builtin: FontOption[] = [];
  @Local importing: boolean = false;

  aboutToAppear(): void {
    FontManager.builtinOptions().then((list: FontOption[]): void => {
      this.builtin = list;
    }).catch((): void => {
      this.builtin = [];
    });
  }

  private ctx(): common.UIAbilityContext | null {
    return this.store.getContext();
  }

  private allOptions(): FontOption[] {
    return this.builtin.concat(FontManager.customOptions(this.store.settings.customFonts));
  }

  private select(id: string): void {
    this.store.settings.fontFamily = id;
    this.store.settingsChanged();
    promptAction.showToast({ message: '字体已切换，回到阅读页生效', duration: 1800 });
  }

  private async import(): Promise<void> {
    if (!this.store.isPro || this.importing) return;
    const ctx = this.ctx();
    if (!ctx) return;
    this.importing = true;
    const font = await FontManager.importPicked(ctx);
    this.importing = false;
    if (!font) {
      promptAction.showToast({ message: '没有导入：请选择 .ttf 或 .otf 字体文件', duration: 2200 });
      return;
    }
    const next = this.store.settings.customFonts.slice();
    next.push(font);
    this.store.settings.customFonts = next;
    this.store.settings.fontFamily = `custom:${font.id}`;
    this.store.settingsChanged();
    promptAction.showToast({ message: `已导入「${font.displayName}」`, duration: 1800 });
  }

  private async remove(f: CustomFont): Promise<void> {
    const res = await promptAction.showDialog({
      title: `删除字体「${f.displayName}」？`,
      message: '字体文件会从本机删除；已经用该字体排版的页面会回到系统默认。',
      buttons: [{ text: '删除', color: Colors.danger }, { text: '取消', color: Colors.slate400 }]
    });
    if (res.index !== 0) return;
    FontManager.deleteCustom(f);
    const next = this.store.settings.customFonts.filter((x: CustomFont): boolean => x.id !== f.id);
    this.store.settings.customFonts = next;
    if (this.store.settings.fontFamily === `custom:${f.id}`) {
      this.store.settings.fontFamily = '';
    }
    this.store.settingsChanged();
  }

  @Builder
  row(opt: FontOption, font: CustomFont | null) {
    Row({ space: 12 }) {
      Column()
        .width(3)
        .height(22)
        .borderRadius(2)
        .backgroundColor(this.store.settings.fontFamily === opt.id ? $r('app.color.accent_blue') : Color.Transparent)
      Column({ space: 2 }) {
        Text(opt.name)
          .fontSize(15)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(font ? '本机导入 · TTF / OTF' : (opt.id ? '系统内置' : '随系统变化'))
          .fontSize(12)
          .fontColor($r('app.color.text_muted'))
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      if (this.store.settings.fontFamily === opt.id) {
        SymbolGlyph($r('sys.symbol.checkmark'))
          .fontSize(18)
          .fontColor([$r('app.color.accent_blue')])
      }
      if (font) {
        SymbolGlyph($r('sys.symbol.trash'))
          .fontSize(17)
          .fontColor([$r('app.color.text_muted')])
          .padding(8)
          .onClick((): void => {
            this.remove(font);
          })
          .accessibilityText('删除字体')
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 56 })
    .padding({ left: 16, right: 16, top: 8, bottom: 8 })
    .onClick((): void => this.select(opt.id))
  }

  @Builder
  content() {
    Scroll() {
      Column() {
        Row() {
          Text('当前字体')
            .fontSize(12)
            .fontColor($r('app.color.text_muted'))
          Blank()
          Text(this.currentName())
            .fontSize(12)
            .fontColor($r('app.color.text_primary'))
        }
        .width('100%')
        .padding({ left: 4, right: 4, top: 14, bottom: 8 })

        Column() {
          ForEach(this.allOptions(), (opt: FontOption, i: number) => {
            this.row(opt, FontManager.customById(this.store.settings.customFonts, opt.id))
            if (i < this.allOptions().length - 1) {
              Divider().strokeWidth(0.6).color($r('app.color.divider')).margin({ left: 16 })
            }
          }, (opt: FontOption): string => opt.id)
        }
        .width('100%')
        .borderRadius(12)
        .backgroundColor($r('app.color.bg_secondary'))
        .border({ width: 0.8, color: $r('app.color.border_subtle') })
        .clip(true)

        if (this.store.isPro) {
          Row({ space: 8 }) {
            if (this.importing) {
              LoadingProgress().width(18).height(18).color($r('app.color.text_muted'))
            } else {
              SymbolGlyph($r('sys.symbol.plus'))
                .fontSize(17)
                .fontColor([$r('app.color.accent_blue')])
            }
            Text(this.importing ? '正在读取…' : '导入字体文件')
              .fontSize(14)
              .fontColor($r('app.color.accent_blue'))
          }
          .width('100%')
          .height(48)
          .justifyContent(FlexAlign.Center)
          .borderRadius(12)
          .border({ width: 0.8, color: $r('app.color.nav_active_border') })
          .margin({ top: 14 })
          .onClick((): void => {
            this.import();
          })
        }

        Text('字体只存本机，换机需重新导入。')
          .fontSize(12)
          .lineHeight(17)
          .fontColor($r('app.color.text_muted'))
          .width('100%')
          .padding({ left: 4, right: 4, top: 14, bottom: 30 })
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .width('100%')
    .height('100%')
    .constraintSize({ maxWidth: 680 })
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .align(Alignment.TopStart)
  }

  private currentName(): string {
    const id = this.store.settings.fontFamily;
    if (!id) return '系统默认';
    for (let i = 0; i < this.allOptions().length; i++) {
      if (this.allOptions()[i].id === id) return this.allOptions()[i].name;
    }
    return '系统默认';
  }

  build() {
    Column() {
      NavHeaderBar({
        title: '字体', subtitle: '阅读字体',
        onBack: (): void => {
          this.getUIContext().getRouter().back();
        }
      })
      Row() {
        this.content()
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg_primary'))
  }
}
