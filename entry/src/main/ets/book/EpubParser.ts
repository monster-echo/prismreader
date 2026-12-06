/**
 * EPUB 结构解析：container.xml / content.opf / nav.xhtml / toc.ncx。纯 TypeScript。
 * 只读「阅读需要」的那部分：元数据、阅读顺序（spine）、封面、目录。
 */
import { TocEntry } from './Blocks';
import { XmlNode, attr, findNode, findNodes, innerText, parseXml } from './XmlParser';
import { resolveHref } from './HtmlToBlocks';

export interface EpubMetadata {
  title: string;
  author: string;
  description: string;
  language: string;
  publisher: string;
  /** dc:subject，EPUB 的内容分类 */
  subjects: string[];
}

export interface SpineItem {
  idref: string;
  /** 相对书籍根目录的规范路径 */
  href: string;
  mediaType: string;
  /** linear="no" 的条目（封面页、注释页等），默认不参与连续翻页 */
  linear: boolean;
}

export interface EpubPackage {
  metadata: EpubMetadata;
  /** OPF 所在目录（相对根），根目录时为空串 */
  opfDir: string;
  /** idref → href（相对根目录），给 NCX / nav 的 href 匹配用 */
  manifestHrefs: Record<string, string>;
  spine: SpineItem[];
  /** 封面图片（相对根目录），没有则为空串 */
  cover: string;
  /** EPUB 3 nav 文档（相对根目录），没有则为空串 */
  navHref: string;
  /** EPUB 2 NCX（相对根目录），没有则为空串 */
  ncxHref: string;
  /** 全部图片资源（相对根目录），封面兜底时用 */
  images: string[];
}

const XHTML_TYPES: Record<string, boolean> = {
  'application/xhtml+xml': true, 'text/html': true, 'application/x-dtbook+xml': true
};

/** META-INF/container.xml → OPF 路径。 */
export function parseContainerXml(xml: string): string {
  const root = parseXml(xml);
  const rootfile = findNode(root, 'rootfile');
  if (rootfile) {
    const full = attr(rootfile, 'full-path');
    if (full) {
      try {
        return decodeURIComponent(full);
      } catch (_e) {
        return full;
      }
    }
  }
  return '';
}

function splitProperties(v: string): string[] {
  return v.split(/\s+/).filter((s: string): boolean => s.length > 0);
}

function firstText(root: XmlNode | null, name: string): string {
  const n = findNode(root, name);
  return n ? innerText(n).replace(/\s+/g, ' ').trim() : '';
}

export function parseOpf(xml: string): EpubPackage | null {
  const root = parseXml(xml);
  if (!root || !findNode(root, 'spine')) return null;
  const rawSubjects: string[] = [];
  const subjectNodes = findNodes(root, 'subject');
  for (let i = 0; i < subjectNodes.length; i++) {
    const text = innerText(subjectNodes[i]).replace(/\s+/g, ' ').trim();
    if (text) rawSubjects.push(text);
  }
  const metadata: EpubMetadata = {
    title: firstText(root, 'title') || '未命名',
    author: firstText(root, 'creator'),
    description: firstText(root, 'description'),
    language: firstText(root, 'language'),
    publisher: firstText(root, 'publisher'),
    subjects: rawSubjects
  };
  // 缺失标题统一成「未命名」，导入层会再用文件名兜底

  const metaCover = findNodes(root, 'meta').filter((n: XmlNode): boolean => attr(n, 'name') === 'cover');
  const coverId = metaCover.length > 0 ? attr(metaCover[0], 'content') : '';

  const manifestHrefs: Record<string, string> = {};
  const mediaTypes: Record<string, string> = {};
  const images: string[] = [];
  let cover = '';
  let navHref = '';
  let ncxHref = '';
  const items = findNodes(root, 'item');
  for (let i = 0; i < items.length; i++) {
    const item = items[i];
    const id = attr(item, 'id');
    const href = attr(item, 'href');
    const mediaType = attr(item, 'media-type');
    if (!id || !href) continue;
    manifestHrefs[id] = href;
    mediaTypes[id] = mediaType;
    if (mediaType.indexOf('image/') === 0) {
      if (splitProperties(attr(item, 'properties')).indexOf('cover-image') >= 0) {
        cover = href;
      }
      if (id === coverId) {
        cover = href;
      }
      images.push(href);
    }
    if (splitProperties(attr(item, 'properties')).indexOf('nav') >= 0) {
      navHref = href;
    }
    if (mediaType === 'application/x-dtbncx+xml') {
      ncxHref = href;
    }
  }

  const spineNode = findNode(root, 'spine');
  const tocId = spineNode ? attr(spineNode, 'toc') : '';
  if (!ncxHref && tocId && mediaTypes[tocId] === 'application/x-dtbncx+xml') {
    ncxHref = manifestHrefs[tocId] || '';
  }
  // guide <reference type="cover">
  const guideCover = findNodes(root, 'reference').filter((n: XmlNode): boolean => attr(n, 'type') === 'cover');
  if (guideCover.length > 0 && !cover) {
    const href = guideCover[0] ? attr(guideCover[0], 'href') : '';
    if (href && /\.(jpe?g|png|gif|webp)$/i.test(href)) cover = href;
  }

  const spine: SpineItem[] = [];
  const itemrefs = findNodes(root, 'itemref');
  for (let i = 0; i < itemrefs.length; i++) {
    const idref = attr(itemrefs[i], 'idref');
    const href = manifestHrefs[idref];
    if (!idref || !href) continue;
    spine.push({
      idref: idref,
      href: href,
      mediaType: mediaTypes[idref] || '',
      linear: attr(itemrefs[i], 'linear').toLowerCase() !== 'no'
    });
  }
  if (spine.length === 0) return null;
  if (!cover) {
    // 兜底：文件名里带 cover 的图片
    for (let i = 0; i < images.length; i++) {
      if (/cover/i.test(images[i])) {
        cover = images[i];
        break;
      }
    }
  }

  return {
    metadata: metadata,
    opfDir: '',
    manifestHrefs: manifestHrefs,
    spine: spine,
    cover: cover,
    navHref: navHref,
    ncxHref: ncxHref,
    images: images
  };
}

/**
 * 把包内相对 OPF 目录的路径统一成相对根目录。
 * 调用方在 parseOpf 之后拿着 container.xml 给出的 OPF 路径调用一次。
 */
export function relativizePackage(pkg: EpubPackage, opfPath: string): void {
  const slash = opfPath.lastIndexOf('/');
  pkg.opfDir = slash >= 0 ? opfPath.substring(0, slash) : '';
  const fix = (href: string): string => (href ? resolveHref(pkg.opfDir, href) : '');
  for (let i = 0; i < pkg.spine.length; i++) {
    pkg.spine[i].href = fix(pkg.spine[i].href);
  }
  const keys = Object.keys(pkg.manifestHrefs);
  for (let i = 0; i < keys.length; i++) {
    pkg.manifestHrefs[keys[i]] = fix(pkg.manifestHrefs[keys[i]]);
  }
  for (let i = 0; i < pkg.images.length; i++) {
    pkg.images[i] = fix(pkg.images[i]);
  }
  pkg.cover = fix(pkg.cover);
  pkg.navHref = fix(pkg.navHref);
  pkg.ncxHref = fix(pkg.ncxHref);
  if (!pkg.cover) {
    // 兜底：文件名里带 cover 的图片
    for (let i = 0; i < pkg.images.length; i++) {
      if (/cover/i.test(pkg.images[i])) {
        pkg.cover = pkg.images[i];
        break;
      }
    }
  }
}

/** 把 nav 文档里的目录项解析出来。baseDir 是 nav 文档所在目录（相对根）。 */
export function parseNavToc(xml: string, baseDir: string): TocEntry[] {
  const root = parseXml(xml);
  if (!root) return [];
  const navs = findNodes(root, 'nav');
  let nav: XmlNode | null = null;
  for (let i = 0; i < navs.length; i++) {
    if (attr(navs[i], 'type').indexOf('toc') >= 0) {
      nav = navs[i];
      break;
    }
  }
  if (!nav && navs.length > 0) nav = navs[0];
  const ol = findNode(nav, 'ol');
  if (!ol) return [];
  return parseNavList(ol, baseDir);
}

function parseNavList(ol: XmlNode, baseDir: string): TocEntry[] {
  const out: TocEntry[] = [];
  for (let i = 0; i < ol.children.length; i++) {
    const li = ol.children[i];
    if (li.name !== 'li') continue;
    let title = '';
    let href = '';
    let childOl: XmlNode | null = null;
    for (let k = 0; k < li.children.length; k++) {
      const c = li.children[k];
      if ((c.name === 'a' || c.name === 'span') && !title) {
        title = innerText(c);
        href = c.name === 'a' ? attr(c, 'href') : '';
      } else if (c.name === 'ol' && !childOl) {
        childOl = c;
      }
    }
    const entry: TocEntry = {
      title: title || '未命名',
      chapter: -1,
      href: '',
      fragment: '',
      level: 0,
      children: []
    };
    applyHref(entry, baseDir, href);
    if (childOl) entry.children = parseNavList(childOl, baseDir);
    out.push(entry);
  }
  return out;
}

function applyHref(entry: TocEntry, baseDir: string, href: string): void {
  if (!href) return;
  const hash = href.indexOf('#');
  const filePart = hash >= 0 ? href.substring(0, hash) : href;
  const frag = hash >= 0 ? href.substring(hash + 1) : '';
  entry.fragment = frag ? '#' + frag : '';
  entry.href = filePart ? resolveHref(baseDir, filePart) : '';
}

/** NCX（EPUB 2）目录。 */
export function parseNcxToc(xml: string, baseDir: string): TocEntry[] {
  const root = parseXml(xml);
  // parseXml 统一把标签名转成小写，所以这里是 navmap / navpoint
  const navMap = findNode(root, 'navmap');
  if (!navMap) return [];
  return parseNavPoints(navMap, baseDir);
}

function parseNavPoints(parent: XmlNode, baseDir: string): TocEntry[] {
  const out: TocEntry[] = [];
  for (let i = 0; i < parent.children.length; i++) {
    const np = parent.children[i];
    if (np.name !== 'navpoint') continue;
    const label = findNode(np, 'navlabel');
    const content = findNode(np, 'content');
    const entry: TocEntry = {
      title: label ? innerText(label) : '未命名',
      chapter: -1,
      href: '',
      fragment: '',
      level: 0,
      children: []
    };
    applyHref(entry, baseDir, content ? attr(content, 'src') : '');
    entry.children = parseNavPoints(np, baseDir);
    out.push(entry);
  }
  return out;
}

/**
 * 目录条目 → 章节序号。条目里的文件路径与 spine 里的 href 比对（忽略大小写差异的磁盘兜底不做）。
 * 指向不在 spine 里的条目（少数书的注释页）chapter 保持 -1，界面上置灰。
 */
export function matchTocToSpine(entries: TocEntry[], pkg: EpubPackage): void {
  const walk = (list: TocEntry[], level: number): void => {
    for (let i = 0; i < list.length; i++) {
      const e = list[i];
      const file = e.href;
      e.level = level;
      e.chapter = -1;
      for (let k = 0; k < pkg.spine.length; k++) {
        if (pkg.spine[k].href === file) {
          e.chapter = k;
          break;
        }
      }
      walk(e.children, level + 1);
    }
  };
  walk(entries, 0);
}

/** 深度优先摊平目录（带层级），给列表渲染用。 */
export function flattenToc(entries: TocEntry[]): TocEntry[] {
  const out: TocEntry[] = [];
  const walk = (list: TocEntry[]): void => {
    for (let i = 0; i < list.length; i++) {
      out.push(list[i]);
      walk(list[i].children);
    }
  };
  walk(entries);
  return out;
}

/** spine 里可以作为正文章节读取的条目。 */
export function isReadableSpineItem(item: SpineItem): boolean {
  return XHTML_TYPES[item.mediaType] || /\.x?html?$/i.test(item.href);
}

export interface ParsedLinkHref {
  /** 相对书籍根目录的文件路径（为空表示当前章节内锚点） */
  path: string;
  /** 不带 # 的锚点 id（为空表示跳到目标文件开头） */
  fragment: string;
  external: boolean;
  url: string;
}

/** 解析正文 `<a href="...">`：区分外链（http/https/mailto）与书籍内部相对路径 + #锚点。 */
export function parseLinkHref(baseDir: string, rawHref: string): ParsedLinkHref {
  const raw = (rawHref || '').trim();
  if (!raw) {
    return { path: '', fragment: '', external: false, url: '' };
  }
  if (/^(https?:|mailto:|tel:)/i.test(raw)) {
    return { path: '', fragment: '', external: true, url: raw };
  }
  const hash = raw.indexOf('#');
  const filePart = hash >= 0 ? raw.substring(0, hash) : raw;
  let frag = hash >= 0 ? raw.substring(hash + 1) : '';
  try {
    if (frag) frag = decodeURIComponent(frag);
  } catch (_e) {
    // 保留原始片段名
  }
  const path = filePart ? resolveHref(baseDir, filePart) : '';
  return { path: path, fragment: frag, external: false, url: '' };
}
