import { suite, ok, eq } from './harness';
import {
  parseInlineMarkdown,
  parseMarkdown,
  parseMarkdownFrontmatter,
  slugifyHeading
} from '../entry/src/main/ets/book/MarkdownToBlocks';
import {
  buildComicSections,
  isComicImageName,
  naturalCompare
} from '../entry/src/main/ets/book/CbzLogic';
import {
  decompressPalmDoc,
  parseMobi,
  splitMobiHtml
} from '../entry/src/main/ets/book/MobiParser';
import { TextBlock, ImageBlock } from '../entry/src/main/ets/book/Blocks';

function writeU16BE(arr: number[], off: number, val: number): void {
  arr[off] = (val >>> 8) & 0xFF;
  arr[off + 1] = val & 0xFF;
}

function writeU32BE(arr: number[], off: number, val: number): void {
  arr[off] = (val >>> 24) & 0xFF;
  arr[off + 1] = (val >>> 16) & 0xFF;
  arr[off + 2] = (val >>> 8) & 0xFF;
  arr[off + 3] = val & 0xFF;
}

function encodeAscii(str: string): number[] {
  const out: number[] = [];
  for (let i = 0; i < str.length; i++) out.push(str.charCodeAt(i) & 0x7F);
  return out;
}

function encodeUtf8(str: string): Uint8Array {
  return new TextEncoder().encode(str);
}

/** 构造一个最小完整 MOBI 二进制容器用于宿主单测。 */
function buildSyntheticMobi(opts: {
  title: string;
  author: string;
  html: string;
  lz77?: boolean;
  encryption?: number;
  withImage?: boolean;
}): Uint8Array {
  const textBytes = encodeUtf8(opts.html);
  // 简化 LZ77 编码测试：只把普通 ASCII 和空格前缀字节按 PalmDOC 规范打包
  let textRecBytes: Uint8Array = textBytes;
  if (opts.lz77) {
    // 构造字面量 + 0xC0+char 混合包测试解压管线
    const enc: number[] = [];
    let i = 0;
    while (i < textBytes.length) {
      if (textBytes[i] === 0x20 && i + 1 < textBytes.length && textBytes[i + 1] >= 0x40 && textBytes[i + 1] <= 0x7F) {
        enc.push(textBytes[i + 1] ^ 0x80);
        i += 2;
      } else {
        enc.push(textBytes[i]);
        i++;
      }
    }
    textRecBytes = new Uint8Array(enc);
  }

  // Record 0: 16B PalmDOC + 232B MOBI + EXTH
  const authorBytes = encodeUtf8(opts.author);
  const titleBytes = encodeUtf8(opts.title);
  const exthLen = 12 + (8 + authorBytes.length) + (8 + titleBytes.length) + (8 + 4);
  const mobiHdrLen = 232;
  const fullNameOff = 16 + mobiHdrLen + exthLen;
  const rec0 = new Array(fullNameOff + titleBytes.length).fill(0);

  writeU16BE(rec0, 0, opts.lz77 ? 2 : 1);
  writeU32BE(rec0, 4, textBytes.length);
  writeU16BE(rec0, 8, 1); // textRecordCount
  writeU16BE(rec0, 10, 4096);
  writeU16BE(rec0, 12, opts.encryption || 0);

  const magic = encodeAscii('MOBI');
  for (let i = 0; i < 4; i++) rec0[16 + i] = magic[i];
  writeU32BE(rec0, 20, mobiHdrLen);
  writeU32BE(rec0, 28, 65001); // UTF-8
  writeU32BE(rec0, 84, fullNameOff);
  writeU32BE(rec0, 88, titleBytes.length);
  writeU32BE(rec0, 108, 2); // firstImageIndex = record 2
  writeU32BE(rec0, 128, 0x40); // exthFlags

  const exthOff = 16 + mobiHdrLen;
  const exthMagic = encodeAscii('EXTH');
  for (let i = 0; i < 4; i++) rec0[exthOff + i] = exthMagic[i];
  writeU32BE(rec0, exthOff + 4, exthLen);
  writeU32BE(rec0, exthOff + 8, 3);
  let p = exthOff + 12;
  writeU32BE(rec0, p, 100);
  writeU32BE(rec0, p + 4, 8 + authorBytes.length);
  for (let i = 0; i < authorBytes.length; i++) rec0[p + 8 + i] = authorBytes[i];
  p += 8 + authorBytes.length;
  writeU32BE(rec0, p, 503);
  writeU32BE(rec0, p + 4, 8 + titleBytes.length);
  for (let i = 0; i < titleBytes.length; i++) rec0[p + 8 + i] = titleBytes[i];
  p += 8 + titleBytes.length;
  writeU32BE(rec0, p, 201); // cover offset = 0
  writeU32BE(rec0, p + 4, 12);
  writeU32BE(rec0, p + 8, 0);

  for (let i = 0; i < titleBytes.length; i++) rec0[fullNameOff + i] = titleBytes[i];

  const records: Uint8Array[] = [new Uint8Array(rec0), textRecBytes];
  if (opts.withImage) {
    // 最小 JPEG 魔数前缀
    records.push(new Uint8Array([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]));
  }

  const hdrSize = 78 + records.length * 8 + 2;
  let total = hdrSize;
  const recOffsets: number[] = [];
  for (let i = 0; i < records.length; i++) {
    recOffsets.push(total);
    total += records[i].length;
  }
  const out = new Array(total).fill(0);
  const pdbName = encodeAscii('TestMobi');
  for (let i = 0; i < pdbName.length; i++) out[i] = pdbName[i];
  writeU16BE(out, 76, records.length);
  for (let i = 0; i < records.length; i++) {
    writeU32BE(out, 78 + i * 8, recOffsets[i]);
  }
  const finalBuf = new Uint8Array(out);
  for (let i = 0; i < records.length; i++) {
    finalBuf.set(records[i], recOffsets[i]);
  }
  return finalBuf;
}

suite('markdown parser', () => {
  const sample = [
    '---',
    'title: 架构笔记',
    'author: 张三',
    'tags: [技术, 架构]',
    '---',
    '# 第一章 引言',
    '',
    '这里有 **粗体**、*斜体*、`代码`、~~删除~~ 与 [官网](https://example.com) 和 snake_case_id。',
    '',
    '> 一条重要引用',
    '',
    '- 列表项一',
    '1. 有序列表',
    '',
    '```ts',
    'const x = 1;',
    '```',
    '',
    '![示意图](fig1.png)',
    '',
    '---',
    '',
    '# 第二章 实践',
    '',
    '跳回 [引言](#第一章-引言)。'
  ].join('\n');

  const meta = parseMarkdownFrontmatter(sample);
  eq(meta.title, '架构笔记', 'frontmatter title');
  eq(meta.author, '张三', 'frontmatter author');
  eq(meta.subjects, ['技术', '架构'], 'frontmatter tags');

  const inline = parseInlineMarkdown('A **b** *c* [link](#sec) foo_bar');
  ok(inline.text === 'A b c link foo_bar', 'inline strips markers & preserves snake_case');
  eq(inline.runs.map((r) => inline.text.substring(r.start, r.end)).join(''), inline.text, 'runs cover full text without gaps');
  ok(inline.runs.some((r) => r.bold && inline.text.substring(r.start, r.end) === 'b'), 'bold run');
  ok(inline.runs.some((r) => r.italic && inline.text.substring(r.start, r.end) === 'c'), 'italic run');
  ok(inline.runs.some((r) => r.link === '#sec' && inline.text.substring(r.start, r.end) === 'link'), 'link run');

  const parsed = parseMarkdown(sample, '默认名');
  eq(parsed.chapters.length, 2, 'split into 2 H1 chapters');
  eq(parsed.toc.length, 2, '2 TOC items');
  eq(parsed.chapters[0].title, '第一章 引言', 'ch0 title');
  eq(parsed.chapters[1].title, '第二章 实践', 'ch1 title');

  const blocks0 = parsed.chapters[0].content.blocks;
  ok(blocks0.some((b) => b.kind === 'text' && (b as TextBlock).style.role === 'quote'), 'quote block');
  ok(blocks0.some((b) => b.kind === 'text' && (b as TextBlock).style.role === 'code'), 'code block');
  ok(blocks0.some((b) => b.kind === 'image' && (b as ImageBlock).src === 'fig1.png'), 'image block');
  ok(blocks0.some((b) => b.kind === 'rule'), 'rule block');
  eq(parsed.linkTargets.get(slugifyHeading('第一章 引言')), 0, 'heading slug maps to chapter 0');
});

suite('cbz comic logic', () => {
  ok(isComicImageName('vol1/001.jpg'), 'jpg recognized');
  ok(isComicImageName('PAGE_2.WEBP'), 'uppercase webp recognized');
  ok(!isComicImageName('__MACOSX/._001.jpg'), 'skip __MACOSX');
  ok(!isComicImageName('.DS_Store'), 'skip dotfile');
  ok(!isComicImageName('ComicInfo.xml'), 'skip xml metadata');

  const unsorted = ['ch10.jpg', 'ch2.jpg', 'ch1.png', '__MACOSX/._x.jpg', 'ch20.jpg'];
  const built = buildComicSections(unsorted);
  eq(built.sections.length, 1, 'flat 4-page comic -> 1 section');
  eq(built.sections[0].images, ['ch1.png', 'ch2.jpg', 'ch10.jpg', 'ch20.jpg'], 'natural numeric sort order');
  eq(built.firstImage, 'ch1.png', 'first image as cover');
  ok(naturalCompare('p2.jpg', 'p10.jpg') < 0, 'naturalCompare p2 < p10');

  const many: string[] = [];
  for (let i = 1; i <= 30; i++) many.push(`ep1/page_${i}.jpg`);
  for (let i = 1; i <= 5; i++) many.push(`ep2/page_${i}.jpg`);
  const multi = buildComicSections(many);
  eq(multi.sections.length, 3, 'ep1 split 24+6 and ep2 5');
  eq(multi.toc[0].title, 'ep1 (1-24)', 'chunk 1 label');
  eq(multi.toc[2].title, 'ep2', 'single-chunk dir label');
});

suite('mobi parser & lz77', () => {
  // 测试回溯复制 (overlap) + 空格压缩字节
  // 'abc' + 回溯 distance=3 length=3 => 'abcabc', 0xC1 (' ' + 0x41='A') => ' A'
  const compressed = new Uint8Array([0x03, 0x61, 0x62, 0x63, 0x80, 0x18, 0xC1]);
  const decompressed = new TextDecoder().decode(decompressPalmDoc(compressed));
  eq(decompressed, 'abcabc A', 'PalmDOC LZ77 decompress verbatim + back-ref + space-pair');

  const pad = '这是用于检验长正文正确分章的测试文本内容。'.repeat(12);
  const mobiBin = buildSyntheticMobi({
    title: '银河漫游',
    author: '道格拉斯',
    html: `<h1>第1章</h1><p>不要恐慌。 Don't Panic. ${pad}</p><img recindex="00001"/><mbp:pagebreak/><h1>第2章</h1><p>宇宙真大。${pad}</p>`,
    lz77: true,
    withImage: true
  });
  const parsed = parseMobi(mobiBin, 'fallback');
  ok(parsed.ok, 'synthetic MOBI parses ok');
  eq(parsed.title, '银河漫游', 'EXTH 503 title');
  eq(parsed.author, '道格拉斯', 'EXTH 100 author');
  eq(parsed.images.length, 1, 'extracted 1 embedded image');
  eq(parsed.coverImageIndex, 1, 'cover index mapped from EXTH 201');
  eq(parsed.chapters.length, 2, 'split at mbp:pagebreak / h1');
  ok(parsed.chapters[0].html.indexOf('src="img_1.jpg"') >= 0, 'rewrote recindex to img_1.jpg');

  const drmBin = buildSyntheticMobi({
    title: 'Locked',
    author: 'Author',
    html: '<p>Secret</p>',
    encryption: 2
  });
  const drmParsed = parseMobi(drmBin, 'Locked');
  ok(!drmParsed.ok && drmParsed.error.indexOf('DRM') >= 0, 'rejects DRM encrypted MOBI cleanly');

  const splits = splitMobiHtml('<h1>One</h1><p>' + 'A'.repeat(200) + '</p><h2>Two</h2><p>' + 'B'.repeat(200) + '</p>', 'Doc');
  eq(splits.length, 2, 'splitMobiHtml detects headings');
  eq(splits[0].title, 'One', 'extracted h1 title');
  eq(splits[1].title, 'Two', 'extracted h2 title');
});
