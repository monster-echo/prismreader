/** 测试用：不依赖第三方库读取 ZIP（EPUB）条目。只用 node:zlib 的 inflateRawSync。 */
declare const require: any;

interface ZipEntry {
  name: string;
  data: Buffer;
}

export function readZip(path: string): ZipEntry[] {
  const fs = require('node:fs');
  const zlib = require('node:zlib');
  const buf: Buffer = fs.readFileSync(path);
  const out: ZipEntry[] = [];
  let off = 0;
  while (off + 30 <= buf.length) {
    if (buf.readUInt32LE(off) !== 0x04034b50) break;
    const method = buf.readUInt16LE(off + 8);
    const packed = buf.readUInt32LE(off + 18);
    const nameLen = buf.readUInt16LE(off + 26);
    const extraLen = buf.readUInt16LE(off + 28);
    const name = buf.toString('utf8', off + 30, off + 30 + nameLen);
    const start = off + 30 + nameLen + extraLen;
    const raw = buf.subarray(start, start + packed);
    const data = method === 0 ? raw : zlib.inflateRawSync(raw);
    out.push({ name: name, data: data });
    off = start + packed;
    if (off >= buf.length) break;
  }
  return out;
}
