/**
 * 纯 TypeScript 同步与传书协议工具：WebDAV Basic Auth Base64、目标文件 URL 规范化、
 * Wi-Fi 传书 HTTP 请求头解析与安全文件名清理（零原生依赖，可在宿主机单测）。
 */

export interface WebDavConfig {
  enabled: boolean;
  url: string;
  username: string;
  password: string;
  autoSync: boolean;
  lastSyncAt: number;
  lastStatus: string;
}

export function defaultWebDavConfig(): WebDavConfig {
  return {
    enabled: false,
    url: '',
    username: '',
    password: '',
    autoSync: false,
    lastSyncAt: 0,
    lastStatus: ''
  };
}

export function parseWebDavConfig(raw: string): WebDavConfig {
  const def = defaultWebDavConfig();
  if (!raw || !raw.trim()) return def;
  try {
    const obj = JSON.parse(raw) as Partial<WebDavConfig>;
    return {
      enabled: Boolean(obj.enabled),
      url: typeof obj.url === 'string' ? obj.url : '',
      username: typeof obj.username === 'string' ? obj.username : '',
      password: typeof obj.password === 'string' ? obj.password : '',
      autoSync: Boolean(obj.autoSync),
      lastSyncAt: typeof obj.lastSyncAt === 'number' ? obj.lastSyncAt : 0,
      lastStatus: typeof obj.lastStatus === 'string' ? obj.lastStatus : ''
    };
  } catch (_e) {
    return def;
  }
}

/** 规范化用户输入的 WebDAV 同步地址；若传入目录路径则自动补全文件名。 */
export function normalizeWebDavFileUrl(raw: string): string {
  const s = (raw || '').trim();
  if (!s) return '';
  if (s.endsWith('/')) {
    return `${s}prism-reader-backup.json`;
  }
  const lastSlash = s.lastIndexOf('/');
  const tail = lastSlash >= 0 ? s.substring(lastSlash + 1) : s;
  if (tail.indexOf('.') < 0) {
    return `${s}/prism-reader-backup.json`;
  }
  return s;
}

const B64_CHARS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

/** 纯 TypeScript UTF-8 -> Base64 编码，兼容 ArkTS 与宿主 Node。 */
export function encodeBase64Utf8(text: string): string {
  const bytes: number[] = [];
  for (let i = 0; i < text.length; i++) {
    let code = text.charCodeAt(i);
    if (code < 0x80) {
      bytes.push(code);
    } else if (code < 0x800) {
      bytes.push(0xC0 | (code >> 6), 0x80 | (code & 0x3F));
    } else if (code >= 0xD800 && code <= 0xDBFF && i + 1 < text.length) {
      const next = text.charCodeAt(++i);
      const cp = 0x10000 + (((code & 0x3FF) << 10) | (next & 0x3FF));
      bytes.push(
        0xF0 | (cp >> 18),
        0x80 | ((cp >> 12) & 0x3F),
        0x80 | ((cp >> 6) & 0x3F),
        0x80 | (cp & 0x3F)
      );
    } else {
      bytes.push(0xE0 | (code >> 12), 0x80 | ((code >> 6) & 0x3F), 0x80 | (code & 0x3F));
    }
  }
  let out = '';
  for (let i = 0; i < bytes.length; i += 3) {
    const b0 = bytes[i];
    const hasB1 = i + 1 < bytes.length;
    const hasB2 = i + 2 < bytes.length;
    const b1 = hasB1 ? bytes[i + 1] : 0;
    const b2 = hasB2 ? bytes[i + 2] : 0;
    const trip = (b0 << 16) | (b1 << 8) | b2;
    out += B64_CHARS.charAt((trip >> 18) & 0x3F);
    out += B64_CHARS.charAt((trip >> 12) & 0x3F);
    out += hasB1 ? B64_CHARS.charAt((trip >> 6) & 0x3F) : '=';
    out += hasB2 ? B64_CHARS.charAt(trip & 0x3F) : '=';
  }
  return out;
}

export function buildBasicAuthHeader(username: string, password: string): string {
  return `Basic ${encodeBase64Utf8(`${username}:${password}`)}`;
}

export interface ParsedHttpHeader {
  method: string;
  path: string;
  queryName: string;
  contentLength: number;
  headerBytes: number;
}

/** 从二进制缓冲中查找 `\r\n\r\n` 分隔符，解析请求行、name 参数与 Content-Length。 */
export function parseHttpRequestHeader(buf: Uint8Array): ParsedHttpHeader | null {
  let hdrEnd = -1;
  for (let i = 0; i + 3 < buf.length; i++) {
    if (buf[i] === 13 && buf[i + 1] === 10 && buf[i + 2] === 13 && buf[i + 3] === 10) {
      hdrEnd = i + 4;
      break;
    }
  }
  if (hdrEnd < 0) return null;
  let headStr = '';
  for (let i = 0; i < hdrEnd - 4; i++) {
    headStr += String.fromCharCode(buf[i]);
  }
  const lines = headStr.split('\r\n');
  if (lines.length === 0) return null;
  const reqParts = lines[0].split(' ');
  const method = (reqParts[0] || 'GET').toUpperCase();
  const target = reqParts[1] || '/';
  const qIdx = target.indexOf('?');
  const path = qIdx >= 0 ? target.substring(0, qIdx) : target;
  let queryName = '';
  if (qIdx >= 0) {
    const qs = target.substring(qIdx + 1).split('&');
    for (let i = 0; i < qs.length; i++) {
      const kv = qs[i].split('=');
      if (kv[0] === 'name' && kv.length > 1) {
        try {
          queryName = decodeURIComponent(kv.slice(1).join('=').replace(/\+/g, ' '));
        } catch (_e) {
          queryName = kv.slice(1).join('=');
        }
      }
    }
  }
  let contentLength = 0;
  for (let i = 1; i < lines.length; i++) {
    const colon = lines[i].indexOf(':');
    if (colon <= 0) continue;
    const k = lines[i].substring(0, colon).trim().toLowerCase();
    if (k === 'content-length') {
      const n = parseInt(lines[i].substring(colon + 1).trim(), 10);
      if (!isNaN(n) && n >= 0) contentLength = n;
    }
  }
  return {
    method: method,
    path: path,
    queryName: sanitizeUploadFilename(queryName),
    contentLength: contentLength,
    headerBytes: hdrEnd
  };
}

export function sanitizeUploadFilename(name: string): string {
  const justName = (name || '').split(/[\\/]/).pop() || '';
  return justName.replace(/[^\w.\-\u4e00-\u9fa5 ()（）【】\[\]]+/g, '_').trim();
}
