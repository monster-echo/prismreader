import { suite, eq, ok } from './harness';
import { splitSentences } from '../entry/src/main/ets/book/SpeechScript';

suite('speech sentences', () => {
  const text = '第一章 开始\n这是第一句。这是第二句！\n“第三句？”他问。最后一句';
  const list = splitSentences(text, 2);
  eq(list.map((s): string => s.text), ['第一章 开始', '这是第一句。', '这是第二句！', '“第三句？”', '他问。', '最后一句'], 'hard punctuation');
  eq(list[0].chapter, 2, 'chapter kept');
  eq(list[0].start, 0, 'start offset');
  ok(text.substring(list[1].start, list[1].end) === '这是第一句。', 'offsets map to original');

  const from = splitSentences(text, 0, text.indexOf('这是第二句'));
  eq(from.length, 4, 'fromOffset skips earlier text');
  eq(from[0].text, '这是第二句！', 'starts at requested sentence');

  const long = '这是一个很长的句子，'.repeat(20) + '结束。';
  const cut = splitSentences(long, 0);
  ok(cut.length > 1, 'long text split');
  ok(cut.every((s): boolean => s.text.length <= 120), 'each sentence bounded');

  eq(splitSentences('', 0).length, 0, 'empty text');
  eq(splitSentences('  \n  ', 0).length, 0, 'whitespace only');
});
