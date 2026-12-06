import { Colors } from '../common/Colors';
import { bundleManager } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { DEBUG } from 'BuildProfile';
import { promptAction } from '@kit.ArkUI';
import { formatDate } from '../book/Model';
import { BackupBundle, previewBackup } from '../book/BackupFormat';
import { AppConstants } from '../common/Constants';
import { LegalDocParams } from '../common/Types';
import { AppStore } from '../services/AppStore';
import { WebDavSync } from '../services/WebDavSync';
import { SectionLabel, SettingsNavRow, SettingsSwitchRow } from '../components/AppWidgets';

/** 我的：Pro 状态、阅读偏好、数据自主、关于。所有配置都落本机，不出现账号。 */
@ComponentV2
export struct SettingsPage {
  @Param onToast: (msg: string) => void = (msg: string): void => {};
  @Param onOpenPro: () => void = (): void => {};

  @Local store: AppStore = AppStore.getInstance();
  @Local dav: WebDavSync = WebDavSync.getInstance();
  @Local davUrl: string = '';
  @Local davUser: string = '';
  @Local davPass: string = '';
  @Local davAutoSync: boolean = false;
  @Local davBusy: boolean = false;
  @Local restoreOpen: boolean = false;
  @Local section: string = '';
  @Local pending: BackupBundle | null = null;
  @Local previewLine: string = '';
  @Local versionTaps: number = 0;
  @Local tapTimer: number = -1;
  @Local version: string = '1.2.0';

  aboutToAppear(): void {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      if (info.versionName) this.version = info.versionName;
    } catch (_e) {
      // 预览器 / 宿主测试拿不到包信息时用 AppScope 里的版本兜底
    }
    this.dav.ensureLoaded(this.store.database).then((): void => {
      this.davUrl = this.dav.config.url;
      this.davUser = this.dav.config.username;
      this.davPass = this.dav.config.password;
      this.davAutoSync = this.dav.config.autoSync;
    }).catch((): void => {});
  }

  private async saveDavConfig(): Promise<void> {
    const hasUrl = this.davUrl.trim().length > 0;
    await this.dav.saveConfig(this.store.database, {
      enabled: hasUrl,
      url: this.davUrl.trim(),
      username: this.davUser.trim(),
      password: this.davPass,
      autoSync: this.davAutoSync,
      lastSyncAt: this.dav.config.lastSyncAt,
      lastStatus: this.dav.config.lastStatus
    });
  }

  private async testDav(): Promise<void> {
    if (this.davBusy) return;
    this.davBusy = true;
    await this.saveDavConfig();
    const res = await this.dav.testConnection(this.dav.config);
    this.davBusy = false;
    this.onToast(res.message);
  }

  private async syncDavNow(): Promise<void> {
    if (this.davBusy) return;
    this.davBusy = true;
    await this.saveDavConfig();
    const res = await this.dav.syncNow(this.store, false);
    this.davBusy = false;
    this.onToast(res.message);
  }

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
        buttons: [{ text: '覆盖', color: Colors.danger }, { text: '取消', color: Colors.slate400 }]
      });
      if (res.index !== 0) return;
    }
    this.restoreOpen = false;
    const msg = await this.store.restoreBackup(bundle, overwrite);
    this.pending = null;
    this.onToast(msg);
  }

  private tapVersion(): void {
    // 诊断页只服务开发：release 包里连点不响应
    if (!DEBUG) {
      return;
    }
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
            .fontColor([Colors.goldLight])
          Text(this.store.isPro ? '棱镜阅读器 Pro' : '解锁棱镜阅读器 Pro')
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
          Text('一次买断 · 三端通用')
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
        ? [[Colors.goldDeep, 0.0], [Colors.gold, 1.0]]
        : [[Colors.navyDeep, 0.0], [Colors.navy, 1.0]]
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

  @Builder
  hub() {
    Column() {
      Text('我的')
        .fontSize(26)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
        .width('100%')
        .padding({ top: 8, bottom: 12 })

      this.proCard()

      Column() {
        SettingsNavRow({
          label: '外观', value: '主题 · 字体 · 排版', last: false,
          onTap: (): void => { this.section = 'appearance'; }
        })
        SettingsNavRow({
          label: '数据', value: '备份与恢复', last: false,
          onTap: (): void => { this.section = 'data'; }
        })
        SettingsNavRow({
          label: '关于', value: '协议 · 联系 · 版本', last: true,
          onTap: (): void => { this.section = 'about'; }
        })
      }
      .width('100%')
      .borderRadius(14)
      .backgroundColor($r('app.color.bg_secondary'))
      .border({ width: 0.8, color: $r('app.color.border_subtle') })
      .margin({ top: 16 })

      Row().height(24)
    }
    .width('100%')
  }

  @Builder
  sectionHeader(title: string) {
    Row({ space: 6 }) {
      SymbolGlyph($r('sys.symbol.chevron_left'))
        .fontSize(20)
        .fontColor([$r('app.color.text_primary')])
      Text(title)
        .fontSize(20)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
    }
    .width('100%')
    .height(44)
    .onClick((): void => { this.section = ''; })
    .accessibilityText('返回设置')
  }

  @Builder
  sectionView() {
    Column() {
      if (this.section === 'appearance') {
        this.sectionHeader('外观')
        SectionLabel({ title: '阅读偏好' })
        this.appearance()
        Column() {
          SettingsNavRow({
            label: '字体管理', value: this.fontName(), pro: !this.store.isPro, last: true,
            onTap: (): void => { this.push('pages/FontManagerPage'); }
          })
        }
        .width('100%')
        .borderRadius(14)
        .backgroundColor($r('app.color.bg_secondary'))
        .border({ width: 0.8, color: $r('app.color.border_subtle') })
        .margin({ top: 12 })
      } else if (this.section === 'data') {
        this.sectionHeader('数据')
        SectionLabel({ title: '数据自主' })
        Column() {
          SettingsNavRow({
            label: '导出备份', value: '进度 · 书签 · 笔记',
            onTap: (): void => { this.exportBackup(); }
          })
          SettingsNavRow({
            label: '从备份恢复', value: '合并或覆盖', last: true,
            onTap: (): void => { this.pickBackup(); }
          })
        }
        .width('100%')
        .borderRadius(14)
        .backgroundColor($r('app.color.bg_secondary'))
        .border({ width: 0.8, color: $r('app.color.border_subtle') })

        SectionLabel({ title: 'WebDAV 云同步' })
        Column({ space: 10 }) {
          TextInput({ text: this.davUrl, placeholder: 'WebDAV 地址（如 https://dav.jianguoyun.com/dav/prism/）' })
            .height(40)
            .fontSize(13)
            .fontColor($r('app.color.text_primary'))
            .placeholderColor($r('app.color.text_muted'))
            .backgroundColor($r('app.color.bg_primary'))
            .borderRadius(8)
            .border({ width: 0.8, color: $r('app.color.field_border') })
            .onChange((v: string): void => {
              this.davUrl = v;
            })
          TextInput({ text: this.davUser, placeholder: '用户名 / 邮箱' })
            .height(40)
            .fontSize(13)
            .fontColor($r('app.color.text_primary'))
            .placeholderColor($r('app.color.text_muted'))
            .backgroundColor($r('app.color.bg_primary'))
            .borderRadius(8)
            .border({ width: 0.8, color: $r('app.color.field_border') })
            .onChange((v: string): void => {
              this.davUser = v;
            })
          TextInput({ text: this.davPass, placeholder: '应用密码 / Token' })
            .type(InputType.Password)
            .height(40)
            .fontSize(13)
            .fontColor($r('app.color.text_primary'))
            .placeholderColor($r('app.color.text_muted'))
            .backgroundColor($r('app.color.bg_primary'))
            .borderRadius(8)
            .border({ width: 0.8, color: $r('app.color.field_border') })
            .onChange((v: string): void => {
              this.davPass = v;
            })

          Row() {
            Column({ space: 2 }) {
              Text('启动时自动同步')
                .fontSize(14)
                .fontColor($r('app.color.text_primary'))
              Text('智能合并阅读进度、书签与批注')
                .fontSize(11)
                .fontColor($r('app.color.text_muted'))
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
            Toggle({ type: ToggleType.Switch, isOn: this.davAutoSync })
              .selectedColor($r('app.color.accent_blue'))
              .onChange((on: boolean): void => {
                this.davAutoSync = on;
                this.saveDavConfig().catch((): void => {});
              })
          }
          .width('100%')
          .padding({ top: 2, bottom: 2 })

          Row({ space: 10 }) {
            Button(this.davBusy ? '处理中…' : '测试连接')
              .layoutWeight(1)
              .height(38)
              .fontSize(13)
              .fontColor($r('app.color.text_primary'))
              .backgroundColor($r('app.color.bg_primary'))
              .border({ width: 0.8, color: $r('app.color.border_subtle') })
              .borderRadius(9)
              .enabled(!this.davBusy)
              .onClick((): void => {
                this.testDav();
              })
            Button(this.davBusy ? '同步中…' : '立即同步')
              .layoutWeight(1)
              .height(38)
              .fontSize(13)
              .fontColor(Color.White)
              .backgroundColor($r('app.color.accent_solid'))
              .borderRadius(9)
              .enabled(!this.davBusy)
              .onClick((): void => {
                this.syncDavNow();
              })
          }
          .width('100%')

          if (this.dav.config.lastStatus) {
            Text(`${this.dav.config.lastStatus}${this.dav.config.lastSyncAt > 0 ? ' · ' + formatDate(this.dav.config.lastSyncAt, true) : ''}`)
              .fontSize(11)
              .fontColor($r('app.color.text_muted'))
              .width('100%')
          }
        }
        .width('100%')
        .padding(14)
        .borderRadius(14)
        .backgroundColor($r('app.color.bg_secondary'))
        .border({ width: 0.8, color: $r('app.color.border_subtle') })
      } else {
        this.sectionHeader('关于')
        Column() {
          SettingsNavRow({ label: '隐私政策', onTap: (): void => this.openLegal('privacy') })
          SettingsNavRow({ label: '用户协议', onTap: (): void => this.openLegal('agreement') })
          SettingsNavRow({
            label: '联系开发者', value: AppConstants.SUPPORT_EMAIL, action: '复制', chevron: false,
            onTap: (): void => this.copyEmail()
          })
          SettingsNavRow({
            label: '版本', value: this.version, last: true, chevron: DEBUG,
            onTap: (): void => this.tapVersion()
          })
        }
        .width('100%')
        .borderRadius(14)
        .backgroundColor($r('app.color.bg_secondary'))
        .border({ width: 0.8, color: $r('app.color.border_subtle') })
      }
      Row().height(24)
    }
    .width('100%')
  }

  build() {
    Scroll() {
      Column() {
        if (this.section === '') {
          this.hub()
        } else {
          this.sectionView()
        }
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
      detents: [SheetSize.FIT_CONTENT, SheetSize.LARGE],
      showClose: false,
      dragBar: true,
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
