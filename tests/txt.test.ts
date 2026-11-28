import { suite, ok, eq } from './harness';
import { isChapterTitle, detectHardWrapped, joinHardWrapped, cleanLines } from '../entry/src/main/ets/book/TxtDetector';

suite('isChapterTitle', () => {
  const yes = [
    '第一章 山谷来信', '第1章 旧图书馆', '第十二章：归途', '第 3 卷 风',
    '卷三 北上', '第三部', '第五回 悟空', 'Chapter 12 The Clock Tower', 'CHAPTER 3',
    'Prologue', 'Epilogue: ten years later', '楔子', '序章：开端', '前言', '后记', '尾声', '终章', '番外 小剧场',
    '一、总体设计', '二.需求', '1. 简介', '12、附录说明', '【第一章】', '正文', '（完）'.replace('（完）', '全文完')
  ];
  for (const t of yes) ok(isChapterTitle(t), `title: ${t}`);
  const no = [
    '他翻开第一章，开始读了起来。', '第一次见到她是在三年前。', '2020.05.01 出发', '温度 36.5 度',
    '这是正文里普通的一句话。', '', 'Chapter', '第一章' + '很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长很长'.repeat(2),
    '3.14159 是圆周率', '第章'
  ];
  for (const t of no) ok(!isChapterTitle(t), `not title: ${t}`);
});

suite('cleanLines', () => {
  eq(cleanLines(['\uFEFF标题', '　　缩进的段落  ', '', '   ', '普通行\r', '\t\t制表符缩进']), ['标题', '缩进的段落', '普通行', '制表符缩进'], 'BOM, indent, trailing space, blank lines');
});

suite('detectHardWrapped / joinHardWrapped', () => {
  const normal: string[] = [];
  for (let i = 0; i < 40; i++) normal.push('这是第' + i + '段正常排版的文字，每一行都是一个完整的段落，以句号结尾。');
  eq(detectHardWrapped(normal), false, 'normal paragraphs are not hard-wrapped');

  const para = '山谷里的风从北面吹来带着松脂和潮湿泥土的气味掠过一排排安静的屋顶远处的钟楼敲了六下最后一声被风拉得很长像是有人在水面上轻轻划了一道';
  const wrapped: string[] = [];
  for (let i = 0; i < 10; i++) {
    for (let k = 0; k < para.length; k += 24) wrapped.push((k === 0 ? '\u3000\u3000' : '') + para.substring(k, k + 24));
  }
  eq(detectHardWrapped(wrapped), true, 'fixed-width wrapped lines detected');
  const joined = joinHardWrapped(wrapped);
  eq(joined.length, 10, 'one paragraph per indent group');
  eq(joined[0], para, 'lines concatenated without separators');

  const mixed = ['第一章 开始', '第一段第一行', '第一段第二行', '', '　　第二段'];
  eq(joinHardWrapped(mixed), ['第一章 开始', '第一段第一行第一段第二行', '第二段'], 'blank line and indent both start a new paragraph');
});
