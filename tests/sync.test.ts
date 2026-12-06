import { suite, ok, eq } from './harness';
import {
  buildBasicAuthHeader,
  encodeBase64Utf8,
  normalizeWebDavFileUrl,
  parseHttpRequestHeader,
  parseWebDavConfig,
  sanitizeUploadFilename
} from '../entry/src/main/ets/book/SyncProtocol';

suite('sync & wifi protocol', () => {
  eq(encodeBase64Utf8('alice:secret123'), 'YWxpY2U6c2VjcmV0MTIz', 'ASCII base64 encoding');
  eq(buildBasicAuthHeader('用户', '口令'), `Basic ${encodeBase64Utf8('用户:口令')}`, 'UTF-8 Basic Auth');

  eq(
    normalizeWebDavFileUrl('https://dav.jianguoyun.com/dav/prism/'),
    'https://dav.jianguoyun.com/dav/prism/prism-reader-backup.json',
    'appends default filename to trailing slash'
  );
  eq(
    normalizeWebDavFileUrl('https://dav.example.com/prism'),
    'https://dav.example.com/prism/prism-reader-backup.json',
    'appends default filename to folder URL'
  );
  eq(
    normalizeWebDavFileUrl('https://dav.example.com/prism/custom.json'),
    'https://dav.example.com/prism/custom.json',
    'preserves explicit json path'
  );

  const cfg = parseWebDavConfig(JSON.stringify({
    enabled: true,
    url: 'https://dav.example.com/dav/',
    username: 'u1',
    password: 'p1',
    autoSync: true,
    lastSyncAt: 123456
  }));
  ok(cfg.enabled && cfg.autoSync && cfg.username === 'u1', 'WebDAV config parsed');

  const rawHttp =
    'POST /upload?name=%E4%B8%89%E4%BD%93.epub HTTP/1.1\r\n' +
    'Host: 192.168.1.10:18080\r\n' +
    'Content-Length: 5\r\n\r\n' +
    'HELLO';
  const hdr = parseHttpRequestHeader(new TextEncoder().encode(rawHttp));
  ok(hdr !== null, 'HTTP header parsed');
  if (hdr) {
    eq(hdr.method, 'POST', 'method POST');
    eq(hdr.path, '/upload', 'path /upload');
    eq(hdr.queryName, '三体.epub', 'decoded CJK filename');
    eq(hdr.contentLength, 5, 'Content-Length');
    eq(new TextDecoder().decode(new TextEncoder().encode(rawHttp).subarray(hdr.headerBytes)), 'HELLO', 'body slice offset');
  }

  eq(sanitizeUploadFilename('../../evil/测试.mobi'), '测试.mobi', 'strips traversal path');
});
