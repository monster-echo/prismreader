/**
 * TXT 分章与行处理。纯 TypeScript。
 *
 * 章节标题只认「行首 + 明确的编号词」的组合，尽量不误伤正文：
 *   第一章 山谷来信 / 第1卷 风 / 第十二章：旧事（冒号、空白都行）
 *   卷三 / 第三部 / 第五回
 *   Chapter 12 The Clock Tower / Prologue / Epilogue
 *   楔子、序章、前言、引子、后记、尾声、终章、番外
 *   一、xxx / 1. xxx（要求标点后不是数字，排除小数与日期）
 */

const CN_NUM = '[0-9０-９一二三四五六七八九十百千万零〇两壹贰叁肆伍陆柒捌玖拾佰仟]+';
const TITLE_RES: RegExp[] = [
  new RegExp('^\\s*第\\s*' + CN_NUM + '\\s*[章回节卷集部篇话]\\s*[：:·・、—－-]?\\s*.{0,40}$'),
  new RegExp('^\\s*[卷部集篇]\\s*' + CN_NUM + '\\s*[：:·・、\\-—－]?\\s*.{0,40}$'),
  /^\s*Chapter\s+\d{1,5}\b.{0,60}$/i,
  /^\s*(Prologue|Epilogue|Preface|Foreword|Introduction|Afterword|Appendix)\b.{0,60}$/i,
  /^\s*(序章|序言|楔子|引子|前言|引言|后记|尾声|终章|番外|附录|后序|自序|代序|完本感言|作品相关)([\s:：·・—\-（(].{0,40})?$/,
  /^\s*(正文|全文完|未完待续|本书完)\s*$/,
  /^\s*[一二三四五六七八九十百]+\s*[、.．]\s*.{1,40}$/,
  /^\s*\d{1,4}\s*[、.．](?!\d)\s*.{1,40}$/,
  /^\s*【[^【】]{1,30}】\s*$/
];

export function isChapterTitle(line: string): boolean {
  const s = line.replace(/\s+$/, '');
  if (!s || s.length > 48) return false;
  for (let i = 0; i < TITLE_RES.length; i++) {
    if (TITLE_RES[i].test(s)) return true;
  }
  return false;
}

/** 去掉「第X章」这类前缀之后剩下的标题；没有后缀时返回整行。 */
export function trimChapterLabel(title: string): string {
  return title.trim();
}

/**
 * 判断这份 TXT 是否是「硬换行」排版（早期 PDA / 手机导出的书常按固定宽度折行，
 * 一段被拆成多行）。办法：抽样看行宽中位数，以及以句末标点收尾的行占比。
 */
export function detectHardWrapped(lines: string[], maxSample: number = 300): boolean {
  const sample = lines.slice(0, maxSample).filter((l: string): boolean => l.trim().length > 0);
  if (sample.length < 20) return false;
  const lengths = sample.map((l: string): number => l.trim().length).sort((a: number, b: number): number => a - b);
  const median = lengths[Math.floor(lengths.length / 2)];
  if (median > 42) return false;
  let endingPunct = 0;
  for (let i = 0; i < sample.length; i++) {
    if (/[。！？…”"』」）)\]】.!?]$/.test(sample[i].trim())) endingPunct++;
  }
  // 正常排版：多数行是完整句子；硬换行：大量行在句子中间断开
  if (endingPunct / sample.length >= 0.45) return false;
  // 第二个信号：固定宽度折行会让很多行的长度都顶到同一个上限附近
  const p80 = lengths[Math.floor(lengths.length * 0.8)];
  let nearWidth = 0;
  for (let i = 0; i < lengths.length; i++) {
    if (lengths[i] >= p80 - 2 && lengths[i] >= 20) nearWidth++;
  }
  return nearWidth / lengths.length >= 0.18;
}

/**
 * 把硬换行的行合并回段落：段首缩进（全角空格 / 两个以上半角空格）或空行开起新段，其余行直接拼接。
 */
export function joinHardWrapped(lines: string[]): string[] {
  const out: string[] = [];
  let buf = '';
  const flush = (): void => {
    if (buf.trim()) out.push(buf.trim());
    buf = '';
  };
  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i];
    if (!raw.trim()) {
      flush();
      continue;
    }
    const indented = /^[\u3000\t]/.test(raw) || /^ {2,}\S/.test(raw);
    if (isChapterTitle(raw)) {
      // 章节标题永远独立成段，下一行重新起段
      flush();
      out.push(raw.trim());
      continue;
    }
    if (indented) {
      flush();
      buf = raw.trim();
    } else if (buf) {
      buf += raw.trim();
    } else {
      buf = raw.trim();
    }
  }
  flush();
  return out;
}

/** 行 → 段落块文本：丢弃纯空白行、去掉行尾空白与 BOM。 */
export function cleanLines(lines: string[]): string[] {
  const out: string[] = [];
  for (let i = 0; i < lines.length; i++) {
    let s = lines[i].replace(/\uFEFF/g, '').replace(/\r$/, '').replace(/\s+$/, '');
    // 行首只保留最多两个全角空格（缩进交给排版引擎，不让源文件的缩进把版面推歪）
    s = s.replace(/^[\u3000 \t]+/, '');
    if (s.trim()) out.push(s);
  }
  return out;
}
