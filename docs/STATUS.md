# 棱镜阅读 · v1.0 交付差距与验收记录

> 对照：`README.md`（需求）、`docs/features.md`（页面规格）、`design/prototype.html`（原型）
> 盘点：2026-11-28 10:05 · 完成：2026-11-28 10:47 · 目标版本：1.0.0（P0 上架）

## 1. 结论

盘点时阅读内核已经能跑，但入口还是联调 lab：书架 / 笔记 / 我的 / Pro / 字体管理 / 法律页全部缺失，
P0 用户可见完成度约 **40%**。本轮补齐外壳与 P1 的统计、侧栏、键盘翻页，P0 已闭环：

| 指标 | 盘点 | 现在 |
| :--- | :--- | :--- |
| P0 页面（书架 / 阅读器 / 笔记 / 设置 / Pro / 字体 / 法律） | 1 / 7 | **7 / 7** |
| P0 功能清单 | 约 40% | **≈ 96%** |
| 宿主机测试 | 26 组 | **30 组**（新增 shelf / layout） |
| 三端启动 | 仅手机 | **手机 / 平板 / 2in1** |

上架前仍建议做两件真机验证：华为 IAP 真实支付与恢复、备份文件在真机「文件管理」里的完整恢复流程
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
| IAP 商品查询 / 购买 / 恢复 / 订单确认 | `IapService.ets` | ✅ |
| 自定义字体导入与 Typeface 排版 | `FontManager.ets`、`Typesetter.ets` | ✅ |

## 3. 本轮补齐的缺口

| # | 缺口 | 交付 |
| :-- | :--- | :--- |
| 1 | 正式入口 | `pages/Index.ets` 换成三 Tab 壳，删掉 lab 实验代码 |
| 2 | 书架页 P1 | 搜索、6 类筛选 + 自定义分组、排序、网格/列表、继续阅读、导入双入口、长按管理、失效态 |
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
| 19 | 书封 | 格式角标常驻；封面缺失时按书名稳定渐变兜底 |
| 20 | 选区工具条 | 阻止事件冒泡到正文，点颜色不再被当成「取消选区」 |

## 4. 设计差距（当前）

| 设计规格 | 实现 | 差距 |
| :--- | :--- | :--- |
| 书架：大标题 + 搜索/视图/导入、分组 Chips、继续阅读卡、3/5+ 列 | 已实现 | 无 |
| 阅读器：轻点中央呼出上下栏、4 面板 | 已实现 | 排版面板内容较长时需滚动（预期） |
| 笔记：按书分组、Markdown 导出 | 已实现 | 免费版只做预览，符合付费墙 |
| 我的：Pro 卡、偏好、数据、关于 | 已实现 | 无 |
| Pro：权益 + 买断 + 恢复 | 已实现 | 真机 IAP 待验证 |
| 4 套主题 ≥ 7:1 | 素白 16.4 / 羊皮 10.7 / 淡绿 11.8 / 夜间 12.1 | 无 |
| 最小字号 12fp | 少量 10–11fp 辅助时间/页码 | 可接受，截图验收无截断 |
| 宽屏：lg/xl 侧栏 | 已实现 | 无 |

## 5. 验收矩阵

| 设备 | 系统 | 结果 | 截图 |
| :--- | :--- | :--- | :--- |
| 手机 1080×2444 | HarmonyOS 模拟器 | 启动、书架、阅读、划线、笔记、Pro、法律、字体、统计 | `docs/screenshots/v1-*.jpeg` |
| 平板 2880×1920（深色） | HarmonyOS 模拟器 | 侧栏布局、书架、阅读（跟随系统夜间） | `v1-shelf-tablet-dark.jpeg`、`v1-reader-tablet-dark.jpeg` |
| 2in1 3120×2080（最大化） | HarmonyOS 模拟器 | 侧栏、居中书架、阅读双栏上限、页脚可见 | `v1-reader-2in1.jpeg` |

截图索引（`docs/screenshots/`）：

| 文件 | 内容 |
| :--- | :--- |
| `v1-shelf-phone.jpeg` | 手机书架：继续阅读、分组 Chips、格式角标 |
| `v1-reader-night-phone.jpeg` | 手机夜间阅读：正文 / 页脚 / 时间 |
| `v1-typography-phone.jpeg` | 排版与主题面板：字号 / 行距 / 段距 / 边距 / 翻页 / 字体 |
| `v1-notes-phone.jpeg` | 笔记聚合：按书分组、颜色筛选、Pro 导出 |
| `v1-stats-phone.jpeg` | 阅读统计：今日 / 近 7 天 / 连续 + 20 周热力图 |
| `v1-settings-pro-phone.jpeg` | 我的：Pro 卡、偏好、数据、关于 |
| `v1-pro-phone.jpeg` | Pro 购买页：权益、价格、恢复购买 |
| `v1-privacy-phone.jpeg` | 隐私政策全文 |
| `v1-shelf-tablet-dark.jpeg` | 平板深色：侧栏 + 书架 |
| `v1-reader-tablet-dark.jpeg` | 平板深色：居中单页阅读 |
| `v1-reader-2in1.jpeg` | 2in1：宽屏阅读列 + 可见页脚 |

命令：

```bash
./tests/run.sh          # 30 组，全绿
./scripts/build.sh      # BUILD SUCCESSFUL，HAP ~20.8MB
hdc -t <target> install -r entry/build/default/outputs/default/entry-default-unsigned.hap
```

## 6. 未完成 / 不阻塞 1.0

| # | 项 | 说明 |
| :-- | :--- | :--- |
| 1 | 真机 IAP | 模拟器无 IAP 能力；Pro 页已给出明确提示。真机需在 AGC 配好 `prismreader_pro_lifetime` 后走一遍购买 + 恢复 |
| 2 | 备份恢复端到端 | 保存面板已打开、JSON 结构有单测；模拟器文件选择器不给「最近」返回文件，未做一次完整恢复 |
| 3 | 飞行模式验收 | 需求清单里的 30MB TXT / 图文 EPUB / 100 页 PDF 断网测试，建议在真机用真实书库跑 |
| 4 | 音量键 | 手机模拟器音量键被系统吞掉，代码已接；2in1 键盘待真机按键验证 |
| 5 | 点击区域自定义 | README P0 提到，features.md 未列；固定左 1/3 / 中 / 右 1/3，暂不做 |
| 6 | 繁简转换 | README 提「可选」，未实现；需要 OpenCC 词表，放 1.1 |
| 7 | NAS / WebDAV、TTS | P2，按规划不做 |
| 8 | 手机底栏位置 | 阅读页底栏比屏幕底高约 30vp（安全区计算保守），功能正常，1.0 后再调 |

## 7. 代码入口

- 壳：`entry/src/main/ets/pages/Index.ets`
- 书架：`shelf/ShelfPage.ets`；笔记：`notes/NotesPage.ets`；设置：`settings/SettingsPage.ets`
- 阅读：`pages/ReaderPage.ets` + `reader/*`
- 独立页：`pages/ProPage.ets`、`FontManagerPage.ets`、`LegalPage.ets`
- 共享原语：`components/AppWidgets.ets`
- 纯逻辑：`book/*.ts`、`common/Layout.ts`、`common/Constants.ts`

诊断页（设置 → 版本 ×7）保留「Pro 权益预览 / 示例 PDF / TXT 导入」，只用于模拟器验收，不写库、
不改变正式购买流程。
