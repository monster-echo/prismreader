import { image } from '@kit.ImageKit';
import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import prismNative from 'libprismreader.so';
import { AppConstants } from '../common/Constants';
import { DiagItem } from '../common/Types';
import { NavHeaderBar } from '../components/NavHeaderBar';
import { PageShell } from '../components/PageShell';
import { AppStore } from '../services/AppStore';
import { BookFiles, BookImporter } from '../services/BookImporter';
import { FontManager, FontOption } from '../services/FontManager';
import { EpubBook } from '../book/EpubBook';
import { IapService } from '../services/IapService';
import { TxtBook } from '../book/TxtBook';
import { PdfBook } from '../book/PdfBook';
import { htmlToBlocks } from '../book/HtmlToBlocks';
import { LaidBlockLike, PageModel, paginate } from '../book/Paginator';
import { SectionContent, flattenBlocks } from '../book/Blocks';
import { formatBytes } from '../book/Model';
import { ChapterLayout, LaidBlock, Typography, Typesetter } from '../reader/Typesetter';
import { PageRenderer } from '../reader/PageRenderer';


const TAG = 'PrismDiag';

const SAMPLE_HTML = `<html><body><section><h1>第三章 · 优秀设计的克制之道</h1>
<p>当一件工具足够尊重使用者的注意力时，它本身的界面就会自然退居幕后。对于电子书阅读器而言，纸张般的阅读节奏与清晰的字距行距，远比花哨的推荐流更重要。</p>
<p>好的本地阅读体验应当完全由读者掌控：<strong>你的书库保存在本机</strong>，你的批注随时可以导出为纯文本 Markdown，不需要依赖任何云端账户。</p>
<blockquote><p>好的工具应当退居幕后，让文字本身成为主角。</p></blockquote>
<p>轻点屏幕中央可以随时收起或呼出工具栏。切换到深空夜间主题后，界面采用低眩光冷灰文字配深蓝黑底色，彻底避免关灯阅读时的纯白光晕刺眼问题。</p></section></body></html>`;

const SAMPLE_TXT = `山谷来信
作者：棱镜阅读自检

第一章 山谷来信
山谷里的风从北面吹来。
"你还记得那座图书馆吗？"她忽然问。

第二章 旧图书馆
图书馆的木门吱呀一声开了。

第三章 三棱镜
光从三角形的玻璃里散成一束彩虹。
`;

function errText(e: Object): string {
  return e instanceof Error ? e.message : JSON.stringify(e);
}

/**
 * 诊断页：用真实的排版 / 解析模块逐项自检，给出每项耗时与结论。
 * 入口在「我的 → 关于 → 版本号」连点 7 次；报告可导出成文本文件。
 */
@Entry
@ComponentV2
struct DiagnosticsPage {
  @Local store: AppStore = AppStore.getInstance();
  @Local items: DiagItem[] = [];
  @Local running: boolean = false;
  @Local preview: image.PixelMap | null = null;

  onBackPress(): boolean {
    this.getUIContext().getRouter().back();
    return true;
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private push(name: string, ok: boolean, detail: string, ms: number): void {
    const item: DiagItem = { name: name, ok: ok, detail: detail, ms: ms };
    this.items.push(item);
    hilog.info(0x0001, TAG, '%{public}s | ok=%{public}s | %{public}dms | %{public}s', name, `${ok}`, ms, detail);
  }

  private async check(name: string, fn: () => Promise<string>): Promise<void> {
    const t0 = Date.now();
    try {
      const detail = await fn();
      this.push(name, true, detail, Date.now() - t0);
    } catch (e) {
      this.push(name, false, errText(e), Date.now() - t0);
    }
  }

  private dirSize(dir: string): number {
    let total = 0;
    try {
      if (!fs.accessSync(dir)) return 0;
      const names = fs.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        const child = `${dir}/${names[i]}`;
        const st = fs.statSync(child);
        total += st.isDirectory() ? this.dirSize(child) : st.size;
      }
    } catch (_e) {
      return 0;
    }
    return total;
  }

  private copyRaw(name: string, dest: string): boolean {
    try {
      const raw = this.ctx().resourceManager.getRawFileContentSync(name);
      BookFiles.ensureDir(dest.substring(0, dest.lastIndexOf('/')));
      const file = fs.openSync(dest, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, raw.buffer);
      } finally {
        fs.closeSync(file.fd);
      }
      return true;
    } catch (_e) {
      return false;
    }
  }

  /** 联调用：把随包的 PDF / TXT 样本导入书架，验证三种格式的真实链路。 */
  private async importSample(name: string): Promise<void> {
    const ctx = this.ctx();
    try {
      const dir = `${ctx.cacheDir}/devtest`;
      BookFiles.ensureDir(dir);
      const path = `${dir}/${name}`;
      if (!fs.accessSync(path)) {
        const raw = ctx.resourceManager.getRawFileContentSync(`devtest/${name}`);
        const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        try {
          fs.writeSync(file.fd, raw.buffer);
        } finally {
          fs.closeSync(file.fd);
        }
      }
      const id = await BookImporter.importAndLocate(ctx, this.store, `file://${path}`);
      this.push('导入 ' + name, !!id, id ? '已加入书架' : '导入失败', 0);
    } catch (e) {
      this.push('导入 ' + name, false, errText(e), 0);
    }
  }

  private async runAll(): Promise<void> {
    if (this.running) return;
    this.running = true;
    this.items = [];
    const ctx = this.ctx();
    const d = this.getUIContext().vp2px(10) / 10;

    await this.check('排版引擎（RosenText）', async (): Promise<string> => {
      const r = htmlToBlocks(SAMPLE_HTML, '');
      const flat = flattenBlocks(r.blocks);
      const section: SectionContent = { index: 0, title: '自检', blocks: r.blocks, textLength: flat.length };
      const typesetter = new Typesetter();
      const typo: Typography = {
        fontPx: 18 * d, lineScale: 1.7, paraGapPx: 8 * d, indent: true, justify: true,
        fontFamily: '', ink: '#1A1D24', sub: '#525B6B'
      };
      const width = Math.round(340 * d);
      const height = Math.round(420 * d);
      // 内容区 = 视口 − 页边距（左右 20vp，上下 14vp），与阅读页同一套算法
      const innerW = width - 2 * Math.round(20 * d);
      const innerH = height - 2 * Math.round(14 * d);
      const t0 = Date.now();
      const layout: ChapterLayout = await typesetter.layout(section, typo, innerW, innerH, null);
      const laid: LaidBlockLike[] = [];
      let lines = 0;
      for (let i = 0; i < layout.blocks.length; i++) {
        const b: LaidBlock = layout.blocks[i];
        lines += b.lines.length;
        const like: LaidBlockLike = {
          index: i, kind: b.kind, role: b.role, top: b.top, height: b.height, lines: b.lines,
          blockStart: b.blockStart, blockLength: b.blockLength
        };
        laid.push(like);
      }
      const pages: PageModel[] = paginate(laid, { pageHeight: innerH, continuous: false });
      const t1 = Date.now();
      const pm = PageRenderer.render(layout, pages[0], innerW, innerH, Math.round(20 * d), Math.round(14 * d), '#F4ECD8', '#DFD1B4', [],
        (_src: string): image.PixelMap | null => null);
      const t2 = Date.now();
      // 与阅读页同一套坐标：内容区 = 视口 − 页边距，命中测试传的是不含页边距的内容区坐标
      const hit = PageRenderer.hitTest(layout, pages[0], 30 * d, 40 * d - Math.round(14 * d), Math.round(20 * d));
      const old = this.preview;
      this.preview = pm;
      if (old) {
        old.release().catch((): void => {});
      }
      if (pages.length < 1 || hit < 0) {
        throw new Error(`分页 / 命中异常：pages=${pages.length} hit=${hit}`);
      }
      return `${r.blocks.length} 块 ${lines} 行 ${pages.length} 页；排版 ${t1 - t0}ms，绘制 ${t2 - t1}ms，命中偏移 ${hit}`;
    });

    await this.check('EPUB 解压与解析', async (): Promise<string> => {
      const zipPath = BookFiles.localPathFor(ctx, AppConstants.GUIDE_BOOK_ID, 'epub');
      if (!fs.accessSync(zipPath)) {
        if (!this.copyRaw(AppConstants.GUIDE_BOOK_RAWFILE, zipPath)) {
          throw new Error('内置指南 rawfile 缺失');
        }
      }
      const book = await EpubBook.open(zipPath, BookFiles.epubWorkDir(ctx, AppConstants.GUIDE_BOOK_ID));
      if (!book) throw new Error('EpubBook.open 返回 null');
      const section = await book.loadSection(0);
      return `《${book.info.title}》${book.sections.length} 章，目录 ${book.toc.length} 条，首章 ${section.blocks.length} 块，封面 ${book.coverPath ? '有' : '无'}`;
    });

    await this.check('TXT 分章（taskpool）', async (): Promise<string> => {
      const path = `${ctx.cacheDir}/diag_sample.txt`;
      const indexPath = `${ctx.cacheDir}/diag_sample.json`;
      const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      fs.writeSync(file.fd, SAMPLE_TXT);
      fs.closeSync(file.fd);
      const res = await TxtBook.buildIndex(path, indexPath);
      if (!res || !res.ok) throw new Error(`建索引失败：${res ? res.error : 'null'}`);
      const book = TxtBook.open(res.path, fs.readTextSync(indexPath), '山谷来信', '');
      if (!book) throw new Error('TxtBook.open 返回 null');
      // 先读章节再清理：章节是按字节范围从原文件里现读的
      const section = await book.loadSection(1);
      BookFiles.unlink(path);
      BookFiles.unlink(indexPath);
      if (res.chapters < 3) throw new Error(`只识别出 ${res.chapters} 章`);
      return `编码 ${res.encoding}，${res.chapters} 章，首章 ${section.blocks.length} 块`;
    });

    await this.check('PDF Kit 渲染与大纲', async (): Promise<string> => {
      const path = `${ctx.cacheDir}/diag_sample.pdf`;
      if (!this.copyRaw('devtest/sample.pdf', path)) {
        BookFiles.unlink(path);
        return '跳过：正式包不随带测试 PDF';
      }
      const opened = PdfBook.open(path, '');
      if (!opened.book) throw new Error(opened.error || '打开失败');
      const t0 = Date.now();
      const pm = opened.book.render(0, 595, 842, null);
      const ms = Date.now() - t0;
      const info = pm ? pm.getImageInfoSync() : null;
      if (pm) {
        pm.release().catch((): void => {});
      }
      const outline = opened.book.outline.length;
      const pages = opened.book.pageCount;
      opened.book.release();
      BookFiles.unlink(path);
      return `${pages} 页，${outline} 条大纲，首页渲染 ${ms}ms → ${info ? `${info.size.width}×${info.size.height}` : 'null'}`;
    });

    await this.check('授权目录列举（native）', async (): Promise<string> => {
      const file = await fs.open(ctx.cacheDir, fs.OpenMode.READ_ONLY);
      let names: string[] | null = null;
      try {
        names = prismNative.listDirectoryFd(file.fd);
      } finally {
        fs.closeSync(file.fd);
      }
      if (names === null) throw new Error('listDirectoryFd 返回 null');
      return `cacheDir 下 ${names.length} 项`;
    });

    await this.check('字体清单', async (): Promise<string> => {
      const opts = await FontManager.builtinOptions();
      const names: string[] = [];
      for (let i = 0; i < opts.length; i++) {
        names.push(opts[i].name);
      }
      return names.join(' / ');
    });

    await this.check('本地数据库', async (): Promise<string> => {
      return `${this.store.books.length} 本书，${this.store.annotations.length} 条划线批注，` +
        `${this.store.groups.length} 个分组，${this.store.readStats.length} 天阅读记录`;
    });

    await this.check('存储占用', async (): Promise<string> => {
      const books = this.dirSize(BookFiles.booksDir(ctx));
      const covers = this.dirSize(`${ctx.filesDir}/covers`);
      const cache = this.dirSize(`${ctx.cacheDir}/epub`) + this.dirSize(`${ctx.cacheDir}/txt`) +
        this.dirSize(`${ctx.cacheDir}/src`);
      return `书籍副本 ${formatBytes(books)}，封面 ${formatBytes(covers)}，缓存 ${formatBytes(cache)}`;
    });

    this.running = false;
  }

  private async exportReport(): Promise<void> {
    const lines: string[] = [`棱镜阅读 诊断报告 ${new Date().toISOString()}`];
    for (let i = 0; i < this.items.length; i++) {
      const it = this.items[i];
      lines.push(`[${it.ok ? '通过' : '失败'}] ${it.name} (${it.ms}ms) ${it.detail}`);
    }
    try {
      const saver = new picker.DocumentViewPicker(this.ctx());
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = ['PrismReader_诊断报告.txt'];
      const saved = await saver.save(options);
      const uri = saved && saved.length > 0 ? saved[0] : '';
      if (!uri) return;
      const file = await fs.open(uri, fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      try {
        await fs.write(file.fd, lines.join('\n'));
      } finally {
        fs.closeSync(file.fd);
      }
      this.getUIContext().getPromptAction().showToast({ message: '诊断报告已导出' });
    } catch (_e) {
      // 用户取消保存
    }
  }

  @Builder
  row(item: DiagItem) {
    Row({ space: 10 }) {
      Text(item.ok ? '✓' : '✗')
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(item.ok ? $r('app.color.success') : $r('app.color.danger'))
        .width(20)
      Column({ space: 3 }) {
        Row({ space: 8 }) {
          Text(item.name)
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
          Blank()
          Text(`${item.ms} ms`)
            .fontSize(11)
            .fontColor($r('app.color.text_muted'))
            .fontFeature('"tnum" on')
        }
        .width('100%')
        Text(item.detail)
          .fontSize(12)
          .lineHeight(17)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .alignItems(VerticalAlign.Top)
  }

  build() {
    Column() {
      NavHeaderBar({
        title: '诊断与自检',
        subtitle: '用真实的排版与解析模块逐项验证',
        onBack: () => this.getUIContext().getRouter().back()
      })
      PageShell({ maxWidth: 760 }) {
        Scroll() {
          Column({ space: 14 }) {
            Text('这里跑的是阅读器真正在用的模块：系统排版引擎、EPUB / TXT / PDF 解析、授权目录列举。' +
              '全部通过说明这台设备上的阅读能力正常；哪一项失败，把报告发给我们就能快速定位。')
              .fontSize(12)
              .lineHeight(18)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
            Row({ space: 12 }) {
              Button(this.running ? '自检中…' : (this.items.length > 0 ? '重新自检' : '开始自检'))
                .layoutWeight(1)
                .height(42)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(Color.White)
                .backgroundColor($r('app.color.accent_blue'))
                .borderRadius(10)
                .enabled(!this.running)
                .onClick(() => {
                  this.runAll().catch((e: Error): void => {
                    this.running = false;
                    this.push('自检中断', false, e.message, 0);
                  });
                })
              Button('导出报告')
                .layoutWeight(1)
                .height(42)
                .fontSize(14)
                .fontColor($r('app.color.text_primary'))
                .backgroundColor($r('app.color.bg_elevated'))
                .borderRadius(10)
                .border({ width: 0.8, color: $r('app.color.border_subtle') })
                .enabled(this.items.length > 0 && !this.running)
                .onClick(() => {
                  this.exportReport().catch((): void => {});
                })
            }
            .width('100%')
            if (this.running) {
              Row({ space: 10 }) {
                LoadingProgress()
                  .width(24)
                  .height(24)
                  .color($r('app.color.accent_blue'))
                Text('正在逐项自检…')
                  .fontSize(13)
                  .fontColor($r('app.color.text_secondary'))
              }
              .width('100%')
              .padding(14)
              .borderRadius(12)
              .backgroundColor($r('app.color.bg_elevated'))
            }
            if (this.preview) {
              Column() {
                Image(this.preview)
                  .width('100%')
                  .aspectRatio(340 / 420)
                  .objectFit(ImageFit.Contain)
                  .borderRadius(10)
                  .border({ width: 0.8, color: $r('app.color.border_subtle') })
                Text('排版引擎输出（羊皮纸主题，18vp 字号，1.7 倍行距）')
                  .fontSize(11)
                  .fontColor($r('app.color.text_muted'))
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
            }
            Column({ space: 8 }) {
              if (!IapService.isSupported()) {
                Row() {
                  Column({ space: 2 }) {
                    Text('Pro 权益预览')
                      .fontSize(13)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.text_primary'))
                    Text('模拟器不支持内购；仅本次运行生效，不写库')
                      .fontSize(11)
                      .fontColor($r('app.color.text_muted'))
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  Button(this.store.isPro ? '退出' : '预览')
                    .height(34)
                    .fontSize(13)
                    .fontColor(this.store.isPro ? $r('app.color.danger') : $r('app.color.accent_blue'))
                    .backgroundColor($r('app.color.bg_primary'))
                    .borderRadius(8)
                    .onClick((): void => {
                      this.store.settings.proTier = this.store.isPro ? 'free' : 'pro';
                    })
                }
                .width('100%')
                .padding(12)
                .borderRadius(10)
                .backgroundColor($r('app.color.bg_secondary'))
                .border({ width: 0.8, color: $r('app.color.border_subtle') })
              }
              Row({ space: 8 }) {
                Button('示例 PDF').height(34).fontSize(12)
                  .fontColor($r('app.color.accent_blue'))
                  .backgroundColor($r('app.color.bg_primary'))
                  .borderRadius(8)
                  .onClick((): void => {
                    this.importSample('sample.pdf');
                  })
                Button('示例 TXT').height(34).fontSize(12)
                  .fontColor($r('app.color.accent_blue'))
                  .backgroundColor($r('app.color.bg_primary'))
                  .borderRadius(8)
                  .onClick((): void => {
                    this.importSample('sample_utf8.txt');
                  })
                Button('示例 TXT（GBK）').height(34).fontSize(12)
                  .fontColor($r('app.color.accent_blue'))
                  .backgroundColor($r('app.color.bg_primary'))
                  .borderRadius(8)
                  .onClick((): void => {
                    this.importSample('sample_gbk.txt');
                  })
              }
              .width('100%')
              if (this.items.length === 0 && !this.running) {
                Text('还没有跑过自检')
                  .fontSize(13)
                  .fontColor($r('app.color.text_muted'))
                  .width('100%')
                  .padding(14)
              }
              ForEach(this.items, (item: DiagItem, i: number) => {
                if (i > 0) {
                  Divider().color($r('app.color.divider')).margin({ left: 44, right: 14 })
                }
                this.row(item)
              }, (item: DiagItem, i: number): string => `${i}_${item.name}`)
            }
            .width('100%')
            .borderRadius(12)
            .backgroundColor($r('app.color.bg_elevated'))
            .border({ width: 0.8, color: $r('app.color.border_subtle') })
            Blank().height(24)
          }
          .padding({ left: 16, right: 16, top: 14, bottom: 24 })
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .height('100%')
        .align(Alignment.TopStart)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.bg_primary'))
  }
}
