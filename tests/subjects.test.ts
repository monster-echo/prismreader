import { suite, eq, ok } from './harness';
import { UNCATEGORIZED, cleanSubjects, primarySubject, splitSubjectText, subjectFilterName } from '../entry/src/main/ets/book/Subjects';

suite('subjects', () => {
  eq(splitSubjectText('历史、技术, 文学;科幻'), ['历史', '技术', '文学', '科幻'], 'split common separators');
  eq(cleanSubjects(['历史、技术', '技术', '未分类', '  ']), ['历史', '技术'], 'dedupe and drop placeholder');
  eq(cleanSubjects(['a/b']), ['a', 'b'], 'slash split');
  eq(primarySubject([]), UNCATEGORIZED, 'empty primary');
  eq(primarySubject(['历史']), '历史', 'primary');
  eq(subjectFilterName('subject:历史'), '历史', 'filter name');
  ok(cleanSubjects(Array.from({ length: 20 }, (_v, i): string => `s${i}`)).length === 8, 'max 8');
});
