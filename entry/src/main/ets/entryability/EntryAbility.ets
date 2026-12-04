import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { preferences } from '@kit.ArkData';
import { display, window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppConstants } from '../common/Constants';
import { ThemeManager } from '../common/ThemeManager';
import { ThemeMode } from '../book/Model';
import { AppStore } from '../services/AppStore';
import { TtsController } from '../services/TtsController';

const DOMAIN = 0x0001;

/**
 * 应用入口。
 *
 * 负责三件事：首帧前定好深浅色（避免「先白后黑」）、把窗口尺寸 / 安全区同步给 AppStore
 * （阅读页是沉浸式布局，状态栏与导航条区域要自己留白），以及接住系统文件管理器
 * 「打开方式」送进来的书——先暂存，等隐私同意与书架加载完再导入并直接打开。
 */
export default class EntryAbility extends UIAbility {
  private mainWindow: window.Window | null = null;
  private storeReady: boolean = false;
  private flushing: boolean = false;

  /**
   * 首帧前同步读主题：AppStore.init 是异步的，等它落地再定色，界面会先按系统色渲染一帧。
   * 主题偏好除写进数据库外还会镜像到 Preferences（见 AppStore.persistSettings），这里用同步接口取。
   */
  private readSavedTheme(): ThemeMode {
    try {
      const prefs = preferences.getPreferencesSync(this.context, { name: AppConstants.PREFS_NAME });
      const value = prefs.getSync('themeMode', 'system');
      if (value === 'light' || value === 'dark' || value === 'system') {
        return value as ThemeMode;
      }
    } catch (_e) {
      // 首次启动或读失败：跟随系统
    }
    return 'system';
  }

  private density(): number {
    try {
      const d = display.getDefaultDisplaySync();
      return d.densityPixels > 0 ? d.densityPixels : 2;
    } catch (_e) {
      return 2;
    }
  }

  /** 断点只认窗口宽度：sm < 600 ≤ md < 840 ≤ lg < 1440 ≤ xl，带 16vp 滞回防折叠抖动。 */
  private updateWindowLayout(win: window.Window): void {
    try {
      const density = this.density();
      const rect = win.getWindowProperties().windowRect;
      AppStore.getInstance().updateWindowLayout(rect.width / density, rect.height / density);
      let top = 0;
      let bottom = 0;
      try {
        top = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).topRect.height / density;
      } catch (_e) {
        // 没有状态栏（PC 窗口）就是 0
      }
      try {
        bottom = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height / density;
      } catch (_e) {
        // 全面屏手势条；三键导航的留白由系统处理
      }
      AppStore.getInstance().updateSafeArea(top, bottom);
      hilog.debug(DOMAIN, 'PrismAbility', 'layout %{public}d x %{public}d vp, safe top=%{public}s bottom=%{public}s',
        AppStore.getInstance().windowWidthVp, AppStore.getInstance().windowHeightVp, `${top}`, `${bottom}`);
    } catch (e) {
      hilog.warn(DOMAIN, 'PrismAbility', 'update layout failed: %{public}s', JSON.stringify(e));
    }
  }

  /** 2in1 / 平板：给窗口一个最小尺寸，避免被拖到手机宽度以下破版。 */
  private applyWindowLimits(win: window.Window): void {
    const type: string = deviceInfo.deviceType;
    if (type !== '2in1' && type !== 'tablet') return;
    try {
      const density = this.density();
      const limits: window.WindowLimits = {
        minWidth: Math.round(360 * density),
        minHeight: Math.round(480 * density)
      };
      win.setWindowLimits(limits).catch((): void => {});
    } catch (_e) {
      // Non-fatal
    }
  }

  /** 系统文件管理器 / 「用其他应用打开」把一本电子书交给本应用。 */
  private intakeIntent(want: Want): void {
    const uri: string = want.uri ? want.uri : '';
    if (uri) {
      AppStore.getInstance().handleIncomingFile(uri);
    }
    const bookId = want.parameters ? want.parameters['bookId'] : undefined;
    if (typeof bookId === 'string' && bookId.length > 0) {
      AppStore.getInstance().openRequest = bookId;
    }
  }

  private async flushIntents(): Promise<void> {
    if (this.flushing || !this.storeReady) return;
    this.flushing = true;
    try {
      await AppStore.getInstance().consumePendingFile();
    } catch (e) {
      hilog.warn(DOMAIN, 'PrismAbility', 'consume incoming file failed: %{public}s', JSON.stringify(e));
    } finally {
      this.flushing = false;
    }
  }

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, 'PrismAbility', 'onCreate');
    AppStorage.setOrCreate('currentBreakpoint', 'sm');
    // 尽早定色：越早在 onCreate 里 setColorMode，窗口创建时资源限定词越可能已经切好
    ThemeManager.init(this.context.getApplicationContext(), null);
    const bootTheme = this.readSavedTheme();
    hilog.info(DOMAIN, 'PrismAbility', 'boot theme=%{public}s', bootTheme);
    ThemeManager.applyMode(bootTheme);
    this.intakeIntent(want);
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.intakeIntent(want);
    this.flushIntents().catch((e: Error): void => {
      hilog.warn(DOMAIN, 'PrismAbility', 'flush intents failed: %{public}s', e.message);
    });
  }

  private setupWindowStage(windowStage: window.WindowStage): void {
    windowStage.getMainWindow((err, win) => {
      const errCode = err ? err.code : 0;
      if (errCode === 0 && win) {
        this.mainWindow = win;
        ThemeManager.init(this.context.getApplicationContext(), win);
        // 窗口创建会把 colorMode 打回系统色，这里重新定色
        ThemeManager.applyMode(this.readSavedTheme());
        this.applyWindowLimits(win);
        this.updateWindowLayout(win);
        try {
          win.on('windowSizeChange', () => {
            this.updateWindowLayout(win);
          });
          win.on('avoidAreaChange', () => {
            this.updateWindowLayout(win);
          });
        } catch (_e) {
          // Non-fatal
        }
      }
    });

    AppStore.getInstance().init(this.context).then(async (): Promise<void> => {
      this.storeReady = true;
      TtsController.getInstance().init(this.context, AppStore.getInstance());
      ThemeManager.applyMode(AppStore.getInstance().settings.themeMode);
      await this.flushIntents();
    }).catch((e: Error): void => {
      hilog.error(DOMAIN, 'PrismAbility', 'AppStore init failed: %{public}s', e.message);
    });

    // setColorMode 到资源限定词生效之间有一两帧延迟；窗口创建后的 200~300ms 内系统还会再推一次
    // 浅色配置。等它稳定再装页面，否则首帧是浅色、随后被刷成深色。启动窗口已是深色底，等待无感。
    setTimeout(() => {
      windowStage.loadContent('pages/Index', (err) => {
        if (err.code) {
          hilog.error(DOMAIN, 'PrismAbility', 'Failed to load Index: %{public}s', JSON.stringify(err));
        }
      });
    }, 320);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.setupWindowStage(windowStage);
  }

  /** 迁移到本机 / 分屏恢复时系统走这个回调，必须把页面装回来。 */
  onWindowStageRestore(windowStage: window.WindowStage): void {
    this.setupWindowStage(windowStage);
  }

  onBackground(): void {
    // 切后台 / 锁屏：阅读进度与时长立刻落盘；朗读继续（后台音频任务 + AVSession）
    AppStore.getInstance().flushProgress().catch((): void => {});
    AppStore.getInstance().flushStats().catch((): void => {});
  }

  onDestroy(): void {
    TtsController.getInstance().stop();
  }

  onWindowStageDestroy(): void {
    if (this.mainWindow) {
      try {
        this.mainWindow.off('windowSizeChange');
        this.mainWindow.off('avoidAreaChange');
      } catch (_e) {
        // Ignore
      }
      this.mainWindow = null;
    }
  }
}
