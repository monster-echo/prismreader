# 棱镜阅读器 · IAP 接入与发布

> 商品 ID：`prismreader_pro_lifetime`（非消耗型，一次买断，¥28）
> AGC App ID：6917623111301845643
> 包名：`tech.zhongbei.prismreader`
> 最后更新：2026-12-03

## 1. 当前状态

| 项 | 状态 |
| :--- | :--- |
| AGC 应用内付费道具类型 `appTariffType` | 已设为 `1`（激活收费） |
| AGC 商品 `prismreader_pro_lifetime` | 已创建；`status = toBeSubmitted`，价格 2800（CNY），销售范围 CN |
| 商品审核 | **待随应用版本 1.2.0 一起提交**（首个数字商品 / 新增商品类型，平台要求随新版本提交） |
| 客户端商品查询 / 购买 / 恢复 | 已按 IAP Kit 接入；商品不可用时禁用购买并给出重试 |
| 真机支付 | 待 1.2.0 上架后复测 |

首个商品不能单独提交审核，这是 AGC 的硬性约束：

> 为应用提交首个数字商品或新增商品类型时，必须随新的应用版本提交。

所以发布顺序必须是：上传 1.2.0 → 在 AGC「运营 → 商品管理」把商品与 1.2.0 一起提交 → 商品审核通过 → 版本审核通过 → 商店更新。

## 2. 商品配置

| 字段 | 值 |
| :--- | :--- |
| 商品 ID | `prismreader_pro_lifetime` |
| 类型 | 非消耗型（non_consumable） |
| 名称 / 简介 | 棱镜阅读器 Pro / 一次买断，永久解锁全部 Pro 功能 |
| 价格 | ¥28（API 单位：2800） |
| 销售范围 | 中国（CN） |
| 应用内路径 | 我的 → 解锁棱镜阅读器 Pro → 立即解锁 |
| 审核截图 | `docs/screenshots/v1-settings-pro-phone.jpeg` |

客户端常量在 `entry/src/main/ets/common/Constants.ts`：

```ts
static readonly IAP_PRO: string = 'prismreader_pro_lifetime';
```

改商品 ID 时，AGC 与客户端必须同时改，否则 `queryProducts` 返回空、购买报「商品信息无效」。

## 3. 客户端流程

1. 进入 Pro 页 → `IapService.queryProducts()` 拉商品。
2. 查到商品：显示商店本地化价格，按钮可点。
3. 查不到 / 设备不支持：按钮禁用，显示「暂不可用」+「重试」，不再把用户放进一个必然失败的收银台。
4. 购买：`iap.createPurchase()` → 解析 `purchaseData.jwsPurchaseOrder` → `iap.finishPurchase()` → 写 `ProLicense`。
5. 恢复：`iap.queryPurchases({ queryType: ALL })`，匹配商品 ID 后补发权益。

## 4. 真机验收（1.2.0 上架后）

- [ ] 华为账号已登录，设备从 AppGallery 安装（侧载包会报 `1001860002`）。
- [ ] Pro 页显示商店价 ¥28，而不是「商品暂不可用」。
- [ ] 点击「立即解锁」能拉起收银台。
- [ ] 支付成功后 Pro 立即生效；杀掉应用重开仍为 Pro。
- [ ] 「恢复购买」在清数据 / 换机后能恢复。
- [ ] 取消支付回到应用不崩溃、提示「已取消支付」。
- [ ] 已拥有商品再次购买时提示「已拥有，请恢复购买」。

## 5. 常见错误码

| 错误码 | 含义 | 处理 |
| :--- | :--- | :--- |
| 1001860002 | 应用未授权 | 必须从 AppGallery 安装；确认签名证书与 AGC 一致 |
| 1001860003 | 商品信息无效 | 商品未生效 / productId 不一致 |
| 1001860051 | 已拥有该商品 | 引导「恢复购买」 |
| 1001860054 | 账号地区不支持 IAP | 换支持地区的华为账号 |
| 801 | 设备不支持 | 模拟器 / 无华为服务设备，属预期 |

日志 TAG：`PrismReaderIap`。
