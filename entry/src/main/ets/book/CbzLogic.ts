/**
 * CBZ 漫画包纯 TypeScript 工具：识别图片扩展名、忽略系统垃圾目录、按自然数顺序排列页码并生成章节列表。
 * 宿主机单测可以直接导入。
 */
import { TocEntry } from './Blocks';

export function isComicImageName(name: string): boolean {
  const lower = (name || '').toLowerCase();
  if (!lower) return false;
  if (lower.indexOf('__macosx/') >= 0 || lower.indexOf('/.') >= 0 || lower.charAt(0) === '.') {
    return false;
  }
  return lower.endsWith('.jpg') ||
    lower.endsWith('.jpeg') ||
    lower.endsWith('.png') ||
    lower.endsWith('.webp') ||
    lower.endsWith('.gif') ||
    lower.endsWith('.bmp');
}

/** 自然排序：ch2.jpg 排在 ch10.jpg 前面。 */
export function naturalCompare(a: string, b: string): number {
  let ia = 0;
  let ib = 0;
  const la = a.length;
  const lb = b.length;
  while (ia < la && ib < lb) {
    const ca = a.charCodeAt(ia);
    const cb = b.charCodeAt(ib);
    const da = ca >= 48 && ca <= 57;
    const db = cb >= 48 && cb <= 57;
    if (da && db) {
      let ja = ia;
      while (ja < la && a.charCodeAt(ja) >= 48 && a.charCodeAt(ja) <= 57) ja++;
      let jb = ib;
      while (jb < lb && b.charCodeAt(jb) >= 48 && b.charCodeAt(jb) <= 57) jb++;
      const na = parseInt(a.substring(ia, ja), 10);
      const nb = parseInt(b.substring(ib, jb), 10);
      if (na !== nb) return na - nb;
      const lenDiff = (ja - ia) - (jb - ib);
      if (lenDiff !== 0) return lenDiff;
      ia = ja;
      ib = jb;
    } else {
      const laCh = a.charAt(ia).toLowerCase();
      const lbCh = b.charAt(ib).toLowerCase();
      if (laCh !== lbCh) return laCh < lbCh ? -1 : 1;
      ia++;
      ib++;
    }
  }
  return (la - ia) - (lb - ib);
}

export interface ComicSection {
  title: string;
  images: string[];
}

export interface BuiltComic {
  sections: ComicSection[];
  toc: TocEntry[];
  firstImage: string;
}

/**
 * 过滤并按自然序排列所有图片路径，再按子目录（或每 24 页一组）拆章节，确保翻页与 TOC 响应迅速。
 */
export function buildComicSections(relativePaths: string[]): BuiltComic {
  const valid: string[] = [];
  for (let i = 0; i < relativePaths.length; i++) {
    const p = relativePaths[i];
    if (isComicImageName(p)) valid.push(p);
  }
  valid.sort(naturalCompare);
  if (valid.length === 0) {
    return { sections: [], toc: [], firstImage: '' };
  }

  const groupOrder: string[] = [];
  const groups: Map<string, string[]> = new Map();
  for (let i = 0; i < valid.length; i++) {
    const p = valid[i];
    const slash = p.lastIndexOf('/');
    const dir = slash > 0 ? p.substring(0, slash) : '';
    let bucket = groups.get(dir);
    if (!bucket) {
      bucket = [];
      groups.set(dir, bucket);
      groupOrder.push(dir);
    }
    bucket.push(p);
  }

  const sections: ComicSection[] = [];
  const toc: TocEntry[] = [];
  const PAGE_CHUNK = 24;

  for (let g = 0; g < groupOrder.length; g++) {
    const dir = groupOrder[g];
    const imgs = groups.get(dir) || [];
    const baseLabel = dir ? dir.substring(dir.lastIndexOf('/') + 1) : '正片';
    for (let start = 0; start < imgs.length; start += PAGE_CHUNK) {
      const slice = imgs.slice(start, start + PAGE_CHUNK);
      const chIndex = sections.length;
      const partIdx = Math.floor(start / PAGE_CHUNK) + 1;
      const multiPart = imgs.length > PAGE_CHUNK;
      const title = multiPart
        ? `${baseLabel} (${start + 1}-${start + slice.length})`
        : baseLabel;
      sections.push({ title: title, images: slice });
      toc.push({
        title: title,
        chapter: chIndex,
        href: '',
        fragment: '',
        level: partIdx === 1 ? 0 : 1,
        children: []
      });
    }
  }

  return { sections: sections, toc: toc, firstImage: valid[0] };
}
