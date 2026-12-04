# 棱镜阅读器 · 交付与验收记录

> 对照：`README.md`（需求）、`docs/features.md`（页面规格）、`docs/feeds.md`（订阅实现）
> v1.0 盘点：2026-11-28 10:05 · 完成：2026-11-28 18:20 · 目标版本：1.1.0（内容分类 + 全局听书）
> v1.2 订阅：2026-11-30 · 目标版本：1.2.0（RSS / Atom / OPML）
> 审核反馈修复：2026-12-03 · 目标版本：1.2.0 · 详见 `docs/review-fix-2026-12-03.md`、`docs/IAP.md`

## 0. v1.2 订阅（2026-11-30）

**范围**：RSS 2.0 / RSS 1.0 / Atom / JSON Feed 阅读；OPML 2.0 导入导出；文章正文抓取、图片缓存、离线阅读；不含公众号批量订阅。

| 交付 | 证据 |
| :--- | :--- |
| 订阅解析（RSS / Atom / JSON / 日期 / 相对地址 / 站点自动发现） | `feeds/FeedParser.ts`、`tests/feeds.test.ts` |
| OPML 解析 / 生成 / 去重导入 | `feeds/Opml.ts`、`tests/feeds.test.ts` |
| 网页正文提取（去导航 / 评论 / 推荐、懒加载图片、正文容器识别） | `feeds/ArticleExtract.ts`、`tests/feeds.test.ts` |
| 条件抓取 / 超时 / 大小上限 / 图片 Referer | `feeds/FeedFetcher.ets` |
| RDB 表与刷新、已读 / 收藏 / 进度、正文与图片缓存、OPML 导入导出 | `feeds/FeedStore.ets`、`services/ReaderDatabase.ets` |
| 单章文章接入现有阅读器（排版 / 翻页 / 主题 / 划线 / 搜索） | `feeds/FeedArticleSource.ets`、`pages/ReaderPage.ets` |
| 书架「书 \| 订阅」分段、列表 / 添加 / 管理 / OPML 菜单 | `feeds/FeedsView.ets`、`shelf/ShelfPage.ets` |
| 文章笔记回流笔记页（伪书聚合，点击回文章） | `notes/NotesPage.ets`、`pages/Index.ets` |
| 隐私政策 / 首启文案同步联网与订阅缓存 | `pages/LegalPage.ets`、`components/PrivacyConsentDialog.ets` |

**验证**

| 项 | 结果 |
| :--- | :--- |
| 宿主测试 | **40 组全绿**（`./tests/run.sh`） |
| 编译 | `BUILD SUCCESSFUL`，debug HAP ≈ 4.4MB |
| 模拟器（1280×2832） | 添加 `https://sspai.com/feed`，10 篇入库；打开文章、翻页、图片、返回已读、进度恢复 |
| 离线 | 打开过的文章读缓存；图片落 `filesDir/feeds/media/<itemId>/` |
| OPML | 导出 265B 文件可在文件管理器看到；再导入提示「这些订阅都已经存在」 |
| 原文 | 文章顶栏「原文」成功拉起系统浏览器 |

截图（`docs/screenshots/`）：`v12-feeds-phone.jpeg`、`v12-article-bars-phone.jpeg`、`v12-article-image-phone.jpeg`、`v12-feeds-menu-phone.jpeg`。

**已知限制（不阻塞 v1.2）**

1. 文章听书入口隐藏：TTS 仍绑定 `BookRecord` / `BookLoader`，后续把 TTS 源抽象成 `TextBookSource` 再接。
2. 不做后台定时刷新：系统延迟任务最小 2 小时且受使用频率管控；当前为进入订阅页自动刷新 + 手动刷新。
3. 正文缓存不随「每源保留 200 篇」的裁剪而清理旧文件；移除源会清理。后续补「清空订阅缓存」。
4. 公众号仅保留「用户主动粘贴单篇」的扩展位，本版本未做；不做批量订阅。

---
> 五端设计审查：[../../docs/design-audit-5apps-2026-11-30.md](../../docs/design-audit-5apps-2026-11-30.md)

## 1. 结论

盘点时阅读内核已经能跑，但入口还是联调 lab：书架 / 笔记 / 我的 / Pro / 字体管理 / 法律页全部缺失，
P0 用户可见完成度约 **40%**。本轮补齐外壳与 P1 的统计、侧栏、键盘翻页，P0 已闭环：

| 指标 | 盘点 | 现在 |
| :--- | :--- | :--- |
| P0 页面（书架 / 阅读器 / 笔记 / 设置 / Pro / 字体 / 法律） | 1 / 7 | **7 / 7** |
| P0 功能清单 | 约 40% | **≈ 98%** |
| 宿主机测试 | 26 组 | **32 组**（新增 shelf / layout / speech / subjects） |
| 对比度门禁 | 无 | **37 / 37 通过**（另见 `contrast-audit.json`） |
| 三端启动 | 仅手机 | **手机 / 平板 / 2in1** |

上架前仍建议做两件真机验证：华为 IAP 真实支付与恢复（商品已创建，待随 1.2.0 提审）、备份文件在真机「文件管理」里的完整恢复流程
（模拟器不支持 IAP，文件选择器路径也受限）。

## 2. 盘点时已完成（阅读内核）

| 模块 | 证据 | 状态 |
| :--- | :--- | :--- |
| EPUB 解析（OPF / NCX / Nav / HTML / 图片） | `book/EpubParser.ts`、`EpubBook.ets`、`HtmlToBlocks.ts` | ✅ |
| TXT 智能分章 + 大文件分块 + GBK 探测 | `TxtBook.ets`、`TxtDetector.ts`，后台建索引 | ✅ |
| PDF 渲染 / 大纲 / 页码 / 搜索 / 双指缩放 / 切白边 / 夜间 | `PdfBook.ets`、`pdf/PdfContent.ets` | ✅ |
| 分页、锚点定位、进度映射 | `Paginator.ts` + 宿主机测试 | ✅ |
| 翻页模式 4 种、双页对开、4 套护眼主题、亮度 | `ReaderContent.ets`、`ReaderSheets.ets` | ✅ |
| 划线 / 批注 / 书签 / 全文搜索 / 选区把手 | `ReaderSession.ets`、`ReaderContent.ets` | ✅ |
| 本地库（RDB）、进度节流落盘、阅读时长 | `ReaderDatabase.ets`、`AppStore.ets` | ✅ |
| 导入器（多选 / 文件夹索引 / 哈希去重 / 封面 / TXT 索引） | `BookImporter.ets`、`CoverStore.ets` | ✅ |
| 备份 JSON 编解码与合并、Markdown 生成 | `BackupFormat.ts`、`NotesExport.ts` | ✅ |
| IAP 商品查询 / 购买 / 恢复 / 订单确认 | `IapService.ets`；AGC 商品 `prismreader_pro_lifetime` 已建，待随 1.2.0 提审 | ✅ |
| 自定义字体导入与 Typeface 排版 | `FontManager.ets`、`Typesetter.ets` | ✅ |

## 3. 本轮补齐的缺口

| # | 缺口 | 交付 |
| :-- | :--- | :--- |
| 1 | 正式入口 | `pages/Index.ets` 换成三 Tab 壳，删掉 lab 实验代码 |
| 2 | 书架页 P1 | 搜索、内容分类 / 在读 / 已读完 / 自定义分组、排序、网格/列表、继续阅读、导入双入口、长按管理、失效态 |
| 3 | 笔记页 P4 | 按书聚合、颜色/关键词筛选、点击跳原文、免费预览 + Pro 导出 `.md` |
| 4 | 设置页 P6 | 外观、双页、音量键、字体管理、备份导出/恢复预览、法律页、版本号 ×7 进诊断 |
| 5 | Pro 页 P7 | 权益、商店价、买断、恢复购买、模拟器「不支持内购」提示 |
| 6 | 字体管理 | 新增 `pages/FontManagerPage`：内置字体切换、TTF/OTF 导入、删除 |
| 7 | 隐私 / 用户协议 | 新增 `pages/LegalPage`，逐条对应真实行为 |
| 8 | 首启隐私弹窗 | 正式壳接入；同意后建库，拒绝退出 |
| 9 | 三 Tab / 宽屏侧栏 | 手机底部 Tab；lg/xl 左侧栏 + `contentMax` 居中；md 底部 Tab |
| 10 | Markdown 导出 | `NotesExportService` + 系统保存面板，文件名取书名 |
| 11 | 阅读统计 P5 | 今日 / 近 7 天 / 连续天数 + 20 周热力图（Pro） |
| 12 | 键盘翻页 | 方向键 / 空格 / PageUp/Down；PDF 同样走 `turnTick` |
| 13 | 音量键翻页 | `ReaderSettings.volumeKeys`，设置页可关；文本与 PDF 都接 |
| 14 | 设置持久化 | 修复 `JSON.stringify(@Trace)` 得到 `{}` 的 bug，隐私/主题/偏好不再每次重置 |
| 15 | 主题切换 | 换纸色同时换墨色；顶栏 / 底栏 / 页脚一起刷新 |
| 16 | 阅读器面板 | 自绘遮罩替代 `bindSheet`，修掉关闭后幽灵遮罩吞触摸；面板加左右留白 |
| 17 | 宽屏阅读 | 单页 760vp、对开 1200vp 上限并居中；对开单页自动居中；页脚用真实内容高度 |
| 18 | 断点 | 修复「1440vp 平板首次进入停在 sm」的滞回 bug |
| 19 | 书封 | 内容分类角标（未分类有兜底）；封面缺失时按书名稳定渐变兜底 |
| 20 | 选区工具条 | 阻止事件冒泡到正文，点颜色不再被当成「取消选区」 |
| 21 | 底部安全区 | Tab 栏重复加 `navBarVp`，系统手势区又是灰色，形成「白条 + 灰条」两层空白；去掉重复 padding，手势区改成 Tab 栏同色 |
| 22 | 图书内容分类 | `BookRecord.subjects` + 数据库迁移；EPUB `dc:subject`、PDF `subject/keywords` 自动解析；长按「编辑信息」可改书名/作者/分类；书架新增分类面板，格式筛选从 UI 移除 |
| 23 | 全局听书 | CoreSpeechKit 离线 TTS；退出阅读器 / 切后台继续；AVSession + 后台音频任务；音色选择、睡眠定时、迷你播放条、逐句高亮、自动翻页/下一章 |
| 24 | 阅读页底部安全区 | 页脚 `bottomY` 已减去 `navBarVp`，又加了一次 `padding bottom: navBarVp`；底栏同样重复。去掉重复的那一层，只保留系统手势区 |
| 25 | 颜色对比度门禁 | 37 组语义色对审计：正文 4.5:1、图标/控件 3:1；150 处 UI hex 收口到 `common/Colors.ts`（72 个语义色），hardcoded 归零。`scripts/audit-contrast.sh` 可重复跑 |
| 26 | Pro 页去说明化 | 删除「当前设备不支持内购，请在真机购买」「退款按应用市场规则」「支付由华为…」；不可用改为禁用按钮；恢复购买仅在可用时显示；权益只留图标 + 短标题 |
| 27 | 设置二级分区 | 设置首页拆成 外观 / 数据 / 关于，三个分区保留原功能；五个 App 统一 |
| 28 | 桌面阅读卡 | 2×2 卡片显示当前书、章节、进度；点击回到上次阅读；FormAbility + Preferences 快照 + `formProvider.updateForm` |

## 4. 设计差距（当前）

| 设计规格 | 实现 | 差距 |
| :--- | :--- | :--- |
| 书架：大标题 + 搜索/视图/导入、内容分类 Chips、继续阅读卡、3/5+ 列 | 已实现 | 无 |
| 阅读器：轻点中央呼出上下栏、4 面板 | 已实现 | 排版面板内容较长时需滚动（预期） |
| 笔记：按书分组、Markdown 导出 | 已实现 | 免费版只做预览，符合付费墙 |
| 我的：Pro 卡、偏好、数据、关于 | 已实现 | 无 |
| Pro：权益 + 买断 + 恢复 | 已实现 | 商品待随 1.2.0 提审，真机待验 |
| 4 套主题 ≥ 7:1 | 素白 16.4 / 羊皮 10.7 / 淡绿 11.8 / 夜间 12.1 | 无 |
| 最小字号 12fp | 少量 10–11fp 辅助时间/页码 | 可接受，截图验收无截断 |
| 宽屏：lg/xl 侧栏 | 已实现 | 无 |
| 听书：全局播放器 / 后台 / 锁屏 | 已实现迷你条、面板、AVSession、后台任务 | 系统 TTS 不提供语速/音调参数；音色下载与锁屏卡片需真机复核 |

## 5. 验收矩阵

| 设备 | 系统 | 结果 | 截图 |
| :--- | :--- | :--- | :--- |
| 手机 1080×2444 | HarmonyOS 模拟器 | 启动、书架、分类、编辑信息、阅读、听书面板、迷你条、后台续播、划线、笔记、Pro、法律、字体、统计 | `docs/screenshots/v1-*.jpeg` |
| 平板 2880×1920（深色） | HarmonyOS 模拟器 | 侧栏布局、书架、分类 Chips | `v1-shelf-category-tablet.jpeg` |
| 2in1 3120×2080（最大化） | HarmonyOS 模拟器 | 侧栏、居中书架、分类 Chips | `v1-shelf-2in1.jpeg` |

截图索引（`docs/screenshots/`）：

| 文件 | 内容 |
| :--- | :--- |
| `v1-privacy-consent.jpeg` | 首启隐私弹窗：3 图标行 + 政策链接 |
| `v1-shelf-phone.jpeg` | 手机书架：继续阅读、内容分类 Chips、内容分类角标 |
| `v1-category-phone.jpeg` | 内容分类面板：全部 / 未分类 / 分类计数 |
| `v1-meta-phone.jpeg` | 编辑书籍信息：书名 / 作者 / 内容分类 |
| `v1-tts-phone.jpeg` | 听书面板：播放、换音色、定时、逐句进度 |
| `v1-tts-mini-phone.jpeg` | 退出阅读器后的全局听书迷你条，后台继续 |
| `v1-reader-night-phone.jpeg` | 手机夜间阅读：正文 / 页脚 |
| `v1-selection-phone.jpeg` | 长按选区：4 色划线 / 批注 / 复制 / 搜索，工具条避开选中行 |
| `v1-typography-phone.jpeg` | 排版与主题面板：字号 / 行距 / 段距 / 边距 / 翻页 / 字体 |
| `v1-notes-phone.jpeg` | 笔记聚合：按书分组、颜色筛选、Pro 导出 |
| `v1-notes-empty-phone.jpeg` | 笔记空状态：图标 + 一句 + 一个动作，垂直居中 |
| `v1-notes-dark-phone.jpeg` | 深色笔记：选中「全部」为实心蓝 + 白字，不再是白底白字 |
| `v1-shelf-search-dark-phone.jpeg` | 深色搜索：输入框、占位、图标、边界都可辨 |
| `v1-shelf-dark-phone.jpeg` | 深色书架：内容分类 Chips / 选中态 |
| `v1-stats-phone.jpeg` | 阅读统计：今日 / 近 7 天 / 连续 + 20 周热力图 |
| `v1-settings-pro-phone.jpeg` | 我的：Pro 卡、偏好、数据、关于 |
| `v1-settings-hub-phone.jpeg` | 设置首页：外观 / 数据 / 关于 三个二级入口 |
| `v1-settings-appearance-phone.jpeg` | 外观二级分区：返回设置 + 阅读偏好 |
| `v1-pro-phone.jpeg` | Pro 购买页：权益、价格、恢复购买 |
| `v1-privacy-phone.jpeg` | 隐私政策全文 |
| `v1-shelf-category-tablet.jpeg` | 平板深色：侧栏 + 内容分类 Chips |
| `v1-shelf-2in1.jpeg` | 2in1：窗口化侧栏 + 内容分类 Chips |

命令：

```bash
./tests/run.sh          # 32 组，全绿
./scripts/build.sh      # BUILD SUCCESSFUL，HAP ~20.8MB
hdc -t <target> install -r entry/build/default/outputs/default/entry-default-unsigned.hap
```

## 6. 未完成 / 不阻塞 1.0

| # | 项 | 说明 |
| :-- | :--- | :--- |
| 1 | 真机 IAP | AGC 商品 `prismreader_pro_lifetime` 已创建（¥28 / 非消耗型 / CN，待随 1.2.0 提审）；模拟器无 IAP 能力，Pro 页已禁用购买并给出重试。真机需在商品生效后走一遍购买 + 恢复 |
| 2 | 备份恢复端到端 | 保存面板已打开、JSON 结构有单测；模拟器文件选择器不给「最近」返回文件，未做一次完整恢复 |
| 3 | 飞行模式验收 | 需求清单里的 30MB TXT / 图文 EPUB / 100 页 PDF 断网测试，建议在真机用真实书库跑 |
| 4 | 音量键 | 手机模拟器音量键被系统吞掉，代码已接；2in1 键盘待真机按键验证 |
| 5 | 点击区域自定义 | README P0 提到，features.md 未列；固定左 1/3 / 中 / 右 1/3，暂不做 |
| 6 | 繁简转换 | ~~未实现~~ 2026-11-29 已实现：OpenCC 字表 + 排版面板开关（原文/转简体/转繁体），目录与搜索同步 |
| 7 | NAS / WebDAV | P2，按规划不做 |
| 8 | 听书真机复核 | 后台续播已在模拟器验证，音色下载会拉起系统语言包弹窗；完整下载、锁屏媒体卡片、蓝牙耳机按键需真机；系统 TTS 无公开语速/音调参数 |
| 9 | 阅读页底栏位置 | 已与书架 Tab 栏统一：底部只保留系统手势区，不再叠一层 `navBarVp` |

## 7. 代码入口

- 壳：`entry/src/main/ets/pages/Index.ets`
- 书架：`shelf/ShelfPage.ets`；笔记：`notes/NotesPage.ets`；设置：`settings/SettingsPage.ets`
- 阅读：`pages/ReaderPage.ets` + `reader/*`
- 独立页：`pages/ProPage.ets`、`FontManagerPage.ets`、`LegalPage.ets`
- 共享原语：`components/AppWidgets.ets`
- 纯逻辑：`book/*.ts`、`common/Layout.ts`、`common/Constants.ts`

诊断页（设置 → 版本 ×7）保留「Pro 权益预览 / 示例 PDF / TXT 导入」，只用于模拟器验收，不写库、
不改变正式购买流程。


## 8. UI 精修（设计反馈落地）

按「图/动画优先、精简重复入口、标准间距、去 AI 味、原生优先」五条重新过了一遍界面：

| 原则 | 具体改动 |
| :--- | :--- |
| 图 / 动画优先 | 首启隐私从 3 段法务文本改成「锁 / 文件夹 / Wi-Fi」3 行图标 + 一句话，弹窗 180ms 淡入缩放；导入中用骨架封面 + 原生 Loading 代替「正在解析 N 本」；空状态只留图标 + 一句 + 一个动作 |
| 精简重复入口 | 删除阅读页页脚时钟（系统状态栏已有）、设置页「累计时长」、侧栏「基础版·无广告」、笔记每本书的重复条数、阅读页标题点击进目录（底部「目录」已足够） |
| 标准间距 | 页面左右 16；卡片内边距 16、圆角 12；分区标题 24/8；主按钮 44、列表行 52；表格/开关行统一 16 边距；触控点从 28/38/40 提到 34/44 |
| 去 AI 味 | 隐私文案从约 170 字压到 3 行；空状态、统计 Pro、字体说明、Pro 权益描述全部改短；删除「纯本地阅读 · 无账号 · 无广告」这类营销尾注 |
| 原生优先 | 书架 / 笔记搜索改用原生 `Search`；开关、滑杆、菜单、系统保存面板、Loading、SymbolGlyph、`promptAction` 全部原生；自绘只保留三端切换的壳、阅读器纸张层与选区工具条（系统 Sheet 关闭后幽灵遮罩的问题已记录） |
| 顺带修掉 | 继续阅读卡与网格进度不一致（`@Builder` 值捕获，进度停在 0%）；视图切换图标不刷新；空状态原来贴顶，现在在剩余区域居中；Tab 栏 / 阅读页页脚 / 阅读页底栏的底部安全区都只留一层 |

对应截图：`v1-privacy-consent.jpeg`、`v1-selection-phone.jpeg`、`v1-shelf-phone.jpeg`。

- 书架筛选从「文件格式」换成「内容分类」：格式是导入时才关心的信息，读者找书时关心的是历史/技术/文学。
  EPUB 读 `dc:subject`，PDF 读 `subject + keywords`；TXT 或缺失时归入「未分类」，长按书籍可补。
- 听书是全局播放器，不是阅读页的附属面板：退出阅读器后书架底部保留迷你条，切后台继续，
  系统媒体会话把书名 / 章节 / 当前句送到锁屏和控制中心。
- 朗读只保留真正影响听感的控制：播放、上一章/下一章、音色、定时。没有为了「功能多」塞语速/音调，
  因为 CoreSpeechKit 当前不提供这两个参数。

- 音色列表区分「已安装 / 需下载」：未安装的凌飞哲带 ↓，点击由系统弹窗下载语言包，完成后自动切过去；
  下载取消或失败不会卡住当前播放。

## 9. 发布物收口（2026-11-29）

| 项 | 处理 |
| :--- | :--- |
| Pro 权益存储 | 从 `ReaderSettings.proTier` 拆到独立 `ProLicense`（Preferences `pro_licensed` / `pro_product`），只由 `IapService` 购买 / 恢复后写入；设置里不再存在任何可改权益的字段 |
| 诊断页 | 「Pro 权益预览」与「示例 PDF / TXT」按钮删除；入口由 `BuildProfile.DEBUG` 门控，release 包连点版本号无响应 |
| 测试素材 | 删除 `rawfile/devtest`（16MB 思源黑体 + 3 个样本）；HAP 由 20.8MB → 3.5MB，PDF 自检在无样本时显式「跳过」 |
| 价格展示 | Pro 页 / 我的 / 笔记 / 阅读页 toast / 用户协议不再出现写死 ¥28；只有商店 `fromStore=true` 时显示本地化价格 |
| 翻页命名 | 「仿真」改为「翻转」：实现是平面透视翻转，不冒充书页卷曲 |
| 繁简转换 | `book/Variant.ts` + `services/VariantService.ets`，字表随包（t2s 59KB / s2t 277KB），等长映射保证书签偏移不漂 |
| PDF 首屏 | >2MB 文件先出 360px 预览、下一帧补清晰度；22MB 扫描件实测 1 秒内出图 |

## 10. 上架前颜色对比度门禁

`app-release-audit-skill` 是一个可复用的上架前审核 skill，已安装到
`~/.agents/skills/app-release-audit-skill`（同时安装到 Claude / Copilot / Gemini 的 skills 目录）。

它的边界：

- 正文 4.5:1；大字号正文 3:1；图标、控件边界、状态指示 3:1。
- **控件文字仍是文字**：普通字号 4.5:1；只有真正的大字号控件文字才按 3:1。
- “控件文字对比度小于 3”是反的：低于 3 是失败，不是目标；控件**文字**普通字号仍需 4.5。
- 除文字色对外，必须审计 **状态填充**：选中 Chip、实心按钮、徽标；白字 + `text_primary` 底在深色下就是白底白字。
- `#AARRGGBB` 透明度会先合成到实际背景，再计算；渐变取最差 stop。
- 硬编码 hex 会单独列出；它们绕过 token 审计，需要人工确认或收口。

本项目运行：

```bash
./scripts/audit-contrast.sh
# 或
python3 ~/.agents/skills/app-release-audit-skill/scripts/contrast_audit.py . \
  --config contrast-audit.json --out audit
```

当前结果：**37 / 37 通过**，hardcoded **0**。运行时 hex 已收口到 `entry/src/main/ets/common/Colors.ts`（72 个语义色）；`design/prototype.html` 作为设计原型排除，不计入运行时。
报告在 `audit/contrast-report.md`（已加入 `.gitignore`，不提交）。

修复记录：

- Pro 页副标题 `#DCE6FA` → `#F1F5FF`（蓝色渐变上 4.12 → 4.74）。
- Pro 购买按钮金色渐变 `#B07E1E` → `#7C4A08`，白色小字从 3.59 → 4.73；图标仍 ≥3:1。
- 阅读器暖纸主题强调色 `#2563EB` → `#1D4ED8`（`4.39 → 5.69`），链接/面板按钮不再擦边。
- 深色笔记的「全部」选中态原来用 `text_primary` 当底 + 白字 → **1.1:1**，改为 `accent_solid`（6.7:1）。
- 深色浅色实心按钮：`accent_blue` / `accent_gold` 上的白字为 3.68 / 3.19，新增 `accent_solid`、`accent_gold_solid` 专供填充，图标/链接仍用亮色。
- 深色搜索框补齐 `fontColor / placeholderColor / searchIcon / caretStyle / border`，字段边界用 `field_border` 达到 3:1。

为什么每个 app 都会遇到：颜色是按视觉层级挑的，但对比度是最终合成结果；
同一个 token 在白底、灰底、卡片、渐变、图片、深色模式上的比值不同。开发阶段看截图，
没有把「语义色对」变成 CI 门禁，问题就会在上架前集中暴露。这个 skill 把审计变成命令，
但图片/模糊/原生控件仍要人工抽样。
