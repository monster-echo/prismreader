import { buildVariantDict, convertSection, convertToc, convertVariant, VariantDict } from '../entry/src/main/ets/book/Variant';
import { SectionContent } from '../entry/src/main/ets/book/Blocks';
import { ok, suite } from './harness';

const fs: { readFileSync(p: string, enc: string): string } = require('fs');
const pathMod: { join(...parts: string[]): string } = require('path');

/** 读随包字表（宿主机直接读资源目录）。 */
function loadDict(name: string): VariantDict {
  const file = pathMod.join(process.cwd(), 'entry/src/main/resources/rawfile/dict', name);
  const raw = JSON.parse(fs.readFileSync(file, 'utf8')) as { chars: Record<string, string>; phrases: Record<string, string> };
  return buildVariantDict(raw.chars, raw.phrases);
}

suite('variant dict', () => {
  const t2s = loadDict('variant-t2s.json');
  const s2t = loadDict('variant-s2t.json');

  ok(convertVariant('臺灣的閱讀體驗', t2s) === '台湾的阅读体验', 't2s 常用字与短语');
  ok(convertVariant('台灣的閱讀體驗', s2t) === '臺灣的閱讀體驗', 's2t 常用字与短语');
  ok(convertVariant('頭髮長了', s2t) === '頭髮長了', 's2t 短语不被逐字拆错');
  ok(convertVariant('读书', s2t) === '讀書', 's2t 单字');
  ok(convertVariant('abc 123', t2s) === 'abc 123', '非中文原样保留');
  ok(convertVariant('', t2s) === '', '空串');

  const sample = '第一章 山穀裏的圖書館，藏着許多舊書。';
  ok(convertVariant(sample, t2s).length === sample.length, 't2s 等长（偏移不漂）');
  ok(convertVariant(sample, s2t).length === sample.length, 's2t 等长（偏移不漂）');

  const section: SectionContent = {
    index: 2,
    title: '第三章 舊圖書館',
    textLength: 12,
    blocks: [
      { kind: 'text', start: 0, text: '她推開門。', style: { role: 'para', align: 'justify', indentFirst: true, sizeScale: 1, bold: false, italic: false, ink: 'ink', indentLeftEm: 0, indentRightEm: 0, spaceBeforeEm: 0, spaceAfterEm: 0.45 }, runs: [], anchor: '' }
    ]
  };
  const converted = convertSection(section, t2s);
  ok(converted.title === '第三章 旧图书馆', '章节标题转换');
  ok((converted.blocks[0] as { text: string }).text === '她推开门。', '正文转换');
  ok(converted.blocks[0].start === section.blocks[0].start, '块起始偏移不变');

  const toc = convertToc([{ title: '第一章 起點', chapter: 0, href: '', fragment: '', level: 0, children: [] }], t2s);
  ok(toc[0].title === '第一章 起点', '目录标题转换');
});
