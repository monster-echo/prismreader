import { Colors } from './Colors';
import { common, Configuration, ConfigurationConstant, EnvironmentCallback } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ThemeMode } from '../book/Model';

/**
 * 全局主题管理：把用户偏好（跟随系统/浅色/深色）落到 ApplicationContext.setColorMode，
 * 资源限定词（resources/base 与 resources/dark 的 color.json）随之自动刷新全 UI。
 * 窗口底层背景与系统栏颜色在配置变更落地后（EnvironmentCallback）同步。
 *
 * 阅读页的 4 套护眼主题不走这里：它们是阅读器自己的常量色板，与 App 深浅色互不影响。
 */
export class ThemeManager {
  private static appContext: common.ApplicationContext | null = null;
  private static mainWindow: window.Window | null = null;
  /** 当前生效的深浅（显式记录，避免资源管理器与实际模式不一致时恢复错色）；null = 跟随系统且尚未解析 */
  private static effectiveDark: boolean | null = null;

  static init(appContext: common.ApplicationContext, mainWindow: window.Window | null): void {
    ThemeManager.appContext = appContext;
    if (mainWindow) {
      ThemeManager.mainWindow = mainWindow;
    }
    try {
      const envCallback: EnvironmentCallback = {
        onConfigurationUpdated: (config: Configuration) => {
          hilog.info(0x0001, 'PrismReaderTheme', 'config colorMode=%{public}d', config.colorMode ?? -1);
          ThemeManager.onEffectiveModeChanged(config);
        },
        onMemoryLevel: () => {
        }
      };
      appContext.on('environment', envCallback);
    } catch (_e) {
      // Non-fatal：重复注册或系统不支持时忽略
    }
  }

  static applyMode(mode: ThemeMode): void {
    const colorMode = mode === 'light'
      ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT
      : mode === 'dark'
        ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
        : ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
    try {
      ThemeManager.appContext?.setColorMode(colorMode);
    } catch (_e) {
      // Non-fatal
    }
    if (mode === 'light') {
      ThemeManager.effectiveDark = false;
      ThemeManager.chromeFor(false);
    } else if (mode === 'dark') {
      ThemeManager.effectiveDark = true;
      ThemeManager.chromeFor(true);
    } else {
      // 跟随系统：等待 EnvironmentCallback 带着解析后的 colorMode 回调再上色
      ThemeManager.effectiveDark = null;
      ThemeManager.restoreChrome();
    }
    AppStorage.setOrCreate('themeMode', mode);
  }

  private static onEffectiveModeChanged(config: Configuration): void {
    if (config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK) {
      ThemeManager.effectiveDark = true;
      ThemeManager.chromeFor(true);
    } else if (config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT) {
      ThemeManager.effectiveDark = false;
      ThemeManager.chromeFor(false);
    } else {
      ThemeManager.restoreChrome();
    }
  }

  /** 按当前生效主题恢复窗口与系统栏（阅读页退出后调用）。 */
  static restoreChrome(): void {
    ThemeManager.chromeFor(ThemeManager.resolveDark());
  }

  /** 当前实际生效的是否深色（跟随系统时以系统回调解析结果为准）。 */
  static isEffectiveDark(): boolean {
    return ThemeManager.resolveDark();
  }

  private static resolveDark(): boolean {
    if (ThemeManager.effectiveDark !== null) return ThemeManager.effectiveDark;
    // 跟随系统且回调未到：此时应用模式 == 系统模式，资源解析结果可信
    const rm = ThemeManager.appContext?.resourceManager;
    if (rm) {
      try {
        return ThemeManager.toHex(rm.getColorSync($r('app.color.bg_primary'))) !== Colors.paper;
      } catch (_e) {
        // fall through
      }
    }
    return false;
  }

  private static applyChrome(bg: string, fg: string, navBg: string = ''): void {
    const win = ThemeManager.mainWindow;
    if (!win) return;
    try {
      win.setWindowBackgroundColor(bg);
      win.setWindowSystemBarProperties({
        statusBarColor: bg,
        statusBarContentColor: fg,
        // 底部手势区跟 Tab 栏同色：否则会看到「白条 + 灰条」两层底
        navigationBarColor: navBg || bg,
        navigationBarContentColor: fg
      }).catch(() => {});
    } catch (_e) {
      // Non-fatal
    }
  }

  private static chromeFor(dark: boolean): void {
    ThemeManager.applyChrome(dark ? Colors.night : Colors.paper, dark ? Colors.inkOnNight : Colors.ink,
      dark ? Colors.nightCard : Colors.white);
  }

  /**
   * 阅读页沉浸：窗口背景与系统栏跟随阅读主题的纸色 / 字色，
   * 解决浅色 App 主题下夜间阅读时顶部状态栏透出浅色窗口底的问题。退出后按 App 主题恢复。
   */
  static setReaderImmersive(active: boolean, paperColor: string = '', inkColor: string = ''): void {
    const win = ThemeManager.mainWindow;
    if (!win) return;
    try {
      if (active) {
        ThemeManager.applyChrome(paperColor || Colors.black, inkColor || Colors.white);
        return;
      }
      ThemeManager.chromeFor(ThemeManager.resolveDark());
    } catch (_e) {
      // Non-fatal
    }
  }

  private static toHex(argb: number): string {
    return '#' + (argb & 0xFFFFFF).toString(16).padStart(6, '0').toUpperCase();
  }
}
