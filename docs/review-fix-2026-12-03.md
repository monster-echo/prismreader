# 审核反馈修复（2026-12-03）

> 审核单：棱镜阅读器 1.0.0 / 1.0.1
> 本轮目标版本：**1.2.0（versionCode 1002000）**
> 构建：`./scripts/build.sh debug` → BUILD SUCCESSFUL
> 宿主测试：`./tests/run.sh` → 全绿
> 对比度：`./scripts/audit-contrast.sh` → 37/37 PASS

## 逐项处理

| # | 审核意见 | 处理 | 证据 |
| :-- | :--- | :--- | :--- |
| 1 | 提交的名称 / 图标与安装后不一致 | 应用名统一为 **棱镜阅读器**（与 AGC `appName` 完全一致）；应用图标改为 AGC 商店图标同源生成，任务栏 / 桌面 / 应用内品牌标 / 启动图标全部一致 | `AppScope/app.json5`、`AppScope/resources/base/element/string.json`、`entry/.../element/string.json`、`scripts/gen-icons.py`、`design/app-icon-appgallery.png` |
| 2 | 支付异常，提示「内购服务暂不可用」 | 根因：AGC 商品列表为空，客户端 `prismreader_pro_lifetime` 查不到商品。已在 AGC 创建非消耗型商品（¥28，CN），并把 `appTariffType` 设为 `1`；客户端补商品不可用态、重试、完整错误码与日志 | `entry/.../services/IapService.ets`、`entry/.../pages/ProPage.ets`、`docs/IAP.md` |
| 3 | 两个隐私弹窗 | 删除自建 `PrivacyConsentDialog`，不再用 `privacyAccepted` 卡启动；隐私声明完全交给平台隐私托管 | `entry/.../pages/Index.ets`、`entry/.../services/AppStore.ets`、`entry/.../common/Types.ets`（删除 `components/PrivacyConsentDialog.ets`） |
| 4 | 文字小于 10fp | 全部 UI 文字 ≥ 10fp：`EPUB` 8→10、`PRO` 9→10、书封分类/失效角标 8→10；小封面不再塞分类角标 | `entry/.../components/AppWidgets.ets` |
| 5 | 书架「移除」点击无反应 | 长按菜单关闭动画期间直接弹 Dialog 会被子窗口吞掉；改为菜单退场后（120ms）用当前页面的 `PromptAction` 弹确认，并补失败 toast。订阅移除同样处理 | `entry/.../shelf/ShelfPage.ets`、`entry/.../feeds/FeedsView.ets` |
| 附 | 「版本」写死 1.0.0 | 改为 `bundleManager.getBundleInfoForSelfSync()` 读取真实版本，显示 1.2.0 | `entry/.../settings/SettingsPage.ets` |
| 附 | 关于页重复「关于」标题；「联系开发者」带箭头却只复制邮箱 | 删除重复标题；「联系开发者」改为「复制」文字动作，不再暗示跳转 | `entry/.../settings/SettingsPage.ets`、`entry/.../components/AppWidgets.ets` |

## AGC 侧变更

| 项 | 变更 |
| :--- | :--- |
| 应用名称 | `棱镜阅读器`（未改；客户端改为同名） |
| 应用内付费道具类型 | `appTariffType` 空 → `1`（激活收费） |
| 商品 | 新建 `prismreader_pro_lifetime`，非消耗型，¥28，CN；`status = toBeSubmitted` |
| 商品审核 | 需与 **1.2.0** 一起提交（首个商品 / 新增商品类型约束） |

## 发布前仍需人工完成

1. 用 1.2.0 的签名 APP 上传 AGC，版本号 1.2.0 / versionCode 1002000。
2. 在 AGC「运营 → 商品管理」把 `prismreader_pro_lifetime` 与 1.2.0 一起提交审核（首个商品不能单独提审）。
3. 商品审核通过、版本审核通过后，从 AppGallery 安装真机复测购买 / 恢复（见 `docs/IAP.md`）。
4. 商店素材：应用图标、截图、名称使用「棱镜阅读器」，与安装后一致。

## 验证记录

```text
Build: entry-default-unsigned.hap (1.2.0 / 1002000), debug
Tests: ./tests/run.sh  all host tests passed
Contrast: 37/37 pass; hardcoded 0
Icons: HAP resources/base/media/foreground.png + ic_brand_reader.png 已替换
Name: HAP resources.index 含「棱镜阅读器」
```
