import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppConstants } from '../common/Constants';

const TAG = 'PrismProLicense';

/**
 * Pro 买断权益：只由华为 IAP 的购买 / 恢复结果写入，单独存 Preferences。
 * 阅读设置是用户可自由改动的数据，不承载权益，避免任何页面把它当成开关。
 */
export class ProLicense {
  private static readonly KEY_LICENSED: string = 'pro_licensed';
  private static readonly KEY_PRODUCT: string = 'pro_product';
  private static prefs: preferences.Preferences | null = null;
  private static licensed: boolean = false;

  static init(context: common.UIAbilityContext): void {
    try {
      const p = preferences.getPreferencesSync(context, { name: AppConstants.PREFS_NAME });
      ProLicense.prefs = p;
      ProLicense.licensed = p.getSync(ProLicense.KEY_LICENSED, false) === true;
    } catch (e) {
      hilog.warn(0x0001, TAG, 'open prefs failed: %{public}s', JSON.stringify(e));
      ProLicense.prefs = null;
      ProLicense.licensed = false;
    }
  }

  static isPro(): boolean {
    return ProLicense.licensed;
  }

  static grant(productId: string): void {
    ProLicense.licensed = true;
    const p: preferences.Preferences | null = ProLicense.prefs;
    if (!p) {
      return;
    }
    try {
      p.putSync(ProLicense.KEY_LICENSED, true);
      p.putSync(ProLicense.KEY_PRODUCT, productId);
      p.flushSync();
    } catch (e) {
      hilog.warn(0x0001, TAG, 'grant failed: %{public}s', JSON.stringify(e));
    }
  }

  static revoke(): void {
    ProLicense.licensed = false;
    const p: preferences.Preferences | null = ProLicense.prefs;
    if (!p) {
      return;
    }
    try {
      p.deleteSync(ProLicense.KEY_LICENSED);
      p.deleteSync(ProLicense.KEY_PRODUCT);
      p.flushSync();
    } catch (e) {
      hilog.warn(0x0001, TAG, 'revoke failed: %{public}s', JSON.stringify(e));
    }
  }
}
