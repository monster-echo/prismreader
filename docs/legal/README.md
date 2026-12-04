# 公开法务页正文（棱镜阅读器）

`privacy.md` / `terms.md` 是公开发布用的副本，正文与 App 内 `entry/src/main/ets/pages/LegalPage.ets` 的 `sections()` 逐条一致（App 内目前是代码内硬编码，不走 rawfile）。

改文案时必须同时改两处：`pages/LegalPage.ets` 与这里的 md；只改一处会造成 App 内与公开页不一致。

公开地址（2026-12-01 起自托管）：

- 隐私政策：<https://auth.zhongbei.tech/legal/prismreader/privacy>
- 用户协议：<https://auth.zhongbei.tech/legal/prismreader/terms>

更新公开页：仓库根目录 `scripts/legal-site/deploy.sh`（URL 不变）。后续可把 `LegalPage.ets` 改成读 `rawfile/legal/*.md`，与其余四个应用统一，届时本目录即为唯一源。
