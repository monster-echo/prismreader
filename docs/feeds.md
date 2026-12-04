# 订阅源（RSS / Atom / OPML）实现说明

> 版本：1.2.0 · 2026-11-30 · 范围：RSS 2.0 / RSS 1.0 / Atom / JSON Feed 阅读，OPML 2.0 导入导出
> 不含：公众号批量订阅、内置推荐源、服务端抓取、账号同步

## 1. 用户路径

1. 书架顶部切到「订阅」→ 右上「＋」→ 添加订阅源；也可以填站点首页，应用会读 `<link rel="alternate">` 自动发现。
2. 源抓取成功后，文章进入列表；点开时按需抓正文、清洗网页、下载图片，转成阅读块。
3. 文章页复用阅读器的排版 / 翻页 / 主题 / 划线 / 搜索；顶部「原文」用系统浏览器打开。
4. 「＋」菜单还提供 OPML 导入 / 导出、管理订阅、全部标为已读。

## 2. 模块

| 文件 | 职责 | 是否纯逻辑 |
| :--- | :--- | :--- |
| `feeds/FeedModel.ts` | 领域类型、稳定 id、时间字段 | 是 |
| `feeds/FeedParser.ts` | RSS / Atom / JSON Feed、日期、相对地址、订阅发现 | 是 |
| `feeds/Opml.ts` | OPML 解析与生成 | 是 |
| `feeds/ArticleExtract.ts` | 网页正文提取、去导航/评论、懒加载图片补全 | 是 |
| `feeds/FeedFetcher.ets` | 条件请求、超时、大小上限、图片字节 | 否（NetworkKit） |
| `feeds/FeedStore.ets` | RDB、刷新、状态、正文缓存、图片、OPML 导入导出 | 否 |
| `feeds/FeedArticleSource.ets` | 单章 `TextBookSource`，把文章接进现有阅读器 | 否 |
| `feeds/FeedsView.ets` | 订阅列表、筛选、添加、源管理、OPML 入口 | 否 |

宿主测试：`tests/feeds.test.ts`（解析、OPML、正文提取、远程图片、公众号 DOM）。

## 3. 数据

```sql
feed(id, url, title, site_url, description, error, last_fetched_at,
     etag, last_modified, created_at, sort_order)
feed_item(id, feed_id, guid, title, author, link, published_at, summary,
          image_url, content_path, is_read, is_starred, fetched_at,
          position, progress)
```

- `feed_item.id` = `feedId + hash(guid | link | title)`，刷新时继承已读、收藏、进度与正文缓存。
- 每个源保留最近 200 篇；正文与图片只在第一次打开时抓，之后离线可读。
- 缓存位置：`filesDir/feeds/articles/<itemId>.json`、`filesDir/feeds/media/<itemId>/img-N.*`。

## 4. 网络策略

- 只用 HTTPS；`INTERNET` 权限已存在。
- 订阅请求带 `If-None-Match` / `If-Modified-Since`，304 视为成功。
- 单源上限 8MB，文章页 6MB，图片 8MB；每篇最多 12 张图、总计 12MB。
- 图片请求带 `Referer: 原文地址`（少数派等 CDN 会校验）。
- 失败保留旧文章与旧正文，只把错误写回 `feed.error`。

## 5. 刷新

- 进入订阅页：超过 30 分钟未更新则自动刷一次。
- 手动「刷新」：最多 3 个源并发。
- 不做后台定时：HarmonyOS 延迟任务最小间隔 2 小时且受使用频率管控，不适合当“实时推送”。后续可加 WorkScheduler + 通知，但必须向用户说明延迟。

## 6. 阅读器复用

`FeedArticleSource implements TextBookSource`：

- 单章，`sections = [标题]`，`toc = []`；
- `loadSection` 每次从缓存的块 JSON 复制，避免排版写偏移污染原文；
- `imagePath(src)` 返回沙盒绝对路径，`ReaderSession.warmImage` 通过 `TextBookSource.imagePath?` 解码；
- 划线 / 书签用 `feed:<itemId>` 作为 `book_id`，笔记页通过伪书元信息聚合，点回来自动进文章页；
- 听书入口在文章模式隐藏（TTS 仍绑定 BookRecord / BookLoader）。

## 7. 已知限制

- 只解析正文 HTML，不执行网页 JS；对强依赖 JS 渲染的站点可能提取失败，此时只能「原文」。
- 公众号文章依赖站点反爬策略；本版本不提供公众号批量订阅。
- 正文缓存不随 `pruneFeedItems` 清理旧文章而删除（只删源时清理），长时间使用后可在设置里清空订阅缓存（后续补）。
- 图片下载失败会丢弃该图，不阻塞文字。
- 订阅源列表不在 JSON 备份里（备份仍只含书 / 笔记 / 设置）；迁移订阅请用 OPML 导出。

## 8. 测试

```bash
./tests/run.sh     # 全部宿主测试
./scripts/build.sh # HAP 编译
```

编译后可在模拟器验证：添加 `https://sspai.com/feed` → 打开文章 → 翻页/图片 → 返回已读 → 导出 OPML → 再导入提示「已存在」。
