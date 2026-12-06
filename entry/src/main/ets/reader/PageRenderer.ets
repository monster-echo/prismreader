import { image } from '@kit.ImageKit';
import { common2D, drawing, text } from '@kit.ArkGraphics2D';
import { ImageBlock, TextBlock } from '../book/Blocks';
import { PageModel } from '../book/Paginator';
import { hexToRgb } from '../book/ColorUtil';
import { ChapterLayout, LaidBlock } from './Typesetter';
import { ReaderThemes } from './ReaderThemes';

/**
 * 页面渲染：把分页结果画成一张位图（PixelMap）。
 *
 * 每页的位图只包含正文区域（纸色底 + 划线底色 + 文字 / 图片 / 分隔线），
 * 上下工具栏、选区、把手都由上层组件叠加，这样翻页时只交换位图，不必重排文字。
 */
export interface MarkSpec {
  /** 章内扁平偏移 [start, end) */
  start: number;
  end: number;
  /** #RRGGBB */
  color: string;
  /** 0~255 */
  alpha: number;
}

/** 流式坐标里的矩形（px，x 已含左边距） */
export interface FlowRect {
  left: number;
  top: number;
  right: number;
  bottom: number;
}

function rc(l: number, t: number, r: number, b: number): common2D.Rect {
  const out: common2D.Rect = { left: l, top: t, right: r, bottom: b };
  return out;
}

function colorOf(hex: string, alpha: number): common2D.Color {
  const rgb = hexToRgb(hex);
  const c: common2D.Color = { alpha: Math.max(0, Math.min(255, Math.round(alpha))), red: rgb[0], green: rgb[1], blue: rgb[2] };
  return c;
}

const EPS = 0.6;

export class PageRenderer {
  /** 页内容区里一页的位图。resolveImage 取不到图时画占位块。 */
  static render(layout: ChapterLayout, page: PageModel, width: number, height: number, marginLeft: number,
    marginTop: number, paper: string, lineColor: string, marks: MarkSpec[],
    resolveImage: (src: string) => image.PixelMap | null,
    footerText: string = '', footerH: number = 0, footerColor: string = '',
    footerFontPx: number = 0, footerRightAlign: boolean = false): image.PixelMap {
    const w = Math.max(1, Math.round(width));
    const h = Math.max(1, Math.round(height));
    const opts: image.InitializationOptions = {
      size: { width: w, height: h },
      srcPixelFormat: image.PixelMapFormat.BGRA_8888,
      editable: true
    };
    const pm = image.createPixelMapSync(new ArrayBuffer(w * h * 4), opts);
    const canvas = new drawing.Canvas(pm);
    canvas.drawColor(colorOf(paper, 255));
    canvas.save();
    canvas.clipRect(rc(0, 0, w, h));

    // 1) 划线底色在文字下面
    if (marks.length > 0) {
      const brush = new drawing.Brush();
      brush.setAntiAlias(true);
      for (let i = 0; i < page.items.length; i++) {
        const item = page.items[i];
        const lb = layout.blocks[item.blockIndex];
        if (!lb.paragraph || item.lineCount === 0) continue;
        const tb = lb.block as TextBlock;
        const blockEnd = lb.blockStart + tb.text.length;
        const firstTop = lb.lines[item.firstLine].top;
        const lastLine = lb.lines[item.firstLine + item.lineCount - 1];
        const lastBottom = lastLine.top + lastLine.height;
        canvas.save();
        canvas.translate(marginLeft + lb.indentLeftPx, item.y - firstTop + marginTop);
        for (let m = 0; m < marks.length; m++) {
          const mark = marks[m];
          if (mark.end <= lb.blockStart || mark.start >= blockEnd) continue;
          const range: text.Range = {
            start: Math.max(mark.start, lb.blockStart) - lb.blockStart,
            end: Math.min(mark.end, blockEnd) - lb.blockStart
          };
          if (range.end <= range.start) continue;
          const rects = lb.paragraph.getRectsForRange(range, text.RectWidthStyle.TIGHT, text.RectHeightStyle.STRUT);
          if (rects.length === 0) continue;
          brush.setColor(colorOf(mark.color, mark.alpha));
          canvas.attachBrush(brush);
          for (let r = 0; r < rects.length; r++) {
            const rect = rects[r].rect;
            // 只画落在本页切片内的那几行
            if (rect.top < firstTop - EPS || rect.bottom > lastBottom + EPS) continue;
            const radius = Math.max(0, (rect.bottom - rect.top) * 0.12);
            canvas.drawRoundRect(new drawing.RoundRect(rc(rect.left, rect.top + 1, rect.right, rect.bottom - 1), radius, radius));
          }
          canvas.detachBrush();
        }
        canvas.restore();
      }
    }

    // 2) 正文
    const placeholder = new drawing.Brush();
    placeholder.setColor(colorOf(paper, 255));
    placeholder.setAntiAlias(true);
    const pen = new drawing.Pen();
    pen.setStrokeWidth(2);
    pen.setAntiAlias(true);
    const sampling = new drawing.SamplingOptions(drawing.FilterMode.FILTER_MODE_LINEAR);
    for (let i = 0; i < page.items.length; i++) {
      const item = page.items[i];
      const lb = layout.blocks[item.blockIndex];
      const x = marginLeft + lb.indentLeftPx;
      if (lb.paragraph && lb.lines.length > 0 && item.lineCount > 0) {
        canvas.save();
        // 只画分到这一页的那几行：页尾不够一行的空位里不能露出下一行的头顶
        canvas.clipRect(rc(0, Math.max(0, item.y + marginTop - 2), w, item.y + marginTop + item.height + 2));
        canvas.translate(x, item.y - lb.lines[item.firstLine].top + marginTop);
        lb.paragraph.paint(canvas, 0, 0);
        canvas.restore();
      } else if (lb.kind === 'image') {
        const ib = lb.block as ImageBlock;
        const left = marginLeft + Math.max(0, (layout.contentWidth - lb.imageW) / 2);
        const img = resolveImage(ib.src);
        if (img) {
          canvas.drawImageRect(img, rc(left, item.y + marginTop, left + lb.imageW, item.y + lb.imageH + marginTop),
            sampling);
        } else {
          placeholder.setColor(colorOf(lineColor, 255));
          canvas.attachBrush(placeholder);
          canvas.drawRect(rc(left, item.y + marginTop, left + lb.imageW, item.y + lb.imageH + marginTop));
          canvas.detachBrush();
        }
      } else if (lb.kind === 'rule') {
        pen.setColor(colorOf(lineColor, 255));
        const cy = item.y + marginTop + lb.height / 2;
        const inset = layout.contentWidth * 0.25;
        canvas.attachPen(pen);
        canvas.drawLine(marginLeft + inset, cy, marginLeft + layout.contentWidth - inset, cy);
        canvas.detachPen();
      }
    }
    // 3) 页脚直接印在书页底部，随翻页一起弯曲翻转
    if (footerH > 0 && footerText.length > 0 && footerFontPx > 0) {
      const pStyle: text.ParagraphStyle = {
        textStyle: {
          color: colorOf(footerColor || lineColor, 255),
          fontSize: footerFontPx
        },
        align: footerRightAlign ? text.TextAlign.RIGHT : text.TextAlign.LEFT,
        maxLines: 1
      };
      const fc = new text.FontCollection();
      const builder = new text.ParagraphBuilder(pStyle, fc);
      builder.addText(footerText);
      const para = builder.build();
      const padH = Math.max(marginLeft, Math.round(footerFontPx * 1.3));
      const availW = Math.max(40, w - 2 * padH);
      para.layoutSync(availW);
      const fh = para.getHeight();
      const fy = h - footerH + Math.max(0, (footerH - fh) / 2);
      para.paint(canvas, padH, fy);
    }

    canvas.restore();
    return pm;
  }

  /**
   * 任意扁平文本范围 → 流式坐标里的矩形列表（划线预览、选区、把手定位都用它）。
   * 范围可以跨段落；x 坐标已包含 marginLeft。
   */
  static rectsForRange(layout: ChapterLayout, start: number, end: number, marginLeft: number,
    widthStyle: text.RectWidthStyle): FlowRect[] {
    const out: FlowRect[] = [];
    if (end <= start) return out;
    for (let i = 0; i < layout.blocks.length; i++) {
      const lb = layout.blocks[i];
      if (!lb.paragraph) continue;
      const tb = lb.block as TextBlock;
      const blockEnd = lb.blockStart + tb.text.length;
      if (end <= lb.blockStart || start >= blockEnd) continue;
      const range: text.Range = {
        start: Math.max(start, lb.blockStart) - lb.blockStart,
        end: Math.min(end, blockEnd) - lb.blockStart
      };
      if (range.end <= range.start) continue;
      const rects = lb.paragraph.getRectsForRange(range, widthStyle, text.RectHeightStyle.STRUT);
      const ox = marginLeft + lb.indentLeftPx;
      for (let r = 0; r < rects.length; r++) {
        const rect = rects[r].rect;
        const fr: FlowRect = { left: ox + rect.left, top: lb.top + rect.top, right: ox + rect.right, bottom: lb.top + rect.bottom };
        out.push(fr);
      }
    }
    return out;
  }

  /**
   * 插入记号位置：偏移 offset 处的光标在流式坐标里的细长矩形（把手定位用）。
   * offset 落在块尾时光标贴最后一个字的右边。
   */
  static caretAt(layout: ChapterLayout, offset: number, marginLeft: number): FlowRect | null {
    for (let i = 0; i < layout.blocks.length; i++) {
      const lb = layout.blocks[i];
      if (!lb.paragraph) continue;
      const tb = lb.block as TextBlock;
      if (offset < lb.blockStart || offset > lb.blockStart + tb.text.length) continue;
      const len = tb.text.length;
      if (len === 0) return null;
      const local = offset - lb.blockStart;
      const atEnd = local >= len;
      const range: text.Range = { start: atEnd ? len - 1 : local, end: atEnd ? len : local + 1 };
      const rects = lb.paragraph.getRectsForRange(range, text.RectWidthStyle.TIGHT, text.RectHeightStyle.STRUT);
      if (rects.length === 0) return null;
      const rect = rects[atEnd ? rects.length - 1 : 0].rect;
      const x = marginLeft + lb.indentLeftPx + (atEnd ? rect.right : rect.left);
      const out: FlowRect = { left: x, top: lb.top + rect.top, right: x, bottom: lb.top + rect.bottom };
      return out;
    }
    return null;
  }

  /**
   * 页内命中：返回落点的扁平偏移；落在空白处返回 -1。
   * x / y 是相对页内容区（不含页边距）左上角的 px。
   */
  static hitTest(layout: ChapterLayout, page: PageModel, x: number, y: number, marginLeft: number): number {
    for (let i = 0; i < page.items.length; i++) {
      const item = page.items[i];
      if (y < item.y - EPS || y > item.y + item.height + EPS) continue;
      const lb = layout.blocks[item.blockIndex];
      if (!lb.paragraph || lb.lines.length === 0 || item.lineCount === 0) return -1;
      const localX = x - marginLeft - lb.indentLeftPx;
      const localY = y - item.y + lb.lines[item.firstLine].top;
      const pos = lb.paragraph.getGlyphPositionAtCoordinate(localX, localY);
      const tb = lb.block as TextBlock;
      const local = Math.max(0, Math.min(tb.text.length, pos.position));
      return lb.blockStart + local;
    }
    return -1;
  }

  /** 页内图片命中测试：点击落在插图矩形内返回对应 ImageBlock。 */
  static imageAt(layout: ChapterLayout, page: PageModel, x: number, y: number, marginLeft: number): ImageBlock | null {
    for (let i = 0; i < page.items.length; i++) {
      const item = page.items[i];
      const lb = layout.blocks[item.blockIndex];
      if (lb.kind !== 'image') continue;
      const left = marginLeft + Math.max(0, (layout.contentWidth - lb.imageW) / 2);
      const top = item.y;
      if (x >= left - EPS && x <= left + lb.imageW + EPS && y >= top - EPS && y <= top + lb.imageH + EPS) {
        return lb.block as ImageBlock;
      }
    }
    return null;
  }
}
