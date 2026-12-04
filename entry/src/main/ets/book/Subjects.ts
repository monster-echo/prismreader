/**
 * 内容分类（subject）清洗与展示。纯 TypeScript。
 *
 * EPUB 的 dc:subject、PDF 的 subject/keywords、用户手填的字符串都从这里过一遍：
 * 去空、去重、限制数量，避免把「Fiction / Literary」这种一串直接塞进一个 chip。
 */

export const UNCATEGORIZED: string = '未分类';
export const MAX_SUBJECTS: number = 8;

/** 逗号 / 分号 / 顿号 / 斜杠 / 竖线都当分隔符。 */
export function splitSubjectText(raw: string): string[] {
  if (!raw) return [];
  return raw
    .replace(/[\r\n]+/g, ' ')
    .split(/[;,，；、/|]+/)
    .map((s: string): string => s.replace(/\s+/g, ' ').trim())
    .filter((s: string): boolean => s.length > 0);
}

/** 清洗一组分类：去重、截断、过滤掉「未分类」占位。 */
export function cleanSubjects(values: string[]): string[] {
  const out: string[] = [];
  for (let i = 0; i < values.length; i++) {
    const parts = splitSubjectText(values[i]);
    for (let k = 0; k < parts.length; k++) {
      const name = parts[k].substring(0, 24);
      if (name === UNCATEGORIZED) continue;
      if (out.indexOf(name) >= 0) continue;
      out.push(name);
      if (out.length >= MAX_SUBJECTS) return out;
    }
  }
  return out;
}

/** 一本书的主分类（封面角标、列表副标题用）。 */
export function primarySubject(subjects: string[]): string {
  return subjects.length > 0 ? subjects[0] : UNCATEGORIZED;
}

/** 分类筛选用的字符串 → 干净名称。 */
export function subjectFilterName(filter: string): string {
  const prefix = 'subject:';
  return filter.indexOf(prefix) === 0 ? filter.substring(prefix.length) : '';
}
