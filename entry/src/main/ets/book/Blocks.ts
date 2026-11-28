/**
 * 阅读内容的块模型：EPUB / TXT 解析后统一成这个结构，再交给排版引擎。
 * 纯 TypeScript，不依赖平台 API，可在宿主机用 tsc + node 直接单测。
 *
 * 「章内扁平文本」= 依次拼接每个文本块的 text + '\n'。块上的 start 是它在扁平文本里的起始偏移，
 * 书签 / 划线 / 阅读位置都用扁平偏移表示，与字号、行距、窗口尺寸无关。
 */

export type BlockKind = 'text' | 'image' | 'gap' | 'rule';
/** 段落在版面上的角色，决定字号比例 / 字重 / 对齐 / 段距。 */
export type BlockRole =
  'para' | 'h1' | 'h2' | 'h3' | 'h4' | 'title' | 'subtitle' | 'quote' | 'li' | 'caption' | 'code';
export type BlockAlign = 'start' | 'center' | 'end' | 'justify';
export type InkRole = 'ink' | 'sub' | 'accent';

/** 行内样式片段：[start, end) 是块内偏移（不是章内偏移）。 */
export interface InlineRun {
  start: number;
  end: number;
  bold: boolean;
  italic: boolean;
  underline: boolean;
  strike: boolean;
  /** 链接目标（章内锚点 "#id" 或其它章节 href），空串表示普通文字 */
  link: string;
  script: ScriptRole;
}

export type ScriptRole = 'none' | 'sup' | 'sub';

export interface BlockStyle {
  role: BlockRole;
  align: BlockAlign;
  /** 首行缩进两字（CJK 习惯） */
  indentFirst: boolean;
  /** 相对正文字号的倍数 */
  sizeScale: number;
  bold: boolean;
  italic: boolean;
  ink: InkRole;
  /** 左右缩进（em）与段前段后间距（em），随字号缩放 */
  indentLeftEm: number;
  indentRightEm: number;
  spaceBeforeEm: number;
  spaceAfterEm: number;
}

export interface TextBlock {
  kind: 'text';
  start: number;
  text: string;
  style: BlockStyle;
  runs: InlineRun[];
  /** 锚点 id（目录跳转目标），没有则为空串 */
  anchor: string;
}

export interface ImageBlock {
  kind: 'image';
  start: number;
  /** 相对书籍根目录的路径（已解析过 ../ 与百分号编码） */
  src: string;
  /** 原始像素尺寸；0 表示未知，排版时解码后补齐 */
  width: number;
  height: number;
  alt: string;
  anchor: string;
}

/** 显式留白（书里用空段落隔开的地方） */
export interface GapBlock {
  kind: 'gap';
  start: number;
  /** 以正文行数为单位 */
  lines: number;
}

/** 分隔线 */
export interface RuleBlock {
  kind: 'rule';
  start: number;
}

export type Block = TextBlock | ImageBlock | GapBlock | RuleBlock;

export interface SectionContent {
  /** 章节序号（与目录 / 阅读位置里的 chapter 对应） */
  index: number;
  title: string;
  blocks: Block[];
  /** 扁平文本总长度 */
  textLength: number;
}

/** 目录条目。chapter 为 -1 表示还没对应到章节（加载时按 href 再匹配）。 */
export interface TocEntry {
  title: string;
  chapter: number;
  /** 目标文件（相对书籍根目录），解析阶段的中间数据；TXT 为空串 */
  href: string;
  /** 章内锚点（"#id"），空串表示章首 */
  fragment: string;
  level: number;
  children: TocEntry[];
}

interface RoleSpec {
  scale: number;
  bold: boolean;
  align: BlockAlign;
  indentFirst: boolean;
  ink: InkRole;
  before: number;
  after: number;
}

/** 各角色相对正文的默认版式。间距单位是 em（随字号缩放）。 */
const ROLE_SPECS: Record<string, RoleSpec> = {
  para: { scale: 1, bold: false, align: 'justify', indentFirst: true, ink: 'ink', before: 0, after: 0.45 },
  h1: { scale: 1.45, bold: true, align: 'center', indentFirst: false, ink: 'ink', before: 0.4, after: 0.7 },
  h2: { scale: 1.28, bold: true, align: 'start', indentFirst: false, ink: 'ink', before: 0.6, after: 0.35 },
  h3: { scale: 1.16, bold: true, align: 'start', indentFirst: false, ink: 'ink', before: 0.5, after: 0.3 },
  h4: { scale: 1.06, bold: true, align: 'start', indentFirst: false, ink: 'ink', before: 0.4, after: 0.25 },
  title: { scale: 1.6, bold: true, align: 'center', indentFirst: false, ink: 'ink', before: 0, after: 1.0 },
  subtitle: { scale: 1.12, bold: false, align: 'center', indentFirst: false, ink: 'sub', before: 0, after: 0.9 },
  quote: { scale: 0.96, bold: false, align: 'justify', indentFirst: false, ink: 'sub', before: 0.25, after: 0.25 },
  li: { scale: 1, bold: false, align: 'justify', indentFirst: false, ink: 'ink', before: 0, after: 0.12 },
  caption: { scale: 0.9, bold: false, align: 'center', indentFirst: false, ink: 'sub', before: 0.15, after: 0.6 },
  code: { scale: 0.92, bold: false, align: 'start', indentFirst: false, ink: 'ink', before: 0, after: 0 }
};

export function defaultStyle(role: BlockRole): BlockStyle {
  const spec = ROLE_SPECS[role] as RoleSpec;
  return {
    role: role,
    align: spec.align,
    indentFirst: spec.indentFirst,
    sizeScale: spec.scale,
    bold: spec.bold,
    italic: false,
    ink: spec.ink,
    indentLeftEm: 0,
    indentRightEm: 0,
    spaceBeforeEm: spec.before,
    spaceAfterEm: spec.after
  };
}

/** 把块列表拼成扁平文本，并回填每块的 start。 */
export function flattenBlocks(blocks: Block[]): string {
  let out = '';
  for (let i = 0; i < blocks.length; i++) {
    const b = blocks[i];
    b.start = out.length;
    if (b.kind === 'text') {
      out += b.text + '\n';
    }
  }
  return out;
}

/** 取扁平文本 [start, end) 的原文；越界自动收敛。 */
export function sliceText(text: string, start: number, end: number): string {
  const s = Math.max(0, Math.min(text.length, start));
  const e = Math.max(s, Math.min(text.length, end));
  return text.substring(s, e);
}

/** 从偏移处取一段原文（用于锚点失配时重新吸附），去掉换行。 */
export function excerptAt(text: string, start: number, length: number): string {
  return sliceText(text, start, start + length).replace(/\n/g, ' ').replace(/\s+/g, ' ').trim();
}

/** 判断一个 Unicode 码点是否属于「不可出现在行首」的中文标点（划词时用它修正选区边界）。 */
export function isClosingPunct(ch: string): boolean {
  return '，。、；：？！）】》」』〉”’…·,.;:?!)]}'.indexOf(ch) >= 0;
}

export function isOpeningPunct(ch: string): boolean {
  return '（【《「『〈“‘([{'.indexOf(ch) >= 0;
}

/**
 * 把选区扩展成「句子」：中文按 。！？；… 换行 截断，西文按 . ! ? 加空格截断。
 * 长按一个字时默认选中它所在的句子；句子过长（> 80 字）时退化为前后各 12 字左右的短语。
 */
export function sentenceRange(text: string, start: number, end: number): number[] {
  let s = Math.max(0, Math.min(start, text.length));
  let e = Math.max(s, Math.min(end, text.length));
  if (s === e && s > 0) {
    e = Math.min(text.length, s + 1);
  }
  const breaks = '。！？；!?;\n';
  let bs = s;
  while (bs > 0) {
    const prev = text.charAt(bs - 1);
    if (breaks.indexOf(prev) >= 0 || prev === '\n') {
      break;
    }
    bs--;
  }
  let be = e;
  while (be < text.length) {
    const cur = text.charAt(be);
    if (breaks.indexOf(cur) >= 0) {
      be++;
      // 句末引号 / 括号跟着句子走
      while (be < text.length && isClosingPunct(text.charAt(be)) && text.charAt(be) !== '。') {
        be++;
      }
      break;
    }
    be++;
  }
  if (be - bs > 80) {
    // 过长的"句子"（网文里一整段没有句号的情况）：退化成前后各十来个字的短语
    bs = Math.max(bs, s - 10);
    be = Math.min(be, e + 14);
  }
  return [bs, be];
}
