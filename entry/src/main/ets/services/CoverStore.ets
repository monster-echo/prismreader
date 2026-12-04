import { Colors } from '../common/Colors';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { common2D, drawing, text } from '@kit.ArkGraphics2D';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { pickPaletteColor, hexToRgb } from '../book/ColorUtil';

const TAG = 'PrismCover';
const COVER_W = 360;
const COVER_H = 510;
/** 文字封面的配色（按书名稳定挑选，同一本书每次生成的封面一致）。 */
const PALETTE: string[] = [
  Colors.blueDeep, Colors.slate600, Colors.teal, Colors.goldText, Colors.violetLight, Colors.rose, Colors.blue, Colors.slate700, Colors.cyan, Colors.rust
];

/**
 * 书封：EPUB 自带封面图 / PDF 首页 → 缩放后存成 JPEG；TXT 与没封面的 EPUB → 生成一张文字封面。
 * 统一落在 filesDir/covers/<bookId>.jpg，书架只认这个路径。
 */
export class CoverStore {
  static pathOf(ctx: common.Context, bookId: string): string {
    return `${ctx.filesDir}/covers/${bookId}.jpg`;
  }

  private static dirOf(ctx: common.Context): string {
    const dir = `${ctx.filesDir}/covers`;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (_e) {
      // ignore
    }
    return dir;
  }

  static exists(path: string): boolean {
    if (!path) return false;
    try {
      return fs.accessSync(path);
    } catch (_e) {
      return false;
    }
  }

  /** 把一张图片文件（沙盒路径）转成封面。 */
  static async fromImageFile(ctx: common.Context, bookId: string, srcPath: string): Promise<string> {
    let pm: image.PixelMap | null = null;
    try {
      const source = image.createImageSource(srcPath);
      const info = await source.getImageInfo();
      if (info.size.width <= 0 || info.size.height <= 0) return '';
      const scale = Math.min(1, (COVER_W * 1.5) / info.size.width);
      const opts: image.DecodingOptions = {
        desiredSize: { width: Math.max(1, Math.round(info.size.width * scale)), height: Math.max(1, Math.round(info.size.height * scale)) }
      };
      pm = await source.createPixelMap(opts);
      return await CoverStore.save(ctx, bookId, pm);
    } catch (e) {
      hilog.warn(0x0001, TAG, 'fromImageFile failed: %{public}s', e instanceof Error ? e.message : JSON.stringify(e));
      return '';
    } finally {
      if (pm) {
        try {
          pm.release();
        } catch (_e) {
          // ignore
        }
      }
    }
  }

  static async save(ctx: common.Context, bookId: string, pm: image.PixelMap): Promise<string> {
    CoverStore.dirOf(ctx);
    const packer = image.createImagePacker();
    const opts: image.PackingOption = { format: 'image/jpeg', quality: 86 };
    const data = await packer.packing(pm, opts);
    const path = CoverStore.pathOf(ctx, bookId);
    const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      fs.writeSync(file.fd, data);
    } finally {
      fs.closeSync(file.fd);
    }
    return path;
  }

  /** 生成一张文字封面：纯色渐变 + 三棱折光 + 书名 / 作者。 */
  static async generate(ctx: common.Context, bookId: string, title: string, author: string,
    formatLabel: string): Promise<string> {
    try {
      const base = pickPaletteColor(bookId + title, PALETTE);
      const rgb = hexToRgb(base);
      const opts: image.InitializationOptions = {
        size: { width: COVER_W, height: COVER_H },
        srcPixelFormat: image.PixelMapFormat.BGRA_8888,
        editable: true
      };
      const pm = image.createPixelMapSync(new ArrayBuffer(COVER_W * COVER_H * 4), opts);
      const canvas = new drawing.Canvas(pm);
      // 竖向渐变：逐行画细条
      const brush = new drawing.Brush();
      for (let y = 0; y < COVER_H; y++) {
        const t = y / COVER_H;
        const k = 1 - t * 0.55;
        const c: common2D.Color = {
          alpha: 255, red: Math.round(rgb[0] * k + 11 * (1 - k) * 0.4),
          green: Math.round(rgb[1] * k + 12 * (1 - k) * 0.4), blue: Math.round(rgb[2] * k + 16 * (1 - k) * 0.4)
        };
        brush.setColor(c);
        canvas.attachBrush(brush);
        canvas.drawRect(0, y, COVER_W, y + 1);
        canvas.detachBrush();
      }
      // 三棱折光角标（右下角）
      const prism = new drawing.Path();
      prism.moveTo(COVER_W - 92, COVER_H - 104);
      prism.lineTo(COVER_W - 46, COVER_H - 22);
      prism.lineTo(COVER_W - 138, COVER_H - 22);
      prism.close();
      const fill: common2D.Color = { alpha: 46, red: 255, green: 255, blue: 255 };
      brush.setColor(fill);
      canvas.attachBrush(brush);
      canvas.drawPath(prism);
      const bands: common2D.Color[] = [
        { alpha: 220, red: 0xFF, green: 0xD8, blue: 0x6A },
        { alpha: 220, red: 0xFF, green: 0x8F, blue: 0xAB },
        { alpha: 220, red: 0x7D, green: 0xF0, blue: 0xD4 },
        { alpha: 220, red: 0x9F, green: 0xC4, blue: 0xFF }
      ];
      for (let i = 0; i < bands.length; i++) {
        brush.setColor(bands[i]);
        canvas.drawRect(COVER_W - 30, COVER_H - 96 + i * 16, COVER_W - 18, COVER_H - 88 + i * 16);
      }
      canvas.detachBrush();
      // 书名 / 作者 / 格式
      const fc = text.FontCollection.getGlobalInstance();
      const paper: common2D.Color = { alpha: 255, red: 255, green: 255, blue: 255 };
      const titleStyle: text.TextStyle = { color: paper, fontSize: 40, fontWeight: text.FontWeight.W700, heightOnly: true, heightScale: 1.3, halfLeading: true };
      const titlePs: text.ParagraphStyle = { textStyle: titleStyle, maxLines: 4, align: text.TextAlign.START };
      const tb = new text.ParagraphBuilder(titlePs, fc);
      tb.pushStyle(titleStyle);
      tb.addText(title || '未命名');
      const tp = tb.build();
      tp.layoutSync(COVER_W - 64);
      tp.paint(canvas, 32, 64);
      if (author) {
        const authorStyle: text.TextStyle = { color: { alpha: 214, red: 255, green: 255, blue: 255 }, fontSize: 22, heightOnly: true, heightScale: 1.4, halfLeading: true };
        const ab = new text.ParagraphBuilder({ textStyle: authorStyle, maxLines: 2 }, fc);
        ab.pushStyle(authorStyle);
        ab.addText(author);
        const ap = ab.build();
        ap.layoutSync(COVER_W - 64);
        ap.paint(canvas, 32, Math.min(COVER_H - 132, 72 + tp.getHeight()));
      }
      const fmtStyle: text.TextStyle = { color: { alpha: 190, red: 255, green: 255, blue: 255 }, fontSize: 18, heightOnly: true, heightScale: 1.3, halfLeading: true };
      const fb = new text.ParagraphBuilder({ textStyle: fmtStyle, maxLines: 1 }, fc);
      fb.pushStyle(fmtStyle);
      fb.addText(`棱镜阅读器 · ${formatLabel}`);
      const fp = fb.build();
      fp.layoutSync(COVER_W - 64);
      fp.paint(canvas, 32, 26);
      const path = await CoverStore.save(ctx, bookId, pm);
      pm.release().catch((): void => {});
      return path;
    } catch (e) {
      hilog.warn(0x0001, TAG, 'generate failed: %{public}s', e instanceof Error ? e.message : JSON.stringify(e));
      return '';
    }
  }

  /** 确保某本书有封面文件：没有就按格式生成一张。 */
  static async ensure(ctx: common.Context, bookId: string, coverPath: string, title: string, author: string,
    formatLabel: string): Promise<string> {
    if (coverPath && CoverStore.exists(coverPath)) return coverPath;
    const path = CoverStore.pathOf(ctx, bookId);
    if (!CoverStore.exists(path)) {
      return await CoverStore.generate(ctx, bookId, title, author, formatLabel);
    }
    return path;
  }
}
