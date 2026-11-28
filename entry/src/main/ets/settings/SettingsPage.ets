import { pasteboard } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';
import { formatDate } from '../book/Model';
import { BackupBundle, previewBackup } from '../book/BackupFormat';
import { AppConstants } from '../common/Constants';
import { LegalDocParams } from '../common/Types';
import { AppStore } from '../services/AppStore';
import { SectionLabel, SettingsNavRow, SettingsSwitchRow } from '../components/AppWidgets';

/** 我的：Pro 状态、阅读偏好、数据自主、关于。所有配置都落本机，不出现账号。 */
@ComponentV2
export struct SettingsPage {
  @Param onToast: (msg: string) => void = (msg: string): void => {};
  @Param onOpenPro: () => void = (): void => {};

  @Local store: AppStore = AppStore.getInstance();
  @Local restoreOpen: boolean = false;
  @Local pending: BackupBundle | null = null;
  @Local previewLine: string = '';
  @Local versionTaps: number = 0;
  @Local tapTimer: number = -1;

  private push(url: string, params?: Object): void {
    if (params) {
      this.getUIContext().getRouter().pushUrl({ url: url, params: params }).catch((): void => {});
    } else {
      this.getUIContext().getRouter().pushUrl({ url: url }).catch((): void => {});
    }
  }

  private openLegal(doc: string): void {
    const p: LegalDocParams = { docType: doc === 'agreement' ? 'agreement' : 'privacy' };
    this.push('pages/LegalPage', p);
  }

  private async exportBackup(): Promise<void> {
    const res = await this.store.exportBackup();
    this.onToast(res.message);
  }

  private async pickBackup(): Promise<void> {
    this.onToast('正在读取备份…');
    const bundle = await this.store.pickBackup();
    if (!bundle) {
      this.onToast(this.store.importMessage || '没有选择备份文件');
      return;
    }
    const p = previewBackup(bundle);
    this.pending = bundle;
    this.previewLine = `${p.books} 本书 · ${p.annotations} 条笔记 · ${p.groups} 个分组，导出于 ${formatDate(p.exportedAt, true)}`;
    this.restoreOpen = true;
  }

  private async restore(overwrite: boolean): Promise<void> {
    const bundle = this.pending;
    if (!bundle) return;
    if (overwrite) {
      const res = await promptAction.showDialog({
        title: '用备份覆盖本地数据？',
        message: '书架上现有的分组、进度与笔记会被备份里的内容替换。书籍文件不会删除，之后重新导入即可按哈希接回。',
        buttons: [{ text: '覆盖', color: '#C81E1E' }, { text: '取消', color: '#6B7280' }]
      });
      if (res.index !== 0) return;
    }
    this.restoreOpen = false;
    const msg = await this.store.restoreBackup(bundle, overwrite);
    this.pending = null;
    this.onToast(msg);
  }

  private tapVersion(): void {
    this.versionTaps++;
    if (this.tapTimer >= 0) clearTimeout(this.tapTimer);
    this.tapTimer = setTimeout((): void => {
      this.versionTaps = 0;
    }, 1600);
    if (this.versionTaps >= 7) {
      this.versionTaps = 0;
      this.onToast('进入诊断');
      this.push('pages/DiagnosticsPage');
    } else if (this.versionTaps >= 4) {
      this.onToast(`再点 ${7 - this.versionTaps} 次进入诊断`);
    }
  }

  private copyEmail(): void {
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, AppConstants.SUPPORT_EMAIL);
      pasteboard.getSystemPasteboard().setData(data).then((): void => {
        this.onToast('邮箱已复制');
      }).catch((): void => {});
    } catch (_e) {
      this.onToast(AppConstants.SUPPORT_EMAIL);
    }
  }

  // ------------------------------------------------------------------ 视图

  @Builder
  proCard() {
    Row({ space: 12 }) {
      Column({ space: 4 }) {
        Row({ space: 6 }) {
          SymbolGlyph($r('sys.symbol.crown_fill'))
            .fontSize(17)
            .fontColor(['#FDE68A'])
          Text(this.store.isPro ? '棱镜阅读 Pro' : '解锁棱镜阅读 Pro')
            .fontSize(18)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
        }
        Text(this.store.isPro
          ? '已解锁全部功能'
          : '自定义字体 · PDF 切边 · 笔记导出 · 统计')
          .fontSize(12)
          .fontColor(Color.White)
          .maxLines(2)
        if (!this.store.isPro) {
          Text(`${AppConstants.PRO_PRICE_TEXT} 一次买断 · 三端通用`)
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(Color.White)
            .margin({ top: 2 })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Image($r('app.media.ic_chevron_right'))
        .width(16)
        .height(16)
        .fillColor(Color.White)
    }
    .width('100%')
    .padding(16)
    .borderRadius(16)
    .linearGradient({
      angle: 135,
      colors: this.store.isPro
        ? [['#7C4A08', 0.0], ['#9A6A12', 1.0]]
        : [['#182442', 0.0], ['#25428A', 1.0]]
    })
    .onClick((): void => this.onOpenPro())
  }

  @Builder
  appearance() {
    Column() {
      Row() {
        Text('外观')
          .fontSize(15)
          .fontColor($r('app.color.text_primary'))
        Blank()
        Row({ space: 4 }) {
          this.themeChip('system', '跟随')
          this.themeChip('light', '浅色')
          this.themeChip('dark', '深色')
        }
      }
      .width('100%')
      .height(52)
      .padding({ left: 16, right: 12 })

      SettingsSwitchRow({
        label: '平板 / 2in1 双页对开', desc: '横屏左右各一页',
        checked: this.store.settings.twoPage, onChanged: (on: boolean): void => {
          this.store.settings.twoPage = on;
          this.store.settingsChanged();
        }
      })
      SettingsSwitchRow({
        label: '音量键翻页', desc: '关闭后只调系统音量',
        checked: this.store.settings.volumeKeys,
        last: true, onChanged: (on: boolean): void => {
          this.store.settings.volumeKeys = on;
          this.store.settingsChanged();
        }
      })
    }
    .width('100%')
    .borderRadius(12)
    .backgroundColor($r('app.color.bg_secondary'))
    .border({ width: 0.8, color: $r('app.color.border_subtle') })
  }

  @Builder
  themeChip(mode: string, label: string) {
    Text(label)
      .fontSize(12)
      .fontColor(this.store.settings.themeMode === mode ? $r('app.color.text_primary') : $r('app.color.text_muted'))
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .borderRadius(8)
      .backgroundColor(this.store.settings.themeMode === mode ? $r('app.color.bg_primary') : Color.Transparent)
      .onClick((): void => {
        this.store.setThemeMode(mode === 'light' ? 'light' : mode === 'dark' ? 'dark' : 'system');
      })
  }

  build() {
    Scroll() {
      Column() {
        Text('我的')
          .fontSize(26)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        .width('100%')
        .padding({ top: 8, bottom: 12 })

        this.proCard()

        SectionLabel({ title: '阅读偏好' })
        this.appearance()

        Column() {
          SettingsNavRow({
            label: '字体管理', value: this.fontName(), pro: !this.store.isPro, last: true,
            onTap: (): void => {
              this.push('pages/FontManagerPage');
            }
          })
        }
        .width('100%')
        .borderRadius(14)
        .backgroundColor($r('app.color.bg_secondary'))
        .border({ width: 0.8, color: $r('app.color.border_subtle') })
        .margin({ top: 12 })

        SectionLabel({ title: '数据自主' })
        Column() {
          SettingsNavRow({
            label: '导出备份', value: '进度 · 书签 · 笔记',
            onTap: (): void => {
              this.exportBackup();
            }
          })
          SettingsNavRow({
            label: '从备份恢复', value: '合并或覆盖',
            last: true, onTap: (): void => {
              this.pickBackup();
            }
          })
        }
        .width('100%')
        .borderRadius(14)
        .backgroundColor($r('app.color.bg_secondary'))
        .border({ width: 0.8, color: $r('app.color.border_subtle') })

        SectionLabel({ title: '关于' })
        Column() {
          SettingsNavRow({
            label: '隐私政策', onTap: (): void => this.openLegal('privacy')
          })
          SettingsNavRow({
            label: '用户协议', onTap: (): void => this.openLegal('agreement')
          })
          SettingsNavRow({
            label: '联系开发者', value: AppConstants.SUPPORT_EMAIL,
            onTap: (): void => this.copyEmail()
          })
          SettingsNavRow({
            label: '版本', value: '1.0.0', last: true,
            onTap: (): void => this.tapVersion()
          })
        }
        .width('100%')
        .borderRadius(14)
        .backgroundColor($r('app.color.bg_secondary'))
        .border({ width: 0.8, color: $r('app.color.border_subtle') })

        Row().height(24)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    .align(Alignment.TopStart)
    .backgroundColor($r('app.color.bg_primary'))
    .bindSheet($$this.restoreOpen, this.restoreSheet(), {
      height: 320,
      showClose: false,
      dragBar: false,
      backgroundColor: $r('app.color.bg_elevated')
    })
  }

  private fontName(): string {
    const id = this.store.settings.fontFamily;
    if (!id) return '系统默认';
    if (id.indexOf('custom:') === 0) {
      const want = id.substring(7);
      for (let i = 0; i < this.store.settings.customFonts.length; i++) {
        if (this.store.settings.customFonts[i].id === want) return this.store.settings.customFonts[i].displayName;
      }
    }
    return id;
  }

  @Builder
  restoreSheet() {
    Column({ space: 12 }) {
      Row() {
        Text('恢复备份')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Blank()
        Text('取消')
          .fontSize(14)
          .fontColor($r('app.color.text_muted'))
          .padding({ left: 12, top: 8, bottom: 8 })
          .onClick((): void => {
            this.restoreOpen = false;
            this.pending = null;
          })
      }
      .width('100%')

      Text(this.previewLine)
        .fontSize(13)
        .lineHeight(20)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')

      Text('合并会保留本地较新的进度与笔记；覆盖会清空本地记录后整份导入。书籍文件需要之后重新导入。')
        .fontSize(11)
        .lineHeight(17)
        .fontColor($r('app.color.text_muted'))
        .width('100%')

      Blank()

      Row({ space: 10 }) {
        Button('合并')
          .layoutWeight(1)
          .height(44)
          .fontSize(14)
          .fontColor($r('app.color.text_primary'))
          .backgroundColor($r('app.color.bg_primary'))
          .borderRadius(10)
          .onClick((): void => {
            this.restore(false);
          })
        Button('覆盖')
          .layoutWeight(1)
          .height(44)
          .fontSize(14)
          .fontColor(Color.White)
          .backgroundColor($r('app.color.danger'))
          .borderRadius(10)
          .onClick((): void => {
            this.restore(true);
          })
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .padding({ left: 20, right: 20, top: 16, bottom: 26 })
    .alignItems(HorizontalAlign.Start)
  }
}
