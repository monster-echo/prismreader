import { common2D, drawing, text } from '@kit.ArkGraphics2D';
import { Block, BlockStyle, GapBlock, ImageBlock, InlineRun, SectionContent, TextBlock, flattenBlocks } from '../book/Blocks';
import { LaidLine } from '../book/Paginator';
import { ReaderThemes } from './ReaderThemes';

/**
 * 排版参数（全部换算成物理像素，字号 / 行距用 vp × density 得到，不受系统字体缩放影响）。
 */
export interface Typography {
  fontPx: number;
  lineScale: number;
  /** 段落之间额外留白 */
  paraGapPx: number;
  indent: boolean;
  justify: boolean;
  /** 字体族名；空串 = 系统默认 */
  fontFamily: string;
  ink: string;
  sub: string;
  accent?: string;
}

/** 排好版的一个块。lines 每行一条；图片 / 分隔线 / 留白没有行。 */
export interface LaidBlock {
  block: Block;
  index: number;
  kind: string;
  role: string;
  /** 块顶边的流式 y（px，从章首算起，含段前距） */
  top: number;
  height: number;
  lines: LaidLine[];
  /** 该块文本在章内扁平文本中的起点与长度 */
  blockStart: number;
  blockLength: number;
  paragraph: text.Paragraph | null;
  /** 文字相对 contentWidth 左边界的缩进（px） */
  indentLeftPx: number;
  /** 图片的显示尺寸（px） */
  imageW: number;
  imageH: number;
}

export interface ChapterLayout {
  section: SectionContent;
  blocks: LaidBlock[];
  /** 章内扁平文本 */
  text: string;
  contentWidth: number;
  lineHeightPx: number;
  totalHeight: number;
  /** 元素 id → 扁平偏移 */
  anchors: Map<string, number>;
}

/** 图片尺寸提供者：排版只需要知道原始宽高（异步解码一次后缓存）。 */
export interface ImageSizer {
  sizeOf(src: string): Promise<number[]>;
}

function alignOf(style: BlockStyle, typo: Typography): text.TextAlign {
  if (style.align === 'center') return text.TextAlign.CENTER;
  if (style.align === 'end') return text.TextAlign.END;
  if (style.align === 'justify') return typo.justify ? text.TextAlign.JUSTIFY : text.TextAlign.START;
  return text.TextAlign.START;
}

/**
 * 把一章的内容块交给系统排版引擎（RosenText）排出几何信息。
 *
 * 行高用 heightOnly + heightScale + halfLeading，保证每行严格等于「字号 × 行距」；
 * 段落之间的距离不交给引擎，而是由这里在流式坐标里留出来——这样分页算法只看几何。
 */
export class Typesetter {
  private fontCollection: text.FontCollection = text.FontCollection.getGlobalInstance();
  private typeface: drawing.Typeface | null = null;
  private sizer: ImageSizer | null = null;

  setSizer(sizer: ImageSizer | null): void {
    this.sizer = sizer;
  }

  /** Pro 自定义字体：直接指定 Typeface 文件，比按族名注册可靠。 */
  setTypeface(tf: drawing.Typeface | null): void {
    this.typeface = tf;
  }

  private baseStyle(style: BlockStyle, typo: Typography, fontPx: number): text.TextStyle {
    const ts: text.TextStyle = {
      color: ReaderThemes.toColor(style.ink === 'sub' ? typo.sub : typo.ink),
      fontSize: fontPx,
      heightOnly: true,
      heightScale: typo.lineScale,
      halfLeading: true
    };
    if (style.bold) ts.fontWeight = text.FontWeight.W700;
    if (style.italic) ts.fontStyle = text.FontStyle.ITALIC;
    if (this.typeface) {
      ts.fontTypefaces = [this.typeface];
    } else if (typo.fontFamily) {
      ts.fontFamilies = [typo.fontFamily];
    }
    return ts;
  }

  private runStyle(base: text.TextStyle, run: InlineRun | null, linkColor?: common2D.Color): text.TextStyle {
    const ts: text.TextStyle = {
      color: run && run.link && linkColor ? linkColor : base.color,
      fontSize: base.fontSize,
      heightOnly: true,
      heightScale: base.heightScale,
      halfLeading: true,
      fontWeight: base.fontWeight,
      fontStyle: base.fontStyle,
      fontFamilies: base.fontFamilies,
      fontTypefaces: base.fontTypefaces
    };
    if (run) {
      if (run.bold) ts.fontWeight = text.FontWeight.W700;
      if (run.italic) ts.fontStyle = text.FontStyle.ITALIC;
      if (run.underline || run.strike || (run.link && run.script === 'none')) {
        const deco: text.Decoration = {
          textDecoration: run.strike ? text.TextDecorationType.LINE_THROUGH : text.TextDecorationType.UNDERLINE
        };
        ts.decoration = deco;
      }
      if (run.script === 'sup') ts.badgeType = text.TextBadgeType.TEXT_SUPERSCRIPT;
      if (run.script === 'sub') ts.badgeType = text.TextBadgeType.TEXT_SUBSCRIPT;
    }
    return ts;
  }

  private buildParagraph(block: TextBlock, typo: Typography, innerWidth: number): text.Paragraph {
    const fontPx = typo.fontPx * block.style.sizeScale;
    const base = this.baseStyle(block.style, typo, fontPx);
    const linkColor = typo.accent ? ReaderThemes.toColor(typo.accent) : undefined;
    const ps: text.ParagraphStyle = {
      textStyle: base,
      align: alignOf(block.style, typo),
      wordBreak: text.WordBreak.BREAK_WORD,
      firstLineHeadIndent: typo.indent && block.style.indentFirst ? 2 * fontPx : 0
    };
    const builder = new text.ParagraphBuilder(ps, this.fontCollection);
    const textContent = block.text;
    const runs = block.runs;
    if (runs.length === 0) {
      builder.pushStyle(base);
      builder.addText(textContent);
      builder.popStyle();
    } else {
      for (let i = 0; i < runs.length; i++) {
        const run = runs[i];
        const start = Math.max(0, Math.min(textContent.length, run.start));
        const end = Math.max(start, Math.min(textContent.length, run.end));
        if (end <= start) continue;
        builder.pushStyle(this.runStyle(base, run, linkColor));
        builder.addText(textContent.substring(start, end));
        builder.popStyle();
      }
    }
    const p = builder.build();
    p.layoutSync(innerWidth);
    return p;
  }

  async layout(section: SectionContent, typo: Typography, contentWidth: number, pageHeight: number,
    extraAnchors: Map<string, number> | null): Promise<ChapterLayout> {
    const flat = flattenBlocks(section.blocks);
    const lineHeightPx = typo.fontPx * typo.lineScale;
    const blocks: LaidBlock[] = [];
    let cursor = 0;
    for (let i = 0; i < section.blocks.length; i++) {
      const block = section.blocks[i];
      const laid: LaidBlock = {
        block: block,
        index: i,
        kind: block.kind,
        role: block.kind === 'text' ? (block as TextBlock).style.role : block.kind,
        top: 0,
        height: 0,
        lines: [],
        blockStart: block.start,
        blockLength: block.kind === 'text' ? (block as TextBlock).text.length : 0,
        paragraph: null,
        indentLeftPx: 0,
        imageW: 0,
        imageH: 0
      };
      let spaceBefore = 0;
      let spaceAfter = 0;
      if (block.kind === 'text') {
        const tb = block as TextBlock;
        const fontPx = typo.fontPx * tb.style.sizeScale;
        spaceBefore = blocks.length === 0 ? 0 : tb.style.spaceBeforeEm * fontPx;
        spaceAfter = tb.style.spaceAfterEm * fontPx + (tb.style.spaceAfterEm > 0 &&
          (tb.style.role === 'para' || tb.style.role === 'li') ? typo.paraGapPx : 0);
        laid.indentLeftPx = tb.style.indentLeftEm * fontPx;
        const innerWidth = Math.max(80, contentWidth - laid.indentLeftPx - tb.style.indentRightEm * fontPx);
        const p = this.buildParagraph(tb, typo, innerWidth);
        const metrics = p.getLineMetrics();
        for (let k = 0; k < metrics.length; k++) {
          const m = metrics[k];
          const line: LaidLine = {
            top: m.topHeight,
            height: m.height,
            startIndex: m.startIndex,
            endIndex: m.endIndex
          };
          laid.lines.push(line);
        }
        laid.paragraph = p;
        laid.height = p.getHeight();
      } else if (block.kind === 'image') {
        const ib = block as ImageBlock;
        let w = ib.width;
        let h = ib.height;
        if ((w <= 0 || h <= 0) && this.sizer) {
          try {
            const size = await this.sizer.sizeOf(ib.src);
            if (size.length >= 2 && size[0] > 0 && size[1] > 0) {
              w = size[0];
              h = size[1];
              ib.width = w;
              ib.height = h;
            }
          } catch (_e) {
            // 取不到尺寸：给一个占位方块
          }
        }
        if (w <= 0 || h <= 0) {
          w = contentWidth * 0.6;
          h = contentWidth * 0.4;
        }
        const maxW = contentWidth;
        const maxH = Math.max(lineHeightPx * 2, pageHeight * 0.8);
        // 小图按原始像素显示；超出页面再等比缩小
        const scale = Math.min(1, maxW / w, maxH / h);
        laid.imageW = Math.round(w * scale);
        laid.imageH = Math.round(h * scale);
        laid.height = laid.imageH;
        spaceBefore = blocks.length === 0 ? 0 : lineHeightPx * 0.3;
        spaceAfter = lineHeightPx * 0.3;
      } else if (block.kind === 'gap') {
        laid.height = (block as GapBlock).lines * lineHeightPx;
        spaceBefore = 0;
        spaceAfter = 0;
      } else {
        // rule：一条居中的细分隔线
        laid.height = lineHeightPx * 0.6;
        spaceBefore = lineHeightPx * 0.2;
        spaceAfter = lineHeightPx * 0.2;
      }
      laid.top = cursor + spaceBefore;
      cursor = laid.top + laid.height + spaceAfter;
      blocks.push(laid);
    }
    const anchors = new Map<string, number>();
    if (extraAnchors) {
      extraAnchors.forEach((value: number, key: string) => {
        anchors.set(key, value);
      });
    }
    const result: ChapterLayout = {
      section: section,
      blocks: blocks,
      text: flat,
      contentWidth: contentWidth,
      lineHeightPx: lineHeightPx,
      totalHeight: cursor,
      anchors: anchors
    };
    return result;
  }
}
