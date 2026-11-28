/**
 * 章内全文搜索。纯 TypeScript。
 * 大小写不敏感（西文按小写比对），带前后文各 18 个字。
 */
import { SearchHit } from './Model';

const CONTEXT = 18;

export function searchInText(text: string, query: string, chapter: number, caseSensitive: boolean = false,
  maxHits: number = 200): SearchHit[] {
  const hits: SearchHit[] = [];
  const q = caseSensitive ? query : query.toLowerCase();
  if (!q || !text) return hits;
  const hay = caseSensitive ? text : text.toLowerCase();
  let from = 0;
  while (hits.length < maxHits) {
    const at = hay.indexOf(q, from);
    if (at < 0) break;
    const lineStart = text.lastIndexOf('\n', at - 1) + 1;
    const lineEndIdx = text.indexOf('\n', at);
    const lineEnd = lineEndIdx < 0 ? text.length : lineEndIdx;
    const before = text.substring(Math.max(lineStart, at - CONTEXT), at);
    const after = text.substring(at + q.length, Math.min(lineEnd, at + q.length + CONTEXT));
    hits.push({
      chapter: chapter,
      start: at,
      end: at + q.length,
      before: before,
      match: text.substring(at, at + q.length),
      after: after
    });
    from = at + Math.max(1, q.length);
  }
  return hits;
}
