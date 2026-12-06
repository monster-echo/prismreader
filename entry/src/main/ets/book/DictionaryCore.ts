/**
 * 纯 TypeScript 词典核心与生词本逻辑（零 HarmonyOS 原生依赖，可在宿主机单测）。
 */

export interface DictDefinition {
  word: string;
  lemma: string;
  phonetic: string;
  meaning: string;
  source: 'offline' | 'online' | 'cache' | 'miss';
}

export interface VocabEntry {
  id: string;
  word: string;
  phonetic: string;
  meaning: string;
  bookId: string;
  bookTitle: string;
  context: string;
  createdAt: number;
}

/** 规范化待查文本：去首尾标点/引号/所有格，英文转小写。 */
export function normalizeLookupWord(raw: string): string {
  let s = (raw || '').trim();
  if (!s) return '';
  s = s.replace(/^[^A-Za-z0-9\u4e00-\u9fa5]+|[^A-Za-z0-9\u4e00-\u9fa5]+$/g, '');
  s = s.replace(/['’]s$/i, '');
  // 若选中一整句，优先提取第一个英文词或保留短词组
  if (/^[A-Za-z][A-Za-z\s'-]{0,40}$/.test(s)) {
    const firstWord = s.split(/\s+/)[0] || '';
    return firstWord.toLowerCase();
  }
  if (s.length > 32) return s.substring(0, 32);
  return s;
}

/** 为常见英语屈折变化生成按优先级排序的词元候选。 */
export function candidateStems(rawWord: string): string[] {
  const w = (rawWord || '').toLowerCase().trim();
  const out: string[] = [];
  const push = (s: string): void => {
    if (s.length >= 2 && out.indexOf(s) < 0) out.push(s);
  };
  if (!w) return out;
  push(w);
  if (w.length > 4 && w.endsWith('ies')) push(w.substring(0, w.length - 3) + 'y');
  if (w.length > 3 && (w.endsWith('es'))) {
    push(w.substring(0, w.length - 2));
    push(w.substring(0, w.length - 1));
  }
  if (w.length > 3 && w.endsWith('s') && !w.endsWith('ss')) {
    push(w.substring(0, w.length - 1));
  }
  if (w.length > 4 && w.endsWith('ied')) push(w.substring(0, w.length - 3) + 'y');
  if (w.length > 4 && w.endsWith('ed')) {
    const stem = w.substring(0, w.length - 2);
    push(stem);
    push(stem + 'e');
    if (stem.length >= 2 && stem.charAt(stem.length - 1) === stem.charAt(stem.length - 2)) {
      push(stem.substring(0, stem.length - 1));
    }
  }
  if (w.length > 5 && w.endsWith('ing')) {
    const stem = w.substring(0, w.length - 3);
    push(stem);
    push(stem + 'e');
    if (stem.length >= 2 && stem.charAt(stem.length - 1) === stem.charAt(stem.length - 2)) {
      push(stem.substring(0, stem.length - 1));
    }
  }
  if (w.length > 4 && w.endsWith('ly')) {
    push(w.substring(0, w.length - 2));
    if (w.endsWith('ily')) push(w.substring(0, w.length - 3) + 'y');
  }
  if (w.length > 4 && w.endsWith('er')) {
    push(w.substring(0, w.length - 2));
    push(w.substring(0, w.length - 1));
  }
  if (w.length > 5 && w.endsWith('est')) {
    push(w.substring(0, w.length - 3));
    push(w.substring(0, w.length - 2));
  }
  return out;
}

/** 从词典 Map（值格式 "phonetic|meaning"）中查找原词或词根。 */
export function lookupOfflineDict(rawWord: string, dict: Map<string, string>): DictDefinition | null {
  const norm = normalizeLookupWord(rawWord);
  if (!norm) return null;
  const candidates = /^[a-z]+$/.test(norm) ? candidateStems(norm) : [norm];
  for (let i = 0; i < candidates.length; i++) {
    const stem = candidates[i];
    const entry = dict.get(stem);
    if (!entry) continue;
    const sep = entry.indexOf('|');
    const phonetic = sep >= 0 ? entry.substring(0, sep) : '';
    const meaning = sep >= 0 ? entry.substring(sep + 1) : entry;
    return {
      word: norm,
      lemma: stem,
      phonetic: phonetic,
      meaning: meaning,
      source: 'offline'
    };
  }
  return null;
}

export function parseVocabList(raw: string): VocabEntry[] {
  if (!raw || !raw.trim()) return [];
  try {
    const arr = JSON.parse(raw) as VocabEntry[];
    if (!Array.isArray(arr)) return [];
    const out: VocabEntry[] = [];
    for (let i = 0; i < arr.length; i++) {
      const it = arr[i];
      if (!it || !it.word) continue;
      out.push({
        id: it.id || `v_${i}_${it.word}`,
        word: it.word,
        phonetic: it.phonetic || '',
        meaning: it.meaning || '',
        bookId: it.bookId || '',
        bookTitle: it.bookTitle || '',
        context: it.context || '',
        createdAt: typeof it.createdAt === 'number' ? it.createdAt : 0
      });
    }
    return out;
  } catch (_e) {
    return [];
  }
}

export function serializeVocabList(list: VocabEntry[]): string {
  return JSON.stringify(list);
}

export function exportVocabMarkdown(list: VocabEntry[]): string {
  if (list.length === 0) return '# 生词本\n\n暂无生词。\n';
  const lines: string[] = [`# 生词本（共 ${list.length} 词）`, ''];
  for (let i = 0; i < list.length; i++) {
    const v = list[i];
    const phon = v.phonetic ? ` ${v.phonetic}` : '';
    lines.push(`## ${v.word}${phon}`);
    if (v.meaning) lines.push(v.meaning);
    if (v.bookTitle) lines.push(`> 出处：《${v.bookTitle}》`);
    lines.push('');
  }
  return lines.join('\n');
}
