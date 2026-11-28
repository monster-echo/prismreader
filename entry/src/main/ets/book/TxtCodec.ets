import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';


/**
 * TXT 编码相关的小工具。单独成文件，是因为 @Concurrent 函数只能使用「导入的」符号，
 * 建索引的任务需要用到这里的函数。
 */

/** 单章最大字节数：超长章在行边界拆成「（续）」，避免一次读入过大、进度也太粗。 */
export const MAX_CHAPTER_BYTES: number = 200 * 1024;
export const CHUNK_BYTES: number = 1024 * 1024;
export const SAMPLE_LINES: number = 320;

/** 识别编码：BOM → 严格 UTF-8 → GB18030。 */
export function detectEncoding(head: Uint8Array): string {
  if (head.length >= 3 && head[0] === 0xEF && head[1] === 0xBB && head[2] === 0xBF) return 'utf-8';
  if (head.length >= 2 && head[0] === 0xFF && head[1] === 0xFE) return 'utf-16le';
  if (head.length >= 2 && head[0] === 0xFE && head[1] === 0xFF) return 'utf-16be';
  // 末尾可能截断了多字节字符：最多去掉 continuation 字节和一个 lead 字节
  let end = head.length;
  while (end > 0 && (head[end - 1] & 0xC0) === 0x80) {
    end--;
  }
  if (end > 0 && (head[end - 1] & 0x80) !== 0) {
    end--;
  }
  try {
    const strict = util.TextDecoder.create('utf-8', { fatal: true });
    strict.decode(head.subarray(0, end));
    return 'utf-8';
  } catch (_e) {
    return 'gb18030';
  }
}

/** 整文件解码（只给小文件 / UTF-16 转存用）。 */
export function decodeWholeFile(path: string, encoding: string): string {
  const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
  try {
    const size = fs.statSync(file.fd).size;
    const buffer = new ArrayBuffer(Math.max(1, size));
    const len = fs.readSync(file.fd, buffer);
    const decoder = util.TextDecoder.create(encoding);
    return decoder.decode(new Uint8Array(buffer, 0, len));
  } finally {
    fs.closeSync(file.fd);
  }
}

/** 去掉行尾的 \r，返回有效的结束位置。 */
export function trimCr(bytes: Uint8Array, end: number): number {
  let e = end;
  if (e > 0 && bytes[e - 1] === 0x0D) e--;
  return e;
}

export function isUtf16(encoding: string): boolean {
  return encoding === 'utf-16le' || encoding === 'utf-16be';
}
