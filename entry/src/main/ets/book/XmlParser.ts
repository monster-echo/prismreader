/**
 * 极简 XML / HTML 解析器。纯 TypeScript，不依赖平台 API。
 *
 * - parseXml：用于 EPUB 的 container.xml / content.opf / nav / ncx 这类结构良好的文件；
 *   处理声明、注释、CDATA、DOCTYPE、实体与命名空间前缀。
 * - parseHtml：用于 EPUB 正文 XHTML。现实中的 EPUB 不总是良构的，这里做容错：
 *   空元素（br/img/hr…）、可省略的结束标签（p/li/tr/td…）、script/style 原始文本、大小写不敏感。
 */

export interface XmlAttr {
  name: string;
  value: string;
}

export interface XmlNode {
  /** 小写、去掉命名空间前缀之后的标签名；根节点名为 '#root' */
  name: string;
  attrs: XmlAttr[];
  children: XmlNode[];
  /** 只有文本节点才会被塞进 text；原始文本（script/style）放在 raw */
  text: string;
  raw: string;
}

type TokenType = 'text' | 'start' | 'end' | 'cdata' | 'raw';

interface Token {
  type: TokenType;
  name: string;
  attrs: XmlAttr[];
  text: string;
  selfClosing: boolean;
}

const NAMED_ENTITIES: Record<string, number> = {
  nbsp: 160, iexcl: 161, cent: 162, pound: 163, curren: 164, yen: 165, brvbar: 166, sect: 167,
  uml: 168, copy: 169, ordf: 170, laquo: 171, not: 172, shy: 173, reg: 174, macr: 175, deg: 176,
  plusmn: 177, sup2: 178, sup3: 179, acute: 180, micro: 181, para: 182, middot: 183, cedil: 184,
  sup1: 185, ordm: 186, raquo: 187, frac14: 188, frac12: 189, frac34: 190, iquest: 191,
  Agrave: 192, Aacute: 193, Acirc: 194, Atilde: 195, Auml: 196, Aring: 197, AElig: 198, Ccedil: 199,
  Egrave: 200, Eacute: 201, Ecirc: 202, Euml: 203, Igrave: 204, Iacute: 205, Icirc: 206, Iuml: 207,
  ETH: 208, Ntilde: 209, Ograve: 210, Oacute: 211, Ocirc: 212, Otilde: 213, Ouml: 214, times: 215,
  Oslash: 216, Ugrave: 217, Uacute: 218, Ucirc: 219, Uuml: 220, Yacute: 221, THORN: 222, szlig: 223,
  agrave: 224, aacute: 225, acirc: 226, atilde: 227, auml: 228, aring: 229, aelig: 230, ccedil: 231,
  egrave: 232, eacute: 233, ecirc: 234, euml: 235, igrave: 236, iacute: 237, icirc: 238, iuml: 239,
  eth: 240, ntilde: 241, ograve: 242, oacute: 243, ocirc: 244, otilde: 245, ouml: 246, divide: 247,
  oslash: 248, ugrave: 249, uacute: 250, ucirc: 251, uuml: 252, yacute: 253, thorn: 254, yuml: 255,
  quot: 34, amp: 38, apos: 39, lt: 60, gt: 62,
  OElig: 338, oelig: 339, Scaron: 352, scaron: 353, Yuml: 376, fnof: 402,
  circ: 710, tilde: 732, ensp: 8194, emsp: 8195, thinsp: 8201, zwnj: 8204, zwj: 8205,
  lrm: 8206, rlm: 8207, ndash: 8211, mdash: 8212, lsquo: 8216, rsquo: 8217, sbquo: 8218,
  ldquo: 8220, rdquo: 8221, bdquo: 8222, dagger: 8224, Dagger: 8225, bull: 8226,
  hellip: 8230, permil: 8240, prime: 8242, Prime: 8243, lsaquo: 8249, rsaquo: 8250,
  oline: 8254, frasl: 8260, euro: 8364, trade: 8482, larr: 8592, uarr: 8593, rarr: 8594, darr: 8595,
  minus: 8722, lowast: 8727, radic: 8730, infin: 8734, cap: 8745, cup: 8746, int: 8747,
  asymp: 8776, ne: 8800, equiv: 8801, le: 8804, ge: 8805, alpha: 945, beta: 946, gamma: 947,
  delta: 948, pi: 960, sigma: 963, omega: 969, Alpha: 913, Beta: 914, Gamma: 915, Delta: 916,
  Omega: 937, sdot: 8901, ldots: 8230, rdquor: 8221, ldquor: 8220
};

const VOID_ELEMENTS: Record<string, boolean> = {
  br: true, img: true, hr: true, meta: true, link: true, input: true, area: true, base: true,
  col: true, embed: true, param: true, source: true, track: true, wbr: true
};

const RAW_TEXT_ELEMENTS: Record<string, boolean> = { script: true, style: true };

/** 开始这些块级标签时，会隐式关闭尚未闭合的 p */
const BLOCK_CLOSERS_P: Record<string, boolean> = {
  p: true, div: true, h1: true, h2: true, h3: true, h4: true, h5: true, h6: true, ul: true,
  ol: true, li: true, table: true, blockquote: true, pre: true, section: true, article: true,
  aside: true, hr: true, figure: true, figcaption: true, dl: true, dt: true, dd: true,
  address: true, header: true, footer: true, nav: true, main: true
};

export function decodeEntities(input: string): string {
  if (input.indexOf('&') < 0) return input;
  return input.replace(/&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z][a-zA-Z0-9]*);/g, (whole: string, body: string): string => {
    if (body.charAt(0) !== '#') {
      const code = NAMED_ENTITIES[body];
      return code !== undefined ? safeFromCodePoint(code) : whole;
    }
    const hex = body.charAt(1) === 'x' || body.charAt(1) === 'X';
    const num = parseInt(body.substring(hex ? 2 : 1), hex ? 16 : 10);
    return isNaN(num) ? whole : safeFromCodePoint(num);
  });
}

function safeFromCodePoint(code: number): string {
  if (!isFinite(code) || code < 0 || code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF)) {
    return '\uFFFD';
  }
  return String.fromCodePoint(code);
}

function localName(tag: string): string {
  const colon = tag.indexOf(':');
  const base = colon >= 0 ? tag.substring(colon + 1) : tag;
  const dot = base.indexOf('.');
  return dot >= 0 ? base.substring(0, dot) : base;
}

function parseAttributes(src: string, from: number, end: number): { attrs: XmlAttr[]; next: number; selfClosing: boolean } {
  const attrs: XmlAttr[] = [];
  let i = from;
  let selfClosing = false;
  while (i < end) {
    while (i < end && isSpace(src.charAt(i))) {
      i++;
    }
    if (i >= end) break;
    if (src.charAt(i) === '/') {
      selfClosing = true;
      i++;
      continue;
    }
    if (src.charAt(i) === '>') {
      i++;
      break;
    }
    let j = i;
    while (j < end && !isSpace(src.charAt(j)) && src.charAt(j) !== '=' && src.charAt(j) !== '>' && src.charAt(j) !== '/') {
      j++;
    }
    const name = localName(src.substring(i, j)).toLowerCase();
    i = j;
    while (i < end && isSpace(src.charAt(i))) {
      i++;
    }
    let value = '';
    if (src.charAt(i) === '=') {
      i++;
      while (i < end && isSpace(src.charAt(i))) {
        i++;
      }
      const quote = src.charAt(i);
      if (quote === '"' || quote === "'") {
        i++;
        const close = src.indexOf(quote, i);
        if (close < 0 || close > end) {
          value = src.substring(i, end);
          i = end;
        } else {
          value = src.substring(i, close);
          i = close + 1;
        }
      } else {
        j = i;
        while (j < end && !isSpace(src.charAt(j)) && src.charAt(j) !== '>') {
          j++;
        }
        value = src.substring(i, j);
        i = j;
      }
      value = decodeEntities(value);
    }
    if (name) {
      attrs.push({ name: name, value: value });
    }
  }
  return { attrs: attrs, next: i, selfClosing: selfClosing };
}

function isSpace(ch: string): boolean {
  return ch === ' ' || ch === '\t' || ch === '\n' || ch === '\r' || ch === '\f';
}

export function tokenize(src: string): Token[] {
  const tokens: Token[] = [];
  let i = 0;
  const len = src.length;
  let textStart = 0;
  const pushText = (upto: number): void => {
    if (upto > textStart) {
      tokens.push({ type: 'text', name: '', attrs: [], text: src.substring(textStart, upto), selfClosing: false });
    }
  };
  while (i < len) {
    const lt = src.indexOf('<', i);
    if (lt < 0) {
      pushText(len);
      break;
    }
    if (lt + 1 >= len) {
      pushText(len);
      break;
    }
    const next = src.charAt(lt + 1);
    if (next !== '?' && next !== '!' && next !== '/' && !/[A-Za-z]/.test(next)) {
      // 孤立的 "<" 当普通字符（容错：未转义的小于号）
      i = lt + 1;
      continue;
    }
    pushText(lt);
    if (next === '?') {
      const close = src.indexOf('?>', lt + 2);
      i = close < 0 ? len : close + 2;
      textStart = i;
      continue;
    }
    if (next === '!') {
      if (src.startsWith('<!--', lt)) {
        const close = src.indexOf('-->', lt + 4);
        i = close < 0 ? len : close + 3;
      } else if (src.startsWith('<![CDATA[', lt)) {
        const close = src.indexOf(']]>', lt + 9);
        const end = close < 0 ? len : close;
        tokens.push({ type: 'cdata', name: '', attrs: [], text: src.substring(lt + 9, end), selfClosing: false });
        i = close < 0 ? len : close + 3;
      } else {
        const close = src.indexOf('>', lt + 2);
        i = close < 0 ? len : close + 1;
      }
      textStart = i;
      continue;
    }
    const isEnd = next === '/';
    let nameEnd = lt + (isEnd ? 2 : 1);
    while (nameEnd < len && !isSpace(src.charAt(nameEnd)) && src.charAt(nameEnd) !== '>' && src.charAt(nameEnd) !== '/') {
      nameEnd++;
    }
    const rawName = src.substring(lt + (isEnd ? 2 : 1), nameEnd);
    // 找标签结束：注意属性值里的 ">"（被引号包住时不结束标签）
    let j = nameEnd;
    let quote = '';
    while (j < len) {
      const ch = src.charAt(j);
      if (quote) {
        if (ch === quote) quote = '';
      } else if (ch === '"' || ch === "'") {
        quote = ch;
      } else if (ch === '>') {
        break;
      }
      j++;
    }
    const tagEnd = j < len ? j : len;
    const name = localName(rawName).toLowerCase();
    if (isEnd) {
      tokens.push({ type: 'end', name: name, attrs: [], text: '', selfClosing: false });
    } else {
      const parsed = parseAttributes(src, nameEnd, tagEnd);
      tokens.push({ type: 'start', name: name, attrs: parsed.attrs, text: '', selfClosing: parsed.selfClosing });
      if (!parsed.selfClosing && RAW_TEXT_ELEMENTS[name]) {
        // 原始文本元素：一直读到对应的结束标签，中间不当标签解析
        const closeRe = new RegExp('</' + name + '\\s*>', 'i');
        const rest = src.substring(tagEnd + 1);
        const m = closeRe.exec(rest);
        const rawLen = m ? m.index : rest.length;
        tokens.push({ type: 'raw', name: name, attrs: [], text: rest.substring(0, rawLen), selfClosing: false });
        tokens.push({ type: 'end', name: name, attrs: [], text: '', selfClosing: false });
        i = tagEnd + 1 + rawLen + (m ? m[0].length : 0);
        textStart = i;
        continue;
      }
    }
    i = tagEnd < len ? tagEnd + 1 : len;
    textStart = i;
  }
  return tokens;
}

export function attr(node: XmlNode, name: string): string {
  for (let i = 0; i < node.attrs.length; i++) {
    if (node.attrs[i].name === name) return node.attrs[i].value;
  }
  return '';
}

/** 深度优先找第一个指定名字的节点。 */
export function findNode(root: XmlNode | null, name: string): XmlNode | null {
  if (!root) return null;
  if (root.name === name) return root;
  for (let i = 0; i < root.children.length; i++) {
    const hit = findNode(root.children[i], name);
    if (hit) return hit;
  }
  return null;
}

/** 深度优先收集所有指定名字的节点（文档顺序）。 */
export function findNodes(root: XmlNode | null, name: string): XmlNode[] {
  const out: XmlNode[] = [];
  const walk = (n: XmlNode): void => {
    if (n.name === name) out.push(n);
    for (let i = 0; i < n.children.length; i++) {
      walk(n.children[i]);
    }
  };
  if (root) walk(root);
  return out;
}

export function findNodesWithAttr(root: XmlNode | null, name: string, attrName: string, attrValue: string): XmlNode[] {
  const all = findNodes(root, name);
  return all.filter((n: XmlNode): boolean => {
    const v = attr(n, attrName);
    if (v === attrValue) return true;
    // epub:type="toc" 这类值可能以列表形式出现
    return v.split(/\s+/).indexOf(attrValue) >= 0;
  });
}

/** 节点内全部后代文本拼接并压缩空白。 */
export function innerText(node: XmlNode): string {
  const parts: string[] = [];
  const walk = (n: XmlNode): void => {
    if (n.text) parts.push(n.text);
    for (let i = 0; i < n.children.length; i++) {
      walk(n.children[i]);
    }
  };
  walk(node);
  return parts.join('').replace(/\s+/g, ' ').trim();
}

function makeNode(name: string, attrs: XmlAttr[]): XmlNode {
  return { name: name, attrs: attrs, children: [], text: '', raw: '' };
}

/** 解析结构良好的 XML（EPUB 元数据文件）。解析失败或没有任何元素时返回 null。 */
export function parseXml(src: string): XmlNode | null {
  let tokens: Token[] = [];
  try {
    tokens = tokenize(src);
  } catch (_e) {
    return null;
  }
  const root = makeNode('#root', []);
  const stack: XmlNode[] = [root];
  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i];
    const top = stack[stack.length - 1];
    if (t.type === 'text') {
      top.text += decodeEntities(t.text);
    } else if (t.type === 'cdata') {
      top.text += t.text;
    } else if (t.type === 'start') {
      const node = makeNode(t.name, t.attrs);
      top.children.push(node);
      if (!t.selfClosing) {
        stack.push(node);
      }
    } else if (t.type === 'end') {
      if (stack.length > 1 && top.name === t.name) {
        stack.pop();
      } else {
        // 标签不配对：在栈里找同名祖先，找不到就忽略这个结束标签
        let k = stack.length - 1;
        while (k > 0 && stack[k].name !== t.name) {
          k--;
        }
        if (k > 0) {
          stack.length = k;
        }
      }
    }
  }
  return root;
}

/**
 * 解析正文 XHTML / HTML（容错）。返回 body 节点；没有 body 时返回 #root。
 * 文本只在「行内上下文」里保留，script/style 的原始文本放进 raw。
 */
export function parseHtml(src: string, full: boolean = false): XmlNode {
  const tokens = tokenize(src);
  const root = makeNode('#root', []);
  const stack: XmlNode[] = [root];
  let pendingText = '';

  const top = (): XmlNode => stack[stack.length - 1];
  // 文本成为独立的 #text 子节点，和行内元素按出现顺序排列（<p>Hello <b>world</b></p> 的顺序不能丢）
  const flushText = (): void => {
    if (!pendingText) return;
    const parent = top();
    const last = parent.children.length > 0 ? parent.children[parent.children.length - 1] : null;
    if (last && last.name === '#text') {
      last.text += pendingText;
    } else {
      const textNode = makeNode('#text', []);
      textNode.text = pendingText;
      parent.children.push(textNode);
    }
    pendingText = '';
  };
  const closeUntil = (name: string): boolean => {
    flushText();
    for (let k = stack.length - 1; k > 0; k--) {
      if (stack[k].name === name) {
        stack.length = k;
        return true;
      }
    }
    return false;
  };
  const closeIfOpen = (name: string): void => {
    for (let k = stack.length - 1; k > 0; k--) {
      if (stack[k].name === name) {
        stack.length = k;
        return;
      }
    }
  };

  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i];
    if (t.type === 'text') {
      pendingText += decodeEntities(t.text);
    } else if (t.type === 'cdata') {
      pendingText += t.text;
    } else if (t.type === 'raw') {
      top().raw += t.text;
    } else if (t.type === 'start') {
      // 隐式结束：<p> 里再开块级标签、<li> 里再开 <li>
      if (BLOCK_CLOSERS_P[t.name]) {
        closeIfOpen('p');
      }
      if (t.name === 'li') {
        closeIfOpen('li');
      }
      if (t.name === 'tr') {
        closeIfOpen('tr');
        closeIfOpen('td');
        closeIfOpen('th');
      }
      if ((t.name === 'td' || t.name === 'th') && (top().name === 'td' || top().name === 'th')) {
        stack.pop();
      }
      flushText();
      const node = makeNode(t.name, t.attrs);
      top().children.push(node);
      if (!t.selfClosing && !VOID_ELEMENTS[t.name]) {
        stack.push(node);
      }
    } else if (t.type === 'end') {
      if (VOID_ELEMENTS[t.name]) {
        continue;
      }
      if (!closeUntil(t.name)) {
        // 没有对应开始标签：忽略
      }
    }
  }
  flushText();
  if (full) return root;
  const body = findNode(root, 'body');
  return body ? body : root;
}

/** 规范化空白：连续空白压成一个空格（pre 之外都用它）。 */
export function normalizeSpace(s: string): string {
  return s.replace(/\s+/g, ' ');
}

/** 节点的直接文本（不含后代元素的文本）。parseHtml 的正文里文字都在 #text 子节点上。 */
export function directText(node: XmlNode): string {
  let out = '';
  for (let i = 0; i < node.children.length; i++) {
    const c = node.children[i];
    if (c.name === '#text') {
      out += c.text;
    }
  }
  if (!node.children.length) {
    out = node.text;
  }
  return out;
}
