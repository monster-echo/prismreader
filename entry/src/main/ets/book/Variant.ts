import { Block, SectionContent, TextBlock, TocEntry } from './Blocks';

/**
 * 繁简转换：OpenCC 字表 + 短语表，纯 TS，可在宿主机单测。
 *
 * 约束：只使用「等长」映射（生字表时已过滤），所以转换后文本的字符数与扁平偏移不变，
 * 书签 / 划线 / 阅读位置都不需要重算。
 */
export type VariantMode = 'off' | 't2s' | 's2t';

export interface VariantDict {
  chars: Record<string, string>;
  phrases: Record<string, string>;
  /** 短语最大字数，用于最长匹配 */
  maxPhrase: number;
}

export function buildVariantDict(chars: Record<string, string>, phrases: Record<string, string>): VariantDict {
  let maxPhrase = 0;
  for (const key of Object.keys(phrases)) {
    if (key.length > maxPhrase) {
      maxPhrase = key.length;
    }
  }
  return { chars: chars, phrases: phrases, maxPhrase: maxPhrase };
}

/** 最长匹配短语，其次逐字；没有命中就原样保留。 */
export function convertVariant(text: string, dict: VariantDict | null): string {
  if (!dict || text.length === 0) {
    return text;
  }
  let out = '';
  let i = 0;
  while (i < text.length) {
    let hit = '';
    if (dict.maxPhrase > 1) {
      const limit = Math.min(dict.maxPhrase, text.length - i);
      for (let len = limit; len >= 2; len--) {
        const word = text.substring(i, i + len);
        const mapped = dict.phrases[word];
        if (mapped !== undefined) {
          hit = mapped;
          i += len;
          break;
        }
      }
    }
    if (hit.length > 0) {
      out += hit;
      continue;
    }
    const ch = text.charAt(i);
    out += dict.chars[ch] !== undefined ? dict.chars[ch] : ch;
    i++;
  }
  return out;
}

/** 章节内容整体转换：正文块与章节标题，块起始偏移与行内样式保持不变。 */
export function convertSection(section: SectionContent, dict: VariantDict | null): SectionContent {
  if (!dict) {
    return section;
  }
  const blocks: Block[] = [];
  for (const block of section.blocks) {
    if (block.kind === 'text') {
      const tb = block as TextBlock;
      const converted: TextBlock = {
        kind: 'text',
        start: tb.start,
        text: convertVariant(tb.text, dict),
        style: tb.style,
        runs: tb.runs,
        anchor: tb.anchor
      };
      blocks.push(converted);
    } else {
      blocks.push(block);
    }
  }
  const next: SectionContent = {
    index: section.index,
    title: convertVariant(section.title, dict),
    blocks: blocks,
    textLength: section.textLength
  };
  return next;
}

/** 目录条目：只换标题，章节索引 / 锚点不动。 */
export function convertToc(entries: TocEntry[], dict: VariantDict | null): TocEntry[] {
  if (!dict) {
    return entries;
  }
  const out: TocEntry[] = [];
  for (const entry of entries) {
    out.push({
      title: convertVariant(entry.title, dict),
      chapter: entry.chapter,
      href: entry.href,
      fragment: entry.fragment,
      level: entry.level,
      children: convertToc(entry.children, dict)
    });
  }
  return out;
}
