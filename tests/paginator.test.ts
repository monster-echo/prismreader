import { suite, ok, eq } from './harness';
import { paginate, pageForOffset, overallProgress, locateProgress, LaidBlockLike, PageModel } from '../entry/src/main/ets/book/Paginator';

const LH = 20;

function textBlock(index: number, lines: number, start: number, top: number, role: string = 'para'): LaidBlockLike {
  const laid = [];
  for (let i = 0; i < lines; i++) {
    laid.push({ top: i * LH, height: LH, startIndex: i * 10, endIndex: (i + 1) * 10 });
  }
  return {
    index: index, kind: 'text', role: role, top: top, height: lines * LH, lines: laid,
    blockStart: start, blockLength: lines * 10
  };
}

function atomic(index: number, top: number, height: number, start: number, kind: string = 'image', role: string = 'image'): LaidBlockLike {
  return { index: index, kind: kind, role: role, top: top, height: height, lines: [], blockStart: start, blockLength: 0 };
}

function coverage(blocks: LaidBlockLike[], pages: PageModel[]): string {
  // 每个文本行恰好出现一次，且顺序正确
  const seen: number[] = [];
  for (const p of pages) {
    for (const it of p.items) {
      if (it.lineCount === 0) {
        seen.push(-blocks[it.blockIndex].index - 1);
        continue;
      }
      for (let k = 0; k < it.lineCount; k++) seen.push(it.blockIndex * 1000 + it.firstLine + k);
    }
  }
  const expected: number[] = [];
  for (const b of blocks) {
    if (b.kind === 'text') {
      for (let i = 0; i < b.lines.length; i++) expected.push(b.index * 1000 + i);
    } else {
      expected.push(-b.index - 1);
    }
  }
  return seen.join(',') === expected.join(',') ? 'full' : `gap: ${seen.join(',')} vs ${expected.join(',')}`;
}

suite('paginate (paged mode)', () => {
  // 页高 100 = 5 行。块 A 12 行（0..240），B 标题 1 行（top 260），C 8 行（top 280..440）
  const a = textBlock(0, 12, 0, 0);
  const h = textBlock(1, 1, 130, 260, 'h2');
  const c = textBlock(2, 8, 150, 280);
  const blocks = [a, h, c];
  const pages = paginate(blocks, { pageHeight: 100, continuous: false });
  eq(coverage(blocks, pages), 'full', 'every line / block placed exactly once in order');
  eq(pages.length, 5, 'page count');
  eq(pages.map((p) => p.items.map((it) => `${it.blockIndex}:${it.firstLine}+${it.lineCount}`).join(' ')),
    ['0:0+5', '0:5+5', '0:10+2 1:0+1', '2:0+5', '2:5+3'], 'split points');
  // 第 3 页：标题落在页尾、后面还有正文 → 应另起一页；这里 A 的最后 2 行占 0..40，标题 40..60，C 首行需 top=280+… 放不下 → 标题应被推到下一页
  eq(pages[2].items.some((it) => it.blockIndex === 1), true, 'heading stays with its own page (kept after A)');
  eq(pages[2].flowTop, 200, 'uniform page tops');
  eq(pages[3].flowTop, 280, 'page 3 origin is the first line that did not fit on page 2');
  eq(pages[0].startOffset, 0, 'page 0 starts at 0');
  eq(pages[0].endOffset, 50, 'page 0 ends after line 5 start of line 6? (endIndex of last line)');
  eq(pages[4].endOffset, 230, 'last page end offset');
  eq(pageForOffset(pages, 0), 0, 'offset 0 → page 0');
  eq(pageForOffset(pages, 55), 1, 'offset in line 6 → page 1');
  eq(pageForOffset(pages, 125), 2, 'offset in line 11 → page 2');
  eq(pageForOffset(pages, 999), 4, 'past end → last page');
});

suite('paginate heading keep-with-next', () => {
  // 页高 100。A 4 行（0..80），标题 top 100（自己一页的开头）
  const a = textBlock(0, 4, 0, 0);
  const h = textBlock(1, 1, 50, 100, 'h1');
  const c = textBlock(2, 6, 60, 120);
  const pages = paginate([a, h, c], { pageHeight: 100, continuous: false });
  eq(coverage([a, h, c], pages), 'full', 'coverage');
  // 标题在第 2 页顶部，与 C 的前 4 行同页
  eq(pages[1].items[0].blockIndex, 1, 'heading at top of page');
  eq(pages[1].items[1].blockIndex, 2, 'body follows heading on same page');

  // 标题刚好落在页尾（top 80，占 80..100），下一段首行（100..120）放不下 → 标题另起一页，带着正文走
  const a3 = textBlock(0, 4, 0, 0);
  const h3 = textBlock(1, 1, 50, 80, 'h2');
  const c3 = textBlock(2, 10, 60, 100);
  const p3 = paginate([a3, h3, c3], { pageHeight: 100, continuous: false });
  eq(coverage([a3, h3, c3], p3), 'full', 'coverage');
  eq(p3.map((p) => p.items.map((it) => `${it.blockIndex}:${it.firstLine}+${it.lineCount}`).join(' ')),
    ['0:0+4', '1:0+1 2:0+4', '2:4+4', '2:8+2'], 'heading pushed to next page together with following body, no widow line');
});

suite('paginate atomic blocks', () => {
  // 页高 100：A 3 行（0..60），图片 70..170（高 100 > 剩余 30）→ 图片另起一页
  const a = textBlock(0, 3, 0, 0);
  const img = atomic(1, 70, 100, 40);
  const b = textBlock(2, 2, 40, 190);
  const pages = paginate([a, img, b], { pageHeight: 100, continuous: false });
  eq(coverage([a, img, b], pages), 'full', 'coverage');
  eq(pages[0].items.length, 1, 'page 0 only has text');
  eq(pages[1].items[0].blockIndex, 1, 'image moved to next page');
  eq(pages[1].items[0].y, 0, 'image at top of its page');
});

suite('paginate orphan control', () => {
  // 页高 100：A 4 行（0..80），B 5 行（top 90..190）。B 首行 90..110 放不下 → 本来就该换页；换成 B 首行恰好能放（top 80）：
  const a = textBlock(0, 4, 0, 0);
  const b = textBlock(1, 5, 50, 80);
  const pages = paginate([a, b], { pageHeight: 100, continuous: false });
  eq(pages[0].items.length, 1, 'single orphan line not left at page bottom');
  eq(pages[1].items[0].blockIndex, 1, 'whole paragraph starts on next page');
});

suite('paginate continuous mode', () => {
  const a = textBlock(0, 7, 0, 0);
  const b = textBlock(1, 4, 80, 160);
  const pages = paginate([a, b], { pageHeight: 100, continuous: true });
  eq(coverage([a, b], pages), 'full', 'coverage');
  // 第 1 页 5 行（0..100）；第 2 页从 100 开始：A 的后 2 行 + B 的前 2 行（160..200）；第 3 页 B 的后 2 行
  eq(pages.map((p) => `${p.flowTop}-${p.flowBottom}:${p.height}`), ['0-100:100', '100-200:100', '200-240:40'], 'continuous pages have no bottom whitespace');
  let contiguous = true;
  for (let i = 1; i < pages.length; i++) {
    if (Math.abs(pages[i].flowTop - pages[i - 1].flowBottom) > 0.001) contiguous = false;
  }
  ok(contiguous, 'each page starts exactly where the previous ended');
});

suite('paginate empty / degenerate', () => {
  eq(paginate([], { pageHeight: 100, continuous: false }).length, 0, 'no blocks → no pages');
  eq(paginate([textBlock(0, 3, 0, 0)], { pageHeight: 0, continuous: false }).length, 0, 'zero page height → no pages');
  const tall = textBlock(0, 2, 0, 0);
  tall.lines[0].height = 150;
  tall.lines[1].top = 150;
  const one = paginate([tall], { pageHeight: 100, continuous: false });
  eq(one.length, 2, 'line taller than page does not loop forever');
});

suite('progress mapping', () => {
  const w = [100, 300, 100, 500];
  eq(Math.round(overallProgress([100], 0, 0.5) * 100), 50, 'single chapter');
  eq(Math.round(overallProgress(w, 0, 0.5) * 100), 5, 'chapter 0 half');
  eq(Math.round(overallProgress(w, 1, 0.5) * 100), 25, 'chapter 1 half');
  eq(overallProgress(w, 3, 1), 1, 'end');
  for (const p of [0, 0.05, 0.3, 0.77, 0.999]) {
    const r = locateProgress(w, p);
    ok(Math.abs(overallProgress(w, r[0], r[1]) - Math.min(p, 0.999)) < 0.001, `roundtrip ${p}`);
  }
});
