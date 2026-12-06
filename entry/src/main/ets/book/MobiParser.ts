/**
 * 纯 TypeScript MOBI（PalmDB + PalmDOC LZ77 + EXTH 元数据 + HTML 拆章）解析器。
 * 仅依赖标准 TypedArray / TextDecoder，无任何 HarmonyOS 原生依赖，可在宿主机直接单测。
 */

export interface MobiImageRecord {
  index: number;
  ext: string;
  data: Uint8Array;
}

export interface MobiChapter {
  title: string;
  html: string;
}

export interface ParsedMobi {
  ok: boolean;
  error: string;
  title: string;
  author: string;
  subjects: string[];
  coverImageIndex: number;
  images: MobiImageRecord[];
  chapters: MobiChapter[];
}

function readU16BE(buf: Uint8Array, off: number): number {
  if (off + 2 > buf.length) return 0;
  return ((buf[off] << 8) | buf[off + 1]) >>> 0;
}

function readU32BE(buf: Uint8Array, off: number): number {
  if (off + 4 > buf.length) return 0;
  return (((buf[off] << 24) >>> 0) + (buf[off + 1] << 16) + (buf[off + 2] << 8) + buf[off + 3]) >>> 0;
}

function readAscii(buf: Uint8Array, off: number, len: number): string {
  const end = Math.min(buf.length, off + len);
  let s = '';
  for (let i = off; i < end; i++) {
    const c = buf[i];
    if (c === 0) break;
    s += String.fromCharCode(c);
  }
  return s;
}

function decodeLatin1(bytes: Uint8Array): string {
  let out = '';
  for (let i = 0; i < bytes.length; i++) {
    out += String.fromCharCode(bytes[i]);
  }
  return out;
}

function decodeUtf8Pure(bytes: Uint8Array): string {
  let out = '';
  let i = 0;
  const n = bytes.length;
  while (i < n) {
    const b0 = bytes[i++];
    if (b0 < 0x80) {
      out += String.fromCharCode(b0);
    } else if ((b0 & 0xE0) === 0xC0 && i < n) {
      const b1 = bytes[i++];
      out += String.fromCharCode(((b0 & 0x1F) << 6) | (b1 & 0x3F));
    } else if ((b0 & 0xF0) === 0xE0 && i + 1 < n) {
      const b1 = bytes[i++];
      const b2 = bytes[i++];
      out += String.fromCharCode(((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F));
    } else if ((b0 & 0xF8) === 0xF0 && i + 2 < n) {
      const b1 = bytes[i++];
      const b2 = bytes[i++];
      const b3 = bytes[i++];
      let cp = ((b0 & 0x07) << 18) | ((b1 & 0x3F) << 12) | ((b2 & 0x3F) << 6) | (b3 & 0x3F);
      cp -= 0x10000;
      out += String.fromCharCode(0xD800 + (cp >> 10), 0xDC00 + (cp & 0x3FF));
    } else {
      out += '\uFFFD';
    }
  }
  return out;
}

function decodeTextBytes(bytes: Uint8Array, codepage: number, customDecoder?: (b: Uint8Array, enc: string) => string): string {
  const enc = codepage === 65001 ? 'utf-8' : 'windows-1252';
  if (customDecoder) {
    try {
      return customDecoder(bytes, enc);
    } catch (_e) {
      // fall through
    }
  }
  return enc === 'utf-8' ? decodeUtf8Pure(bytes) : decodeLatin1(bytes);
}

/** 解压单段 PalmDOC LZ77 数据。 */
export function decompressPalmDoc(src: Uint8Array): Uint8Array {
  const out: number[] = [];
  let i = 0;
  const n = src.length;
  while (i < n) {
    const b = src[i++];
    if (b === 0x00) {
      out.push(0x00);
    } else if (b <= 0x08) {
      for (let k = 0; k < b && i < n; k++) {
        out.push(src[i++]);
      }
    } else if (b <= 0x7F) {
      out.push(b);
    } else if (b <= 0xBF) {
      if (i >= n) break;
      const next = src[i++];
      const pair = ((b << 8) | next) & 0xFFFF;
      const dist = (pair >> 3) & 0x07FF;
      const length = (pair & 0x07) + 3;
      if (dist > 0 && dist <= out.length) {
        const base = out.length - dist;
        for (let k = 0; k < length; k++) {
          out.push(out[base + k]);
        }
      }
    } else {
      out.push(0x20);
      out.push(b ^ 0x80);
    }
  }
  return new Uint8Array(out);
}

/** 按 MOBI extraFlags 裁掉每条文本记录末尾的多字节 / 索引尾标。 */
function stripTrailingBytes(rec: Uint8Array, extraFlags: number): Uint8Array {
  let end = rec.length;
  if (extraFlags === 0 || end === 0) return rec;
  let flags = extraFlags >>> 1;
  while (flags > 0 && end > 0) {
    if ((flags & 1) !== 0) {
      // 从尾部反向读取变长整数（高位 bit7=1 表示结束字节）
      let size = 0;
      let shift = 0;
      let pos = end - 1;
      let steps = 0;
      while (pos >= 0 && steps < 4) {
        const val = rec[pos];
        size |= (val & 0x7F) << shift;
        shift += 7;
        pos--;
        steps++;
        if ((val & 0x80) !== 0) break;
      }
      if (size > 0 && size <= end) {
        end -= size;
      }
    }
    flags = flags >>> 1;
  }
  if ((extraFlags & 1) !== 0 && end > 0) {
    // bit 0: 多字节 UTF-8 跨记录重叠标志（最后字节低 2 位给出要裁掉的字节数 + 1）
    const overlap = (rec[end - 1] & 0x03) + 1;
    if (overlap <= end) end -= overlap;
  }
  return rec.subarray(0, end);
}

function sniffImageExt(bytes: Uint8Array): string {
  if (bytes.length < 4) return '';
  if (bytes[0] === 0xFF && bytes[1] === 0xD8 && bytes[2] === 0xFF) return 'jpg';
  if (bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4E && bytes[3] === 0x47) return 'png';
  if (bytes[0] === 0x47 && bytes[1] === 0x49 && bytes[2] === 0x46) return 'gif';
  if (bytes.length >= 12 && bytes[0] === 0x52 && bytes[1] === 0x49 && bytes[8] === 0x57 && bytes[9] === 0x45) return 'webp';
  return '';
}

function stripTagsQuick(html: string): string {
  return html.replace(/<[^>]+>/g, ' ').replace(/\s+/g, ' ').trim();
}

/** 把完整 HTML 按 pagebreak 或一级/二级标题切分成合理章节。 */
export function splitMobiHtml(html: string, fallbackTitle: string): MobiChapter[] {
  const parts: string[] = [];
  // 先替换 <mbp:pagebreak .../> 为明确切分标记
  const marked = html
    .replace(/<mbp:pagebreak\b[^>]*\/?>/gi, '\n<!--PRISM_SPLIT-->\n')
    .replace(/(<h[12]\b[^>]*>)/gi, '\n<!--PRISM_SPLIT-->$1');
  const rawChunks = marked.split('<!--PRISM_SPLIT-->');

  const MAX_CHUNK_CHARS = 80000;
  for (let i = 0; i < rawChunks.length; i++) {
    const chunk = rawChunks[i].trim();
    if (!chunk) continue;
    if (chunk.length <= MAX_CHUNK_CHARS) {
      parts.push(chunk);
    } else {
      // 超大段按 </p> 拆
      let pos = 0;
      while (pos < chunk.length) {
        let cut = Math.min(chunk.length, pos + MAX_CHUNK_CHARS);
        if (cut < chunk.length) {
          const pClose = chunk.lastIndexOf('</p>', cut);
          if (pClose > pos + 1000) cut = pClose + 4;
        }
        parts.push(chunk.substring(pos, cut));
        pos = cut;
      }
    }
  }

  // 合并过小的碎片章节（< 160 字符的纯标点/空节点拼到下一章），避免目录出现几十个空白页
  const merged: string[] = [];
  let carry = '';
  for (let i = 0; i < parts.length; i++) {
    const combined = carry ? (carry + '\n' + parts[i]) : parts[i];
    if (stripTagsQuick(combined).length < 160 && i + 1 < parts.length) {
      carry = combined;
    } else {
      merged.push(combined);
      carry = '';
    }
  }
  if (carry) {
    if (merged.length > 0) merged[merged.length - 1] += '\n' + carry;
    else merged.push(carry);
  }

  if (merged.length === 0) {
    return [{ title: fallbackTitle || '正文', html: html }];
  }

  const chapters: MobiChapter[] = [];
  for (let i = 0; i < merged.length; i++) {
    const h = merged[i];
    let title = '';
    const hm = /<h[1-4][^>]*>([\s\S]*?)<\/h[1-4]>/i.exec(h);
    if (hm) {
      title = stripTagsQuick(hm[1]);
    }
    if (!title) {
      title = merged.length === 1 ? (fallbackTitle || '正文') : `第 ${i + 1} 节`;
    }
    chapters.push({ title: title, html: h });
  }
  return chapters;
}

/**
 * 解析 MOBI 二进制数据；customDecoder 可由 ArkTS 传入 util.TextDecoder 适配。
 */
export function parseMobi(
  bytes: Uint8Array,
  fallbackTitle: string,
  customDecoder?: (b: Uint8Array, enc: string) => string
): ParsedMobi {
  const fail = (error: string): ParsedMobi => ({
    ok: false,
    error: error,
    title: fallbackTitle,
    author: '',
    subjects: [],
    coverImageIndex: -1,
    images: [],
    chapters: []
  });

  if (bytes.length < 96) {
    return fail('MOBI 文件过小或已损坏');
  }
  const pdbTitle = readAscii(bytes, 0, 32).replace(/_/g, ' ').trim();
  const numRecords = readU16BE(bytes, 76);
  if (numRecords < 2 || 78 + numRecords * 8 > bytes.length) {
    return fail('不是有效的 PalmDB / MOBI 容器');
  }

  const offsets: number[] = [];
  for (let i = 0; i < numRecords; i++) {
    offsets.push(readU32BE(bytes, 78 + i * 8));
  }
  const rec0Start = offsets[0];
  const rec0End = offsets[1] > rec0Start ? Math.min(bytes.length, offsets[1]) : bytes.length;
  if (rec0End - rec0Start < 16) {
    return fail('缺少 MOBI 主文件头');
  }
  const rec0 = bytes.subarray(rec0Start, rec0End);
  const compression = readU16BE(rec0, 0);
  const textRecordCount = readU16BE(rec0, 8);
  const encryption = readU16BE(rec0, 12);

  if (encryption !== 0) {
    return fail('这本书带有 DRM 加密保护，暂无法直接打开');
  }
  if (compression !== 1 && compression !== 2) {
    return fail(
      compression === 17480
        ? '暂不支持 HuffCDIC 高压缩格式 MOBI，请先用 Calibre 转为 EPUB'
        : `不支持的 MOBI 压缩方式（${compression}）`
    );
  }

  let title = pdbTitle || fallbackTitle || '未命名';
  let author = '';
  const subjects: string[] = [];
  let codepage = 65001;
  let firstImageIndex = numRecords;
  let extraFlags = 0;
  let coverOffset = -1;

  const magic = readAscii(rec0, 16, 4);
  if (magic === 'MOBI' && rec0.length >= 132) {
    const headerLen = readU32BE(rec0, 20);
    const cp = readU32BE(rec0, 28);
    if (cp === 1252 || cp === 65001) codepage = cp;
    const fullNameOff = readU32BE(rec0, 84);
    const fullNameLen = readU32BE(rec0, 88);
    if (fullNameOff > 0 && fullNameLen > 0 && fullNameOff + fullNameLen <= rec0.length) {
      const decodedName = decodeTextBytes(rec0.subarray(fullNameOff, fullNameOff + fullNameLen), codepage, customDecoder).trim();
      if (decodedName) title = decodedName;
    }
    const fii = readU32BE(rec0, 108);
    if (fii > 0 && fii <= numRecords) firstImageIndex = fii;
    const exthFlags = readU32BE(rec0, 128);
    if (headerLen >= 0xE4 && 16 + 0xE4 <= rec0.length) {
      extraFlags = readU16BE(rec0, 16 + 0xE2);
    }

    // 解析 EXTH 元数据段
    if ((exthFlags & 0x40) !== 0 && 16 + headerLen + 12 <= rec0.length) {
      const exthPos = 16 + headerLen;
      if (readAscii(rec0, exthPos, 4) === 'EXTH') {
        const exthCount = readU32BE(rec0, exthPos + 8);
        let cur = exthPos + 12;
        for (let r = 0; r < exthCount && cur + 8 <= rec0.length; r++) {
          const recType = readU32BE(rec0, cur);
          const recLen = readU32BE(rec0, cur + 4);
          if (recLen < 8 || cur + recLen > rec0.length) break;
          const payload = rec0.subarray(cur + 8, cur + recLen);
          if (recType === 100) {
            const val = decodeTextBytes(payload, codepage, customDecoder).trim();
            if (val) author = author ? `${author} / ${val}` : val;
          } else if (recType === 105) {
            const val = decodeTextBytes(payload, codepage, customDecoder).trim();
            if (val && subjects.indexOf(val) < 0) subjects.push(val);
          } else if (recType === 503) {
            const val = decodeTextBytes(payload, codepage, customDecoder).trim();
            if (val) title = val;
          } else if (recType === 201 && payload.length >= 4) {
            coverOffset = readU32BE(payload, 0);
          }
          cur += recLen;
        }
      }
    }
  }

  const maxTextRec = Math.min(textRecordCount, numRecords - 1);
  if (maxTextRec <= 0) {
    return fail('MOBI 文件内没有正文记录');
  }

  const textChunks: Uint8Array[] = [];
  let totalTextBytes = 0;
  for (let idx = 1; idx <= maxTextRec; idx++) {
    const start = offsets[idx];
    const end = idx + 1 < numRecords ? offsets[idx + 1] : bytes.length;
    if (start >= bytes.length || end <= start) continue;
    const rawRec = stripTrailingBytes(bytes.subarray(start, Math.min(bytes.length, end)), extraFlags);
    const plain = compression === 2 ? decompressPalmDoc(rawRec) : rawRec;
    textChunks.push(plain);
    totalTextBytes += plain.length;
  }
  const fullBytes = new Uint8Array(totalTextBytes);
  let writePos = 0;
  for (let i = 0; i < textChunks.length; i++) {
    fullBytes.set(textChunks[i], writePos);
    writePos += textChunks[i].length;
  }
  let html = decodeTextBytes(fullBytes, codepage, customDecoder);

  // 提取内嵌图片记录（recindex 为 1-based，相对 firstImageIndex）
  const images: MobiImageRecord[] = [];
  const imgMap: Map<number, string> = new Map();
  for (let r = Math.max(maxTextRec + 1, firstImageIndex); r < numRecords; r++) {
    const start = offsets[r];
    const end = r + 1 < numRecords ? offsets[r + 1] : bytes.length;
    if (start >= bytes.length || end <= start) continue;
    const recBytes = bytes.subarray(start, Math.min(bytes.length, end));
    const ext = sniffImageExt(recBytes);
    if (!ext) continue;
    const recIdx = (r - firstImageIndex) + 1;
    images.push({ index: recIdx, ext: ext, data: recBytes });
    imgMap.set(recIdx, `img_${recIdx}.${ext}`);
  }

  // 把 MOBI 的 <img recindex="00001"> 转成标准 <img src="img_1.jpg">
  if (imgMap.size > 0) {
    html = html.replace(/<img\b([^>]*?)\brecindex\s*=\s*["']?(\d+)["']?([^>]*)>/gi,
      (_m: string, pre: string, idxStr: string, post: string): string => {
        const idxNum = parseInt(idxStr, 10);
        const mapped = imgMap.get(idxNum);
        if (!mapped) return `<img${pre}${post}>`;
        return `<img${pre} src="${mapped}"${post}>`;
      });
  }

  const coverImageIndex = coverOffset >= 0 ? (coverOffset + 1) : (images.length > 0 ? images[0].index : -1);
  const chapters = splitMobiHtml(html, title);

  return {
    ok: true,
    error: '',
    title: title,
    author: author,
    subjects: subjects,
    coverImageIndex: coverImageIndex,
    images: images,
    chapters: chapters
  };
}
