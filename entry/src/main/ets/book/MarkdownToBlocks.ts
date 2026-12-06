/**
 * 纯 TypeScript Markdown 解析与章节切分，生成阅读引擎通用的 SectionContent[] 与 TocEntry[]。
 * 支持 YAML Frontmatter 书名/作者、ATX 标题、加粗/斜体/行内代码/删除线/链接、引用块、列表、代码块、分隔线与图片占位。
 * 宿主机单测可以直接导入本模块。
 */
import {
  Block,
  BlockRole,
  ImageBlock,
  InlineRun,
  SectionContent,
  TextBlock,
  TocEntry,
  defaultStyle,
  flattenBlocks
} from './Blocks';

export interface MarkdownMeta {
  title: string;
  author: string;
  subjects: string[];
  bodyStart: number;
}

export interface MarkdownChapter {
  title: string;
  level: number;
  content: SectionContent;
  anchors: Map<string, number>;
  weight: number;
}

export interface ParsedMarkdown {
  meta: MarkdownMeta;
  chapters: MarkdownChapter[];
  toc: TocEntry[];
  linkTargets: Map<string, number>;
}

/** 从开头的 YAML Frontmatter 提取标题/作者/标签；没有时 bodyStart 为 0。 */
export function parseMarkdownFrontmatter(raw: string): MarkdownMeta {
  const out: MarkdownMeta = { title: '', author: '', subjects: [], bodyStart: 0 };
  const text = raw.charCodeAt(0) === 0xFEFF ? raw.substring(1) : raw;
  const offset = raw.charCodeAt(0) === 0xFEFF ? 1 : 0;
  if (text.indexOf('---\n') !== 0 && text.indexOf('---\r\n') !== 0) {
    return out;
  }
  const firstNl = text.indexOf('\n');
  const closeIdx = text.indexOf('\n---', firstNl + 1);
  if (closeIdx < 0) return out;
  const block = text.substring(firstNl + 1, closeIdx);
  const lines = block.split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const colon = line.indexOf(':');
    if (colon <= 0) continue;
    const key = line.substring(0, colon).trim().toLowerCase();
    const val = line.substring(colon + 1).trim().replace(/^['"]|['"]$/g, '');
    if (!val) continue;
    if (key === 'title') out.title = val;
    else if (key === 'author') out.author = val;
    else if (key === 'tags' || key === 'categories') {
      const cleaned = val.replace(/^\[|\]$/g, '');
      const parts = cleaned.split(',');
      for (let k = 0; k < parts.length; k++) {
        const s = parts[k].trim().replace(/^['"]|['"]$/g, '');
        if (s && out.subjects.indexOf(s) < 0) out.subjects.push(s);
      }
    }
  }
  let afterClose = closeIdx + 4;
  if (afterClose < text.length && text.charAt(afterClose) === '\r') afterClose++;
  if (afterClose < text.length && text.charAt(afterClose) === '\n') afterClose++;
  out.bodyStart = offset + afterClose;
  return out;
}

export function slugifyHeading(text: string): string {
  return text
    .trim()
    .toLowerCase()
    .replace(/[^\u4e00-\u9fa5a-z0-9\s-]/g, '')
    .replace(/\s+/g, '-')
    .replace(/^-+|-+$/g, '');
}

interface ParsedInline {
  text: string;
  runs: InlineRun[];
}

interface InlineState {
  bold: boolean;
  italic: boolean;
  underline: boolean;
  strike: boolean;
}

/** 解析行内 Markdown 语法：**bold**、*italic*、`code`、~~strike~~、[label](href)。 */
export function parseInlineMarkdown(src: string, inherited?: InlineState): ParsedInline {
  const st: InlineState = inherited || { bold: false, italic: false, underline: false, strike: false };
  let outText = '';
  const runs: InlineRun[] = [];
  let i = 0;
  const n = src.length;

  const appendRun = (start: number, end: number, nextState: InlineState, link: string): void => {
    if (end <= start) return;
    runs.push({
      start: start,
      end: end,
      bold: nextState.bold,
      italic: nextState.italic,
      underline: nextState.underline || Boolean(link),
      strike: nextState.strike,
      link: link,
      script: 'none'
    });
  };

  let plainStart = 0;
  const flushPlain = (): void => {
    if (outText.length > plainStart) {
      appendRun(plainStart, outText.length, st, '');
    }
    plainStart = outText.length;
  };

  const appendSub = (sub: string, nextState: InlineState, link: string): void => {
    flushPlain();
    const start = outText.length;
    outText += sub;
    const end = outText.length;
    appendRun(start, end, nextState, link);
    plainStart = end;
  };

  while (i < n) {
    const ch = src.charAt(i);
    // 反斜杠转义
    if (ch === '\\' && i + 1 < n) {
      outText += src.charAt(i + 1);
      i += 2;
      continue;
    }
    // 行内代码 `...`
    if (ch === '`') {
      const end = src.indexOf('`', i + 1);
      if (end > i) {
        appendSub(src.substring(i + 1, end), st, '');
        i = end + 1;
        continue;
      }
    }
    // 链接 [text](url)
    if (ch === '[') {
      const mid = src.indexOf('](', i + 1);
      if (mid > i) {
        const close = src.indexOf(')', mid + 2);
        if (close > mid + 2) {
          const label = src.substring(i + 1, mid) || src.substring(mid + 2, close).trim();
          const url = src.substring(mid + 2, close).trim();
          appendSub(label, {
            bold: st.bold,
            italic: st.italic,
            underline: true,
            strike: st.strike
          }, url);
          i = close + 1;
          continue;
        }
      }
    }
    // 加粗 **...** / __...__
    if ((ch === '*' || ch === '_') && i + 1 < n && src.charAt(i + 1) === ch) {
      const marker = ch + ch;
      const end = src.indexOf(marker, i + 2);
      if (end > i + 2) {
        flushPlain();
        const inner = parseInlineMarkdown(src.substring(i + 2, end), {
          bold: true,
          italic: st.italic,
          underline: st.underline,
          strike: st.strike
        });
        const base = outText.length;
        outText += inner.text;
        for (let k = 0; k < inner.runs.length; k++) {
          const r = inner.runs[k];
          runs.push({
            start: base + r.start,
            end: base + r.end,
            bold: true,
            italic: r.italic,
            underline: r.underline,
            strike: r.strike,
            link: r.link,
            script: r.script
          });
        }
        plainStart = outText.length;
        i = end + 2;
        continue;
      }
    }
    // 删除线 ~~...~~
    if (ch === '~' && i + 1 < n && src.charAt(i + 1) === '~') {
      const end = src.indexOf('~~', i + 2);
      if (end > i + 2) {
        flushPlain();
        const inner = parseInlineMarkdown(src.substring(i + 2, end), {
          bold: st.bold,
          italic: st.italic,
          underline: st.underline,
          strike: true
        });
        const base = outText.length;
        outText += inner.text;
        for (let k = 0; k < inner.runs.length; k++) {
          const r = inner.runs[k];
          runs.push({
            start: base + r.start,
            end: base + r.end,
            bold: r.bold,
            italic: r.italic,
            underline: r.underline,
            strike: true,
            link: r.link,
            script: r.script
          });
        }
        plainStart = outText.length;
        i = end + 2;
        continue;
      }
    }
    // 斜体 *...* 或 _..._（避免拆断 snake_case）
    if (ch === '*' || (ch === '_' && (i === 0 || !/[a-z0-9]/i.test(src.charAt(i - 1))))) {
      const end = src.indexOf(ch, i + 1);
      if (end > i + 1 && (ch !== '_' || end + 1 >= n || !/[a-z0-9]/i.test(src.charAt(end + 1)))) {
        flushPlain();
        const inner = parseInlineMarkdown(src.substring(i + 1, end), {
          bold: st.bold,
          italic: true,
          underline: st.underline,
          strike: st.strike
        });
        const base = outText.length;
        outText += inner.text;
        for (let k = 0; k < inner.runs.length; k++) {
          const r = inner.runs[k];
          runs.push({
            start: base + r.start,
            end: base + r.end,
            bold: r.bold,
            italic: true,
            underline: r.underline,
            strike: r.strike,
            link: r.link,
            script: r.script
          });
        }
        plainStart = outText.length;
        i = end + 1;
        continue;
      }
    }
    outText += ch;
    i++;
  }
  flushPlain();

  return { text: outText, runs: runs };
}

function headingRole(level: number): BlockRole {
  if (level <= 1) return 'h1';
  if (level === 2) return 'h2';
  if (level === 3) return 'h3';
  return 'h4';
}

function makeTextBlock(role: BlockRole, line: string, anchor: string = ''): TextBlock {
  const style = defaultStyle(role);
  if (role === 'code') {
    return {
      kind: 'text',
      start: 0,
      text: line,
      style: style,
      runs: [],
      anchor: anchor
    };
  }
  const parsed = parseInlineMarkdown(line);
  return {
    kind: 'text',
    start: 0,
    text: parsed.text,
    style: style,
    runs: parsed.runs,
    anchor: anchor
  };
}

interface PendingSection {
  title: string;
  level: number;
  blocks: Block[];
  anchors: Map<string, number>;
}

/** 整篇 Markdown 拆分成章节 + 目录 + 块列表。 */
export function parseMarkdown(raw: string, fallbackTitle: string): ParsedMarkdown {
  const meta = parseMarkdownFrontmatter(raw);
  const body = meta.bodyStart > 0 ? raw.substring(meta.bodyStart) : (raw.charCodeAt(0) === 0xFEFF ? raw.substring(1) : raw);
  const lines = body.split(/\r?\n/);

  let hasH1 = false;
  let hasH2 = false;
  let fenceScan = false;
  for (let i = 0; i < lines.length; i++) {
    const t = lines[i].trimStart();
    if (t.indexOf('```') === 0 || t.indexOf('~~~') === 0) {
      fenceScan = !fenceScan;
      continue;
    }
    if (fenceScan) continue;
    if (/^#\s+/.test(t)) hasH1 = true;
    else if (/^##\s+/.test(t)) hasH2 = true;
  }
  const splitLevel = hasH1 ? 1 : (hasH2 ? 2 : 0);

  const rawSections: PendingSection[] = [];
  let cur: PendingSection = {
    title: meta.title || fallbackTitle || '正文',
    level: 1,
    blocks: [],
    anchors: new Map()
  };

  let inFence = false;
  let fenceMark = '';
  let fenceLines: string[] = [];
  let paraLines: string[] = [];

  const flushPara = (): void => {
    if (paraLines.length === 0) return;
    const joined = paraLines.join(' ').replace(/\s+/g, ' ').trim();
    paraLines = [];
    if (joined) {
      cur.blocks.push(makeTextBlock('para', joined));
    }
  };

  const pushSectionIfNonEmpty = (): void => {
    if (cur.blocks.length > 0) {
      rawSections.push(cur);
    }
  };

  for (let i = 0; i < lines.length; i++) {
    const rawLine = lines[i];
    const trimmed = rawLine.trim();

    if (inFence) {
      if (trimmed.indexOf(fenceMark) === 0) {
        cur.blocks.push(makeTextBlock('code', fenceLines.join('\n')));
        fenceLines = [];
        inFence = false;
        fenceMark = '';
      } else {
        fenceLines.push(rawLine);
      }
      continue;
    }

    if (trimmed.indexOf('```') === 0 || trimmed.indexOf('~~~') === 0) {
      flushPara();
      inFence = true;
      fenceMark = trimmed.substring(0, 3);
      fenceLines = [];
      continue;
    }

    if (!trimmed) {
      flushPara();
      continue;
    }

    // 分隔线 --- / *** / ___
    if (/^(\*{3,}|-{3,}|_{3,})$/.test(trimmed)) {
      flushPara();
      cur.blocks.push({ kind: 'rule', start: 0 });
      continue;
    }

    // 独立图片行 ![alt](src)
    const imgMatch = /^!\[([^\]]*)\]\(([^)\s]+)(?:\s+"[^"]*")?\)\s*$/.exec(trimmed);
    if (imgMatch) {
      flushPara();
      const src = imgMatch[2].trim();
      const alt = imgMatch[1].trim();
      if (/^https?:\/\//i.test(src)) {
        cur.blocks.push(makeTextBlock('para', alt ? `[图：${alt}]` : '[网络图片]'));
      } else {
        const imgBlk: ImageBlock = {
          kind: 'image',
          start: 0,
          src: src,
          width: 0,
          height: 0,
          alt: alt,
          anchor: ''
        };
        cur.blocks.push(imgBlk);
      }
      continue;
    }

    // ATX 标题 #..######
    const headMatch = /^(#{1,6})\s+(.+?)\s*#*\s*$/.exec(trimmed);
    if (headMatch) {
      flushPara();
      const lvl = headMatch[1].length;
      const headingText = headMatch[2].trim();
      if (!meta.title && lvl === 1) {
        meta.title = headingText;
      }
      if (splitLevel > 0 && lvl <= splitLevel) {
        pushSectionIfNonEmpty();
        cur = { title: headingText, level: lvl, blocks: [], anchors: new Map() };
      }
      const slug = slugifyHeading(headingText);
      const blkIdx = cur.blocks.length;
      if (slug && !cur.anchors.has(slug)) {
        cur.anchors.set(slug, blkIdx);
      }
      cur.blocks.push(makeTextBlock(headingRole(lvl), headingText, slug));
      continue;
    }

    // 引用块 > ...
    if (trimmed.indexOf('>') === 0) {
      flushPara();
      const q = trimmed.replace(/^>+\s?/, '');
      cur.blocks.push(makeTextBlock('quote', q));
      continue;
    }

    // 列表 - / * / + / 1.
    const liMatch = /^([-*+]|\d+[.)])\s+(.+)$/.exec(trimmed);
    if (liMatch) {
      flushPara();
      const prefix = /^\d/.test(liMatch[1]) ? `${liMatch[1]} ` : '• ';
      cur.blocks.push(makeTextBlock('li', prefix + liMatch[2]));
      continue;
    }

    paraLines.push(trimmed);
  }
  flushPara();
  if (inFence && fenceLines.length > 0) {
    cur.blocks.push(makeTextBlock('code', fenceLines.join('\n')));
  }
  pushSectionIfNonEmpty();

  if (rawSections.length === 0) {
    rawSections.push({
      title: meta.title || fallbackTitle || '正文',
      level: 1,
      blocks: [makeTextBlock('para', '（空文档）')],
      anchors: new Map()
    });
  }

  const chapters: MarkdownChapter[] = [];
  const toc: TocEntry[] = [];
  const linkTargets: Map<string, number> = new Map();
  for (let i = 0; i < rawSections.length; i++) {
    const s = rawSections[i];
    const flat = flattenBlocks(s.blocks);
    const anchors: Map<string, number> = new Map();
    s.anchors.forEach((blkIdx: number, slug: string): void => {
      const start = blkIdx >= 0 && blkIdx < s.blocks.length ? s.blocks[blkIdx].start : 0;
      anchors.set(slug, start);
      if (!linkTargets.has(slug)) linkTargets.set(slug, i);
    });
    const content: SectionContent = {
      index: i,
      title: s.title,
      blocks: s.blocks,
      textLength: flat.length
    };
    chapters.push({
      title: s.title,
      level: s.level,
      content: content,
      anchors: anchors,
      weight: Math.max(120, flat.length)
    });
    toc.push({
      title: s.title,
      chapter: i,
      href: '',
      fragment: '',
      level: s.level === 1 ? 0 : 1,
      children: []
    });
  }

  return {
    meta: meta,
    chapters: chapters,
    toc: toc,
    linkTargets: linkTargets
  };
}
