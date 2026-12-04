/**
 * EPUB 正文（XHTML）→ 内容块。纯 TypeScript，可在宿主机单测。
 *
 * 取舍：阅读器要的是「读起来舒服」，不是像素级还原网页。这里只认常见的语义结构：
 * 标题 / 段落 / 引用 / 列表 / 表格 / 代码 / 图片 / 分隔线 / 行内粗斜体等。
 * 复杂 CSS（浮动、多栏、绝对定位）一律拉平成顺序文本，保证不丢字、不乱序。
 */
import { Block, BlockAlign, BlockRole, BlockStyle, GapBlock, ImageBlock, InlineRun, RuleBlock, TextBlock, defaultStyle } from './Blocks';
import { XmlNode, attr, parseHtml } from './XmlParser';

export interface HtmlConvertResult {
  blocks: Block[];
  /** 元素 id → 块序号；flatten 后用 resolveAnchors 换成扁平偏移 */
  anchors: Record<string, number>;
  /** 书籍根目录相对路径的图片列表（去重），供预取 */
  images: string[];
}

interface InlineState {
  bold: boolean;
  italic: boolean;
  underline: boolean;
  strike: boolean;
  link: string;
  script: string;
}

/** 段落级覆盖（来自 p / div / center 的 style 与 align 属性），只作用于正文段落。 */
interface ParaOverride {
  align: BlockAlign | '';
  indentLeftEm: number;
  bold: boolean;
  scale: number;
}

const CJK_RE = /[\u2E80-\u9FFF\uF900-\uFAFF\uFF00-\uFFEF\u3000-\u303F]/;
const IMAGE_EXT_RE = /\.(jpe?g|png|gif|webp|bmp)(\?.*)?$/i;

/** 块级元素：进出都会把缓冲区里的文字收成一个段落。 */
const BLOCK_ELEMENTS: Record<string, boolean> = {
  p: true, div: true, h1: true, h2: true, h3: true, h4: true, h5: true, h6: true, blockquote: true,
  li: true, ul: true, ol: true, table: true, tr: true, td: true, th: true, thead: true, tbody: true,
  tfoot: true, pre: true, figure: true, figcaption: true, hr: true, section: true, article: true,
  aside: true, header: true, footer: true, nav: true, main: true, dl: true, dt: true, dd: true,
  address: true, center: true, body: true, caption: true
};

/** 整个跳过的元素（内容不进正文）。 */
const SKIP_ELEMENTS: Record<string, boolean> = {
  script: true, style: true, svg: true, object: true, iframe: true, video: true, audio: true,
  rt: true, rp: true, map: true, noscript: true, template: true, nav: true
};

/** 只做容器、不改变段落语义的块级元素。 */
const CONTAINER_ELEMENTS: Record<string, boolean> = {
  body: true, section: true, article: true, aside: true, header: true, footer: true, main: true,
  figure: true, dl: true, thead: true, tbody: true, tfoot: true, colgroup: true
};

/** pre 块：去掉首尾空行，并按公共缩进反缩进（保留相对缩进）。 */
function dedentLines(raw: string): string[] {
  const lines = raw.replace(/^\s*\n/, '').replace(/\s+$/, '').split('\n');
  let minIndent = Infinity;
  for (let i = 0; i < lines.length; i++) {
    if (!lines[i].trim()) continue;
    const m = /^[ \t]*/.exec(lines[i]) as RegExpExecArray;
    minIndent = Math.min(minIndent, m[0].length);
  }
  if (!isFinite(minIndent) || minIndent === 0) return lines;
  return lines.map((l: string): string => l.substring(minIndent));
}

function parseCss(styleText: string): Record<string, string> {
  const out: Record<string, string> = {};
  const parts = styleText.split(';');
  for (let i = 0; i < parts.length; i++) {
    const colon = parts[i].indexOf(':');
    if (colon < 0) continue;
    const key = parts[i].substring(0, colon).trim().toLowerCase();
    const value = parts[i].substring(colon + 1).trim();
    if (key) out[key] = value;
  }
  return out;
}

/** 把 href 里的相对路径解析成「相对书籍根目录」的规范路径；外链 / 空值返回空串。 */
export function resolveHref(baseDir: string, href: string): string {
  if (!href) return '';
  let path = href;
  const hash = path.indexOf('#');
  if (hash >= 0) path = path.substring(0, hash);
  const query = path.indexOf('?');
  if (query >= 0) path = path.substring(0, query);
  if (!path || /^[a-z][a-z0-9+.-]*:/i.test(path)) return '';
  try {
    path = decodeURIComponent(path);
  } catch (_e) {
    // 非法百分号编码：按原样处理
  }
  const segments = (baseDir + '/' + path).split('/');
  const out: string[] = [];
  for (let i = 0; i < segments.length; i++) {
    const seg = segments[i];
    if (!seg || seg === '.') continue;
    if (seg === '..') {
      if (out.length > 0) out.pop();
      continue;
    }
    out.push(seg);
  }
  return out.join('/');
}

class Converter {
  private blocks: Block[] = [];
  private anchors: Record<string, number> = {};
  private images: string[] = [];
  private baseDir: string;
  private buf: string = '';
  private runs: InlineRun[] = [];
  private pendingSpace: boolean = false;
  private inline: InlineState = { bold: false, italic: false, underline: false, strike: false, link: '', script: 'none' };
  private overrides: ParaOverride[] = [];
  private heading: number = 0;
  private quoteDepth: number = 0;
  private listDepth: number = 0;
  private ordered: boolean[] = [];
  private counters: number[] = [];
  private inPre: number = 0;
  private inTable: number = 0;
  private cellText: string[] = [];
  private rowText: string[][] = [];
  private pendingAnchors: string[] = [];

  private allowRemote: boolean;

  constructor(baseDir: string, allowRemote: boolean = false) {
    this.baseDir = baseDir;
    this.allowRemote = allowRemote;
  }

  private isSpace(ch: string): boolean {
    return /\s/.test(ch) || ch === '\u00A0' || ch === '\u200B' || ch === '\uFEFF';
  }

  /** 追加正文文字：压缩空白；CJK 之间不保留源码里的换行 / 缩进，标点前不留空格。 */
  private append(raw: string): void {
    if (this.inPre > 0) {
      this.buf += raw;
      return;
    }
    for (let i = 0; i < raw.length; i++) {
      const ch = raw.charAt(i);
      if (this.isSpace(ch)) {
        this.pendingSpace = true;
        continue;
      }
      if (this.pendingSpace && this.buf.length > 0) {
        const prev = this.buf.charAt(this.buf.length - 1);
        const bothCjk = CJK_RE.test(prev) && CJK_RE.test(ch);
        const punctNext = /[.,;:!?)\]}'"’”…，。、；：？！）》」』]/.test(ch);
        const openPrev = /[(“‘（《「『\[]$/.test(prev);
        if (!bothCjk && !punctNext && !openPrev) {
          this.buf += ' ';
        }
      }
      this.pendingSpace = false;
      this.buf += ch;
    }
  }

  private currentStyle(): BlockStyle {
    let role: BlockRole = 'para';
    if (this.heading > 0) {
      role = this.heading <= 4 ? ('h' + this.heading) as BlockRole : 'h4';
    } else if (this.quoteDepth > 0) {
      role = 'quote';
    } else if (this.listDepth > 0) {
      role = 'li';
    } else if (this.inPre > 0) {
      role = 'code';
    }
    const style = defaultStyle(role);
    if (role === 'quote') {
      style.indentLeftEm = 0.9 * this.quoteDepth;
      style.indentRightEm = 0.6 * this.quoteDepth;
    } else if (role === 'li') {
      style.indentLeftEm = 1.1 * this.listDepth;
    } else if (role === 'para') {
      for (let i = 0; i < this.overrides.length; i++) {
        const o = this.overrides[i];
        if (o.align) style.align = o.align;
        if (o.indentLeftEm > 0) style.indentLeftEm = o.indentLeftEm;
        if (o.bold) style.bold = true;
        if (o.scale !== 1) style.sizeScale = o.scale;
      }
    }
    return style;
  }

  /** 把缓冲区的文字收成一个段落。tight = true 表示由 <br> 触发（诗歌 / 硬换行，段后不留空）。 */
  private flush(tight: boolean = false): number {
    const text = this.buf;
    this.buf = '';
    this.pendingSpace = false;
    const runs = this.runs;
    this.runs = [];
    if (!text.trim()) {
      this.pendingAnchors = [];
      return -1;
    }
    const style = this.currentStyle();
    if (tight) {
      style.spaceAfterEm = 0;
    }
    const block: TextBlock = {
      kind: 'text',
      start: 0,
      text: text,
      style: style,
      runs: runs,
      anchor: ''
    };
    this.blocks.push(block);
    const index = this.blocks.length - 1;
    for (let i = 0; i < this.pendingAnchors.length; i++) {
      if (this.anchors[this.pendingAnchors[i]] === undefined) {
        this.anchors[this.pendingAnchors[i]] = index;
      }
    }
    this.pendingAnchors = [];
    return index;
  }

  private cssAlign(node: XmlNode): BlockAlign | '' {
    const css = parseCss(attr(node, 'style'));
    const a = (css['text-align'] || attr(node, 'align') || '').toLowerCase();
    if (a.indexOf('center') >= 0) return 'center';
    if (a.indexOf('right') >= 0 || a.indexOf('end') >= 0) return 'end';
    if (a.indexOf('justify') >= 0) return 'justify';
    if (a.indexOf('left') >= 0 || a.indexOf('start') >= 0) return 'start';
    return '';
  }

  private cssEm(node: XmlNode, key: string): number {
    const css = parseCss(attr(node, 'style'));
    const m = /^([\d.]+)(em|rem|%)$/i.exec(css[key] || '');
    if (!m) return 0;
    const n = parseFloat(m[1]);
    if (isNaN(n)) return 0;
    return m[2] === '%' ? n / 100 : n;
  }

  private cssFlag(node: XmlNode, key: string, value: string): boolean {
    const css = parseCss(attr(node, 'style'));
    return (css[key] || '').toLowerCase().indexOf(value) >= 0;
  }

  private cssSizeScale(node: XmlNode): number {
    const css = parseCss(attr(node, 'style'));
    const m = /^([\d.]+)(em|rem|%)$/i.exec(css['font-size'] || '');
    if (!m) return 1;
    const n = parseFloat(m[1]);
    if (isNaN(n) || n <= 0) return 1;
    const scale = m[2] === '%' ? n / 100 : n;
    return Math.min(1.6, Math.max(0.7, scale));
  }

  private cssBold(node: XmlNode): boolean {
    const w = parseCss(attr(node, 'style'))['font-weight'] || '';
    return w === 'bold' || w === 'bolder' || (parseInt(w, 10) >= 600 && parseInt(w, 10) <= 900);
  }

  private openAnchor(node: XmlNode): void {
    const id = attr(node, 'id');
    if (id) this.pendingAnchors.push(id);
  }

  private applyInline(node: XmlNode): InlineState {
    const saved: InlineState = {
      bold: this.inline.bold, italic: this.inline.italic, underline: this.inline.underline,
      strike: this.inline.strike, link: this.inline.link, script: this.inline.script
    };
    const name = node.name;
    if (name === 'b' || name === 'strong' || name === 'mark') this.inline.bold = true;
    if (name === 'i' || name === 'em' || name === 'cite' || name === 'var' || name === 'dfn') this.inline.italic = true;
    if (name === 'u' || name === 'ins') this.inline.underline = true;
    if (name === 's' || name === 'strike' || name === 'del') this.inline.strike = true;
    if (name === 'sup') this.inline.script = 'sup';
    if (name === 'sub') this.inline.script = 'sub';
    if (name === 'a') this.inline.link = attr(node, 'href');
    if (this.cssBold(node)) this.inline.bold = true;
    if (this.cssFlag(node, 'font-style', 'italic')) this.inline.italic = true;
    if (this.cssFlag(node, 'text-decoration', 'underline')) this.inline.underline = true;
    if (this.cssFlag(node, 'text-decoration', 'line-through')) this.inline.strike = true;
    return saved;
  }

  private pushRun(start: number, end: number): void {
    const st = this.inline;
    const last = this.runs.length > 0 ? this.runs[this.runs.length - 1] : null;
    if (last && last.end === start && last.bold === st.bold && last.italic === st.italic &&
      last.underline === st.underline && last.strike === st.strike && last.link === st.link &&
      last.script === st.script) {
      last.end = end;
      return;
    }
    this.runs.push({
      start: start, end: end, bold: st.bold, italic: st.italic, underline: st.underline,
      strike: st.strike, link: st.link, script: st.script as InlineRun['script']
    });
  }

  private appendText(raw: string): void {
    if (!raw) return;
    const start = this.buf.length;
    this.append(raw);
    if (this.buf.length > start) {
      this.pushRun(start, this.buf.length);
    }
  }

  private addImage(node: XmlNode): void {
    const src = attr(node, 'src') || attr(node, 'data-src') || attr(node, 'data-original');
    if (!src) return;
    let resolved = '';
    if (this.allowRemote && /^https?:\/\//i.test(src)) {
      // 订阅文章：图片是远程绝对地址，下载后由阅读会话按本地路径解码
      resolved = src;
    } else {
      if (!IMAGE_EXT_RE.test(src)) return;
      resolved = resolveHref(this.baseDir, src);
    }
    if (!resolved) return;
    this.flush();
    const block: ImageBlock = {
      kind: 'image', start: 0, src: resolved, width: 0, height: 0, alt: attr(node, 'alt'), anchor: ''
    };
    const w = parseInt(attr(node, 'width'), 10);
    const h = parseInt(attr(node, 'height'), 10);
    if (w > 0 && h > 0) {
      block.width = w;
      block.height = h;
    }
    this.blocks.push(block);
    if (this.images.indexOf(resolved) < 0) this.images.push(resolved);
  }

  /** 连续的空段落、紧跟在标题 / 图片后面的空段落都不重复留白。 */
  private addGap(): void {
    const prev = this.blocks.length > 0 ? this.blocks[this.blocks.length - 1] : null;
    if (!prev) return;
    if (prev.kind === 'gap' || prev.kind === 'rule' || prev.kind === 'image') return;
    if (prev.kind === 'text' && prev.style.role !== 'para' && prev.style.role !== 'li') return;
    const gap: GapBlock = { kind: 'gap', start: 0, lines: 0.7 };
    this.blocks.push(gap);
  }

  private emitTable(): void {
    const rows = this.rowText;
    this.rowText = [];
    for (let r = 0; r < rows.length; r++) {
      const cells = rows[r];
      if (cells.length === 0) continue;
      const style = defaultStyle('para');
      style.indentFirst = false;
      style.spaceAfterEm = 0.12;
      style.sizeScale = 0.96;
      this.blocks.push({ kind: 'text', start: 0, text: cells.join(' ｜ '), style: style, runs: [], anchor: '' } as TextBlock);
    }
    if (rows.length > 0) {
      this.blocks.push({ kind: 'gap', start: 0, lines: 0.5 } as GapBlock);
    }
  }

  walk(node: XmlNode): void {
    for (let i = 0; i < node.children.length; i++) {
      this.visit(node.children[i]);
    }
  }

  visit(node: XmlNode): void {
    const name = node.name;
    if (name === '#text') {
      this.appendText(node.text);
      return;
    }
    if (SKIP_ELEMENTS[name]) return;
    if (attr(node, 'epub:type').toLowerCase().indexOf('pagebreak') >= 0) return;
    if (name === 'br') {
      if (this.inPre > 0) {
        this.buf += '\n';
      } else {
        this.flush(true);
      }
      return;
    }
    if (name === 'img' || name === 'image') {
      this.addImage(node);
      // 有些转换工具写成 <img ...></img>，解析器会把后续正文挂到 img 下；
      // 图片本身已经入块，这里再走一遍子节点，避免整章从第一张图后消失。
      if (node.children.length > 0) this.walk(node);
      return;
    }
    if (name === 'hr') {
      this.flush();
      const rule: RuleBlock = { kind: 'rule', start: 0 };
      this.blocks.push(rule);
      return;
    }
    if (name === 'math') {
      const alt = attr(node, 'alttext');
      if (alt) this.appendText(' ' + alt + ' ');
      return;
    }

    // —— 表格：拉平成「单元格 ｜ 单元格」的行。单元格里的 p / 行内标签仍按常规处理，最后统一收进单元格 ——
    if (name === 'table') {
      if (this.inTable > 0) return;
      this.flush();
      this.inTable++;
      this.walk(node);
      this.cellText = [];
      this.flush();
      this.inTable--;
      this.emitTable();
      return;
    }
    if (this.inTable > 0) {
      if (name === 'tr') {
        this.cellText = [];
        this.walk(node);
        if (this.cellText.length > 0) this.rowText.push(this.cellText);
        this.cellText = [];
        return;
      }
      if (name === 'td' || name === 'th') {
        const before = this.blocks.length;
        this.walk(node);
        this.flush();
        const parts: string[] = [];
        for (let i = before; i < this.blocks.length; i++) {
          const b = this.blocks[i];
          if (b.kind === 'text' && b.text.trim()) parts.push(b.text.trim());
        }
        this.blocks.length = before;
        this.cellText.push(parts.join(' '));
        return;
      }
      if (name === 'caption' || name === 'colgroup' || name === 'col' || name === 'thead' ||
        name === 'tbody' || name === 'tfoot') {
        return;
      }
    }

    if (!BLOCK_ELEMENTS[name]) {
      // 行内元素
      this.openAnchor(node);
      const saved = this.applyInline(node);
      this.walk(node);
      this.inline = saved;
      return;
    }

    // —— 块级元素 ——
    this.flush();
    const frameStart = this.blocks.length;
    this.openAnchor(node);
    if (CONTAINER_ELEMENTS[name]) {
      this.walk(node);
      this.flush();
      return;
    }
    if (name === 'center') {
      this.overrides.push({ align: 'center', indentLeftEm: 0, bold: false, scale: 1 });
      this.walk(node);
      this.flush();
      this.overrides.pop();
      return;
    }
    if (name === 'p' || name === 'div' || name === 'dt' || name === 'dd' || name === 'figcaption' || name === 'address') {
      if (name === 'figcaption') this.heading = 0;
      this.overrides.push({
        align: this.cssAlign(node),
        indentLeftEm: this.cssEm(node, 'margin-left'),
        bold: this.cssBold(node),
        scale: this.cssSizeScale(node)
      });
      this.walk(node);
      this.flush();
      this.overrides.pop();
      if (name === 'figcaption' && this.blocks.length > frameStart) {
        const last = this.blocks[this.blocks.length - 1];
        if (last.kind === 'text' && last.style.role === 'para') {
          last.style = defaultStyle('caption');
        }
      }
      this.markEmpty(node, frameStart);
      return;
    }
    if (/^h[1-6]$/.test(name)) {
      this.heading = parseInt(name.charAt(1), 10);
      this.walk(node);
      this.flush();
      this.heading = 0;
      return;
    }
    if (name === 'blockquote') {
      this.quoteDepth++;
      this.walk(node);
      this.flush();
      this.quoteDepth--;
      return;
    }
    if (name === 'ul' || name === 'ol') {
      this.listDepth++;
      this.ordered.push(name === 'ol');
      this.counters.push(0);
      this.walk(node);
      this.flush();
      this.listDepth--;
      this.ordered.pop();
      this.counters.pop();
      return;
    }
    if (name === 'li') {
      if (this.listDepth > 0) {
        const idx = this.listDepth - 1;
        this.counters[idx] = (this.counters[idx] || 0) + 1;
        const marker = this.ordered[idx] ? `${this.counters[idx]}. ` : (this.listDepth === 1 ? '\u2022 ' : '\u25E6 ');
        this.appendText(marker);
      }
      this.walk(node);
      this.flush();
      return;
    }
    if (name === 'pre') {
      this.inPre++;
      // pre 里保留换行：按行拆成多个紧凑块
      this.walk(node);
      const raw = this.buf;
      this.buf = '';
      this.runs = [];
      const lines = dedentLines(raw);
      for (let i = 0; i < lines.length; i++) {
        const line = lines[i];
        if (!line.trim()) continue;
        this.blocks.push({
          kind: 'text', start: 0, text: line.replace(/\t/g, '    '), style: defaultStyle('code'), runs: [], anchor: ''
        } as TextBlock);
      }
      this.inPre--;
      return;
    }
    this.walk(node);
    this.flush();
  }

  /** 元素结束时一个块都没产出 → 视为空段落，留一点空白。 */
  private markEmpty(node: XmlNode, frameStart: number): void {
    if (this.blocks.length > frameStart) return;
    if (node.name === 'p' || node.name === 'div') {
      this.addGap();
    }
  }

  result(): HtmlConvertResult {
    this.flush();
    return { blocks: this.blocks, anchors: this.anchors, images: this.images };
  }
}

/** XHTML 源码 → 内容块。baseDir 是该文件相对书籍根目录的目录（如 "OEBPS/text"）。 */
export function htmlToBlocks(src: string, baseDir: string, allowRemoteImages: boolean = false): HtmlConvertResult {
  const body = parseHtml(src);
  const conv = new Converter(baseDir, allowRemoteImages);
  conv.walk(body);
  return conv.result();
}

/** 把 anchors 里的块序号换成扁平偏移（必须在 flattenBlocks 之后调用）。 */
export function resolveAnchors(result: HtmlConvertResult): Record<string, number> {
  const out: Record<string, number> = {};
  const keys = Object.keys(result.anchors);
  for (let i = 0; i < keys.length; i++) {
    const idx = result.anchors[keys[i]];
    out[keys[i]] = idx >= 0 && idx < result.blocks.length ? result.blocks[idx].start : 0;
  }
  return out;
}
