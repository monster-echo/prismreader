/**
 * 分页算法：把已经排好版的块序列切成页。纯 TypeScript，可在宿主机单测。
 *
 * 坐标都是「流式坐标」（px）：块依次排布，top 是块顶到章首的距离。分页只做几何切分，
 * 不关心字号 / 行距怎么来的——这样排版参数变化时只需要重新排版，分页逻辑不变。
 *
 * 两种模式：
 * - 分页模式（continuous = false）：每页高度相同，页尾留白，像纸书。
 * - 连续模式（continuous = true）：上一页在哪一行放不下，下一页就从那一行开始，
 *   页高 ≤ 视口高度。上下滚动阅读时页与页无缝衔接。
 */

export interface LaidLine {
  /** 相对块顶的 y */
  top: number;
  height: number;
  /** 行首 / 行尾在块内文本中的偏移 */
  startIndex: number;
  endIndex: number;
}

export interface LaidBlockLike {
  index: number;
  kind: string;
  /** 版面角色（para / h1 / image…），只用来判断「标题跟正文走」 */
  role: string;
  top: number;
  height: number;
  /** 文本块才有；每行一条，按 top 递增 */
  lines: LaidLine[];
  /** 该块文本在章内扁平文本中的起始偏移与长度 */
  blockStart: number;
  blockLength: number;
}

export interface PageItem {
  blockIndex: number;
  /** 这一页从块的第几行开始（非文本块恒为 0） */
  firstLine: number;
  lineCount: number;
  /** 该片段顶边相对页内容区顶部的 y */
  y: number;
  /** 片段高度（px） */
  height: number;
}

export interface PageModel {
  index: number;
  items: PageItem[];
  /** 页内容区高度 */
  height: number;
  /** 流式坐标范围 */
  flowTop: number;
  flowBottom: number;
  /** 章内扁平文本偏移范围 [startOffset, endOffset) */
  startOffset: number;
  endOffset: number;
}

export interface PaginateOptions {
  pageHeight: number;
  continuous: boolean;
}

const EPS = 0.6;
const HEADING_ROLES: Record<string, boolean> = {
  h1: true, h2: true, h3: true, h4: true, title: true, subtitle: true
};

function itemEndOffset(blocks: LaidBlockLike[], item: PageItem): number {
  const b = blocks[item.blockIndex];
  if (b.kind === 'text' && b.lines.length > 0) {
    const last = b.lines[Math.min(b.lines.length - 1, item.firstLine + item.lineCount - 1)];
    return b.blockStart + last.endIndex;
  }
  return b.blockStart + b.blockLength;
}

function itemStartOffset(blocks: LaidBlockLike[], item: PageItem): number {
  const b = blocks[item.blockIndex];
  if (b.kind === 'text' && b.lines.length > 0) {
    return b.blockStart + b.lines[Math.min(b.lines.length - 1, item.firstLine)].startIndex;
  }
  return b.blockStart;
}

export function paginate(blocks: LaidBlockLike[], opts: PaginateOptions): PageModel[] {
  const pages: PageModel[] = [];
  if (blocks.length === 0 || opts.pageHeight <= 0) {
    return pages;
  }
  const H = opts.pageHeight;
  // origin：映射到「页内容区顶部」的流式坐标。换页时 origin 移到下一段内容的顶边，
  // 所以跨页的段落在新页上从页顶开始画，而不是带着上一页的余量（否则会出现负 y 或越出页底）。
  let origin = blocks[0].top;
  let limit = origin + H;
  let items: PageItem[] = [];

  const closePage = (): void => {
    if (items.length === 0) return;
    const first = items[0];
    const last = items[items.length - 1];
    const used = Math.max(1, last.y + last.height);
    pages.push({
      index: pages.length,
      items: items,
      // 连续模式下页高随内容走，页与页之间没有空隙；分页模式每页等高，页尾留白
      height: opts.continuous ? used : H,
      flowTop: origin,
      flowBottom: origin + used,
      startOffset: itemStartOffset(blocks, first),
      endOffset: itemEndOffset(blocks, last)
    });
    items = [];
  };
  const breakPage = (nextTop: number): void => {
    closePage();
    origin = nextTop;
    limit = origin + H;
  };

  for (let bi = 0; bi < blocks.length; bi++) {
    const b = blocks[bi];
    const bottom = b.top + b.height;
    if (b.top >= limit - EPS && items.length > 0) {
      breakPage(b.top);
    }
    if (b.kind !== 'text' || b.lines.length === 0) {
      // 不可切分的块（图片 / 分隔线 / 留白）
      if (bottom > limit + EPS && items.length > 0) {
        breakPage(b.top);
      }
      items.push({ blockIndex: bi, firstLine: 0, lineCount: 0, y: b.top - origin, height: b.height });
      continue;
    }

    // 标题不能孤零零落在页尾：本页已有内容，且下一个块的第一行放不下 → 标题另起一页
    if (!opts.continuous && HEADING_ROLES[b.role] && items.length > 0 && bi + 1 < blocks.length) {
      const next = blocks[bi + 1];
      let nextFirstHeight = next.height;
      if (next.kind === 'text' && next.lines.length > 0) nextFirstHeight = next.lines[0].height;
      if (bottom + nextFirstHeight > limit + EPS && bottom <= limit + EPS && b.height <= H) {
        breakPage(b.top);
      }
    }

    let first = 0;
    while (first < b.lines.length) {
      let fit = 0;
      while (first + fit < b.lines.length) {
        const line = b.lines[first + fit];
        if (b.top + line.top + line.height > limit + EPS) break;
        fit++;
      }
      const lineTop = b.top + b.lines[first].top;
      if (fit === 0) {
        if (items.length === 0 && Math.abs(origin - lineTop) < EPS) {
          // 单行高度超过整页（理论上的极端情况）：强行放入，避免死循环
          items.push({ blockIndex: bi, firstLine: first, lineCount: 1, y: lineTop - origin,
            height: b.lines[first].height });
          first++;
          continue;
        }
        breakPage(lineTop);
        continue;
      }
      // 孤行控制：页尾不留单独一行段首，下一页也不只留一行段尾（连续滚动模式不需要）
      if (!opts.continuous && b.lines.length > 2) {
        if (fit === 1 && items.length > 0) {
          breakPage(lineTop);
          continue;
        }
        if (first + fit < b.lines.length && b.lines.length - (first + fit) === 1 && fit >= 2) {
          fit--;
        }
      }
      const startLine = b.lines[first];
      const endLine = b.lines[first + fit - 1];
      items.push({
        blockIndex: bi,
        firstLine: first,
        lineCount: fit,
        y: b.top + startLine.top - origin,
        height: endLine.top + endLine.height - startLine.top
      });
      first += fit;
      if (first < b.lines.length) {
        breakPage(b.top + b.lines[first].top);
      }
    }
  }
  closePage();
  return pages;
}

/** 偏移 → 页序号：返回第一个 endOffset > offset 的页；都没有则最后一页。 */
export function pageForOffset(pages: PageModel[], offset: number): number {
  let lo = 0;
  let hi = pages.length - 1;
  let ans = pages.length - 1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    if (pages[mid].endOffset > offset) {
      ans = mid;
      hi = mid - 1;
    } else {
      lo = mid + 1;
    }
  }
  return Math.max(0, ans);
}

/**
 * 命中测试：页内坐标 (x 忽略, y) → { blockIndex, lineIndex }。y 是相对页内容区顶部的 px。
 * 返回 null 表示落在空白处（此时取页内最后一个片段的末尾）。
 */
export function hitTest(pages: PageModel[], blocks: LaidBlockLike[], page: number, y: number): number[] | null {
  if (page < 0 || page >= pages.length) return null;
  const items = pages[page].items;
  for (let i = 0; i < items.length; i++) {
    const it = items[i];
    if (y >= it.y - EPS && y < it.y + it.height + EPS) {
      return [it.blockIndex, it.firstLine];
    }
  }
  return null;
}

/** 整本书的进度：各章权重（字节数 / 字数）已知时，把 (章, 章内比例) 换算成 0~1。 */
export function overallProgress(weights: number[], chapter: number, ratio: number): number {
  if (weights.length === 0) return 0;
  let total = 0;
  for (let i = 0; i < weights.length; i++) total += weights[i];
  if (total <= 0) return 0;
  let before = 0;
  for (let i = 0; i < chapter && i < weights.length; i++) before += weights[i];
  const w = weights[Math.min(chapter, weights.length - 1)];
  return Math.min(1, Math.max(0, (before + w * Math.min(1, Math.max(0, ratio))) / total));
}

/** 反向：进度 0~1 → (章, 章内比例)。 */
export function locateProgress(weights: number[], progress: number): number[] {
  if (weights.length === 0) return [0, 0];
  let total = 0;
  for (let i = 0; i < weights.length; i++) total += weights[i];
  if (total <= 0) return [0, 0];
  let target = Math.min(0.99999, Math.max(0, progress)) * total;
  for (let i = 0; i < weights.length; i++) {
    if (target < weights[i] || i === weights.length - 1) {
      return [i, weights[i] > 0 ? target / weights[i] : 0];
    }
    target -= weights[i];
  }
  return [weights.length - 1, 0];
}
