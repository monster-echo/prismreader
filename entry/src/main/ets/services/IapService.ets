import { iap } from '@kit.IAPKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { AppConstants } from '../common/Constants';

export interface IapProductDisplay {
  productId: string;
  title: string;
  /** 商店返回的本地化价格；fromStore=false 时只是本地占位，不能当真实售价展示 */
  priceText: string;
  originalPriceText: string;
  description: string;
}

export interface IapActionResult {
  success: boolean;
  message: string;
  alreadyOwned?: boolean;
}

export interface IapCatalog {
  item: IapProductDisplay;
  /** true 表示价格与商品名来自应用市场，可以展示 */
  fromStore: boolean;
  /** true 表示当前设备 / 账号可以调起收银台 */
  available: boolean;
  /** 查询失败时给用户看的一句话；空串表示正常 */
  error: string;
}

/** 接口返回的原始订单数据：新 API 只有 jwsPurchaseOrder，旧 API 是扁平 JSON。 */
interface RawOrderData {
  jwsPurchaseOrder?: string;
  productId?: string;
  purchaseToken?: string;
  orderId?: string;
  purchaseState?: number;
}

/** jwsPurchaseOrder 解码后的订单载荷（PurchaseOrderPayload）。 */
interface PurchaseOrderPayload {
  purchaseToken?: string;
  purchaseOrderId?: string;
  /** 撤回原因码；为空代表购买成功。 */
  purchaseOrderRevocationReasonCode?: string;
  productId?: string;
}

/** 新旧两种载荷统一后的订单视图。 */
interface OrderView {
  productId: string;
  purchaseToken: string;
  orderId: string;
  /** false 代表已撤销/退款或未支付。 */
  paid: boolean;
}

const TAG = 'PrismReaderIap';
const UNSUPPORTED_MSG = '当前设备不支持应用内购买';
const GOODS_MISSING_MSG = '商品暂不可用，请稍后重试';

/** queryPurchases 分页上限：个人账号的买断订单远小于 5×100 条。 */
const MAX_QUERY_PAGES = 5;

function defaultProduct(): IapProductDisplay {
  const item: IapProductDisplay = {
    productId: AppConstants.IAP_PRO,
    title: '棱镜阅读器 Pro',
    priceText: AppConstants.PRO_PRICE_TEXT,
    originalPriceText: '',
    description: '一次买断，永久解锁全部 Pro 功能，手机 / 平板 / 鸿蒙电脑三端通用'
  };
  return item;
}

export class IapService {
  /**
   * 当前设备是否具备应用内支付能力。
   * 模拟器或缺少华为服务的设备上 IAPKit 模块不会加载，直接访问会抛 TypeError，所以调任何接口前都先走这里。
   */
  static isSupported(): boolean {
    try {
      return canIUse('SystemCapability.Payment.IAP') && iap.ProductType.NONCONSUMABLE !== undefined;
    } catch (_e) {
      return false;
    }
  }

  /** 查应用市场上的商品；查不到时 available=false，页面据此禁用购买并给出重试提示。 */
  static async queryProducts(context: common.UIAbilityContext): Promise<IapCatalog> {
    if (!IapService.isSupported()) {
      hilog.info(0x0001, TAG, 'queryProducts skipped: IAP unsupported on this device');
      return { item: defaultProduct(), fromStore: false, available: false, error: UNSUPPORTED_MSG };
    }
    try {
      const param: iap.QueryProductsParameter = {
        productType: iap.ProductType.NONCONSUMABLE,
        productIds: [AppConstants.IAP_PRO]
      };
      const products = await iap.queryProducts(context, param);
      if (!products || products.length === 0) {
        hilog.warn(0x0001, TAG, 'queryProducts empty product=%{public}s', AppConstants.IAP_PRO);
        return { item: defaultProduct(), fromStore: false, available: false, error: GOODS_MISSING_MSG };
      }
      const matched = products.find((p: iap.Product): boolean => p.id === AppConstants.IAP_PRO);
      if (!matched) {
        hilog.warn(0x0001, TAG, 'queryProducts missing product=%{public}s count=%{public}d',
          AppConstants.IAP_PRO, products.length);
        return { item: defaultProduct(), fromStore: false, available: false, error: GOODS_MISSING_MSG };
      }
      const hasPromo = matched.originalMicroPrice > 0 && matched.microPrice > 0 &&
        matched.originalMicroPrice > matched.microPrice;
      const item: IapProductDisplay = {
        productId: AppConstants.IAP_PRO,
        title: matched.name || '棱镜阅读器 Pro',
        priceText: matched.localPrice || AppConstants.PRO_PRICE_TEXT,
        originalPriceText: hasPromo && matched.originalLocalPrice ? matched.originalLocalPrice : '',
        description: matched.description || ''
      };
      return { item: item, fromStore: true, available: true, error: '' };
    } catch (e) {
      const msg = IapService.friendlyError(e);
      hilog.warn(0x0001, TAG, 'queryProducts failed product=%{public}s err=%{public}s',
        AppConstants.IAP_PRO, IapService.errText(e));
      return { item: defaultProduct(), fromStore: false, available: false, error: msg };
    }
  }

  /**
   * 拉起华为收银台。购买结果在 purchaseData.jwsPurchaseOrder 的 JWS 载荷里，
   * purchaseOrderRevocationReasonCode 为空即支付成功；成功后先发权益再 finishPurchase 确认。
   */
  static async purchase(context: common.UIAbilityContext): Promise<IapActionResult> {
    if (!IapService.isSupported()) {
      return { success: false, message: UNSUPPORTED_MSG };
    }
    try {
      const param: iap.PurchaseParameter = {
        productId: AppConstants.IAP_PRO,
        productType: iap.ProductType.NONCONSUMABLE
      };
      const result = await iap.createPurchase(context, param);
      const payload = IapService.decodeJwsOrder(result.purchaseData);
      if (!payload || !payload.purchaseToken || !payload.purchaseOrderId) {
        hilog.error(0x0001, TAG, 'purchase: empty/unparsable payload');
        return { success: false, message: '支付结果解析失败，请点「恢复购买」重试' };
      }
      if (payload.purchaseOrderRevocationReasonCode) {
        hilog.warn(0x0001, TAG, 'purchase revoked reason=%{public}s', payload.purchaseOrderRevocationReasonCode);
        return { success: false, message: '支付未完成或已撤销' };
      }
      await IapService.finishOrder(context, payload.purchaseToken, payload.purchaseOrderId);
      return { success: true, message: '已解锁棱镜阅读器 Pro' };
    } catch (e) {
      const code: number | undefined = (e as BusinessError)?.code;
      hilog.error(0x0001, TAG, 'purchase failed product=%{public}s err=%{public}s',
        AppConstants.IAP_PRO, IapService.errText(e));
      return {
        success: false,
        message: `支付未完成：${IapService.friendlyError(e)}`,
        alreadyOwned: code === 1001860051
      };
    }
  }

  /** 用当前华为账号恢复历史买断权益（换机/重装后调用），并补确认未 finish 的订单。 */
  static async restorePurchases(context: common.UIAbilityContext): Promise<IapActionResult> {
    if (!IapService.isSupported()) {
      return { success: false, message: UNSUPPORTED_MSG };
    }
    try {
      let found = false;
      let sawPaidOrder = false;
      let token: string | undefined = undefined;
      for (let page = 1; page <= MAX_QUERY_PAGES; page++) {
        const param: iap.QueryPurchasesParameter = {
          productType: iap.ProductType.NONCONSUMABLE,
          queryType: iap.PurchaseQueryType.ALL
        };
        if (token) {
          param.continuationToken = token;
        }
        const res = await iap.queryPurchases(context, param);
        const list: string[] = res.purchaseDataList || [];
        for (const raw of list) {
          const order = IapService.parseOrder(raw);
          if (!order || !order.paid) continue;
          sawPaidOrder = true;
          if (order.purchaseToken && order.orderId) {
            await IapService.finishOrder(context, order.purchaseToken, order.orderId);
          }
          if (order.productId === AppConstants.IAP_PRO) {
            found = true;
          }
        }
        token = res.continuationToken;
        if (!token) break;
      }
      if (!found) {
        return {
          success: false,
          message: sawPaidOrder ? '当前华为账号没有本应用的买断记录' : '当前华为账号无买断记录'
        };
      }
      hilog.info(0x0001, TAG, 'restore ok');
      return { success: true, message: '已恢复 Pro 权益' };
    } catch (e) {
      hilog.warn(0x0001, TAG, 'restore failed: %{public}s', IapService.errText(e));
      return { success: false, message: IapService.friendlyError(e) };
    }
  }

  private static parsePayload(raw: string): object | null {
    if (!raw) return null;
    try {
      return JSON.parse(raw) as object;
    } catch (_e) {
      return null;
    }
  }

  /** 解 JWS（header.payload.signature）的 payload 段，不校验签名（纯客户端应用，无服务端验签条件）。 */
  private static decodeJwsPayload(jws: string): PurchaseOrderPayload | null {
    try {
      const parts = jws.split('.');
      if (parts.length < 2) return null;
      let b64 = parts[1].replace(/-/g, '+').replace(/_/g, '/');
      const pad = b64.length % 4;
      if (pad === 2) b64 += '==';
      else if (pad === 3) b64 += '=';
      const bytes = new util.Base64Helper().decodeSync(b64);
      const text = util.TextDecoder.create('utf-8').decodeToString(bytes);
      return JSON.parse(text) as PurchaseOrderPayload;
    } catch (_e) {
      return null;
    }
  }

  private static decodeJwsOrder(purchaseData: string): PurchaseOrderPayload | null {
    const envelope = IapService.parsePayload(purchaseData) as RawOrderData | null;
    return envelope?.jwsPurchaseOrder ? IapService.decodeJwsPayload(envelope.jwsPurchaseOrder) : null;
  }

  private static parseOrder(raw: string): OrderView | null {
    const data = IapService.parsePayload(raw) as RawOrderData | null;
    if (!data) return null;
    if (data.jwsPurchaseOrder) {
      const payload = IapService.decodeJwsPayload(data.jwsPurchaseOrder);
      if (!payload) return null;
      const view: OrderView = {
        productId: payload.productId || '',
        purchaseToken: payload.purchaseToken || '',
        orderId: payload.purchaseOrderId || '',
        paid: !payload.purchaseOrderRevocationReasonCode
      };
      return view;
    }
    const legacy: OrderView = {
      productId: data.productId || '',
      purchaseToken: data.purchaseToken || '',
      orderId: data.orderId || '',
      paid: data.purchaseState === 0
    };
    return legacy;
  }

  private static async finishOrder(context: common.UIAbilityContext, purchaseToken: string,
    purchaseOrderId: string): Promise<void> {
    try {
      await iap.finishPurchase(context, {
        productType: iap.ProductType.NONCONSUMABLE,
        purchaseToken: purchaseToken,
        purchaseOrderId: purchaseOrderId
      });
    } catch (e) {
      // 确认失败不回滚权益：订单仍是 UNFINISHED，下次恢复购买会重新确认。
      hilog.warn(0x0001, TAG, 'finishPurchase failed: %{public}s', IapService.errText(e));
    }
  }

  /** 把失败收敛成一句可操作的话（错误码含义取自 IAPKit 的 @throws 声明）。 */
  private static friendlyError(e: Object): string {
    const code: number | undefined = (e as BusinessError)?.code;
    switch (code) {
      case 401: return '支付参数错误，请更新应用后重试';
      case 801: return UNSUPPORTED_MSG;
      case 1001860000: return '已取消支付';
      case 1001860001: return '支付服务异常，请稍后重试';
      case 1001860002: return '应用未授权，请通过华为应用市场安装后重试';
      case 1001860003: return '商品信息无效，请稍后重试';
      case 1001860004: return '操作过于频繁，请稍后重试';
      case 1001860005: return '网络异常，请检查网络后重试';
      case 1001860007: return '当前地区暂未上架该商品';
      case 1001860050: return '请先登录华为账号';
      case 1001860051: return '当前华为账号已拥有该商品，请点「恢复购买」';
      case 1001860054: return '当前账号所在国家或地区不支持应用内购买';
      case 1001860056: return '当前华为账号暂不可购买，请稍后重试';
      case 1001860059: return '优惠信息已失效，请稍后重试';
      case 1001860060: return '支付签名校验失败，请更新应用后重试';
      default: break;
    }
    if (code !== undefined) {
      return `支付服务暂不可用（${code}）`;
    }
    return '支付服务不可用，请更新系统后重试';
  }

  private static errText(e: Object): string {
    if (e instanceof Error) return e.message;
    const bizErr = e as BusinessError;
    if (bizErr && bizErr.code !== undefined) {
      return `${bizErr.code}: ${bizErr.message ?? ''}`;
    }
    return JSON.stringify(e);
  }
}
