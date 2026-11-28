# CI 发版（GitHub Actions）

workflow：`.github/workflows/harmony-release-github-runner.yml`（模板来自 harmony-webdav-player）。

| 触发 | 行为 |
|---|---|
| `v1.0.0` | 构建 + 签名 + GitHub Release（`.app` 打成 `.zip` 附件） |
| `harmony-v1.0.0` | 同上，并上传 AppGallery（只上传 + 编译 + 写更新说明，**提审仍要在 AGC 控制台点**） |
| 手动 workflow_dispatch | 只构建（`skip_publish` 默认 true） |

产物：`prismreader-<version>.app`；versionCode 自动算（`主*1000000 + 次*10000 + 补*100 + run number`）。

## 仓库 Secrets

| Secret | 内容 |
|---|---|
| `HARMONY_KEYSTORE_P12` | release keystore（base64） |
| `HARMONY_KEYSTORE_PASSWORD` | keystore 密码 |
| `HARMONY_KEY_ALIAS` | 证书别名 |
| `HARMONY_KEY_PASSWORD` | 私钥密码 |
| `HARMONY_CERTIFICATE_CER` | release 证书（base64） |
| `HARMONY_PROFILE_P7B` | 本应用（tech.zhongbei.prismreader）的 release profile（base64） |
| `AGC_CLIENT_ID` / `AGC_CLIENT_SECRET` / `AGC_APP_ID` | AGC API Client；不配则自动跳过 AGC 上传 |

profile 与包名、证书绑定，**不能复用播放器或其它应用的**。

## 首次接入

1. `git init` 并推到 GitHub（本机目录当前不是 git 仓库，CI 不会在本地跑）。
2. 配好上表 Secrets。
3. 打 `v1.0.0` 验构建与签名；通过后再打 `harmony-v1.0.0` 验 AGC 上传。
4. 更新说明放 `whatsnew/*.txt`，按**字符**算 ≤500（中文一个字算一个）。
5. 目前还没有 `whatsnew/`，发布前补 `whatsnew/zh-CN.txt`（可加 `en-US.txt`）；
   缺了不会失败，只是 AGC 的更新说明会是空的。

## 本地等价命令

```bash
./scripts/build.sh                       # 或 scripts/build-unsigned.sh，看各项目脚本
hvigorw assembleApp --mode project -p product=default   # CI 里打 .app 用的就是这条
```
