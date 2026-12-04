/**
 * 把一章正文切成适合 TTS 的句子。纯 TypeScript，可在宿主机单测。
 *
 * 目标不是严格断句，而是让系统语音的停顿自然：优先在 。！？；… 和换行处切，
 * 引号跟随前一句；超长句在逗号/空格处兜底，避免单次合成超过引擎上限。
 */

export interface SpeechSentence {
  chapter: number;
  /** 章内扁平文本偏移 [start, end) */
  start: number;
  end: number;
  text: string;
}

const HARD_END: string = '。！？!?；;…\n\r';
const SOFT_END: string = '，,、：:）) ';
const MAX_LEN: number = 120;
const MIN_LEN: number = 2;

function isHard(ch: string): boolean {
  return HARD_END.indexOf(ch) >= 0;
}

function isSoft(ch: string): boolean {
  return SOFT_END.indexOf(ch) >= 0;
}

function pushSentence(out: SpeechSentence[], raw: string, chapter: number, from: number, to: number): void {
  let start = from;
  let end = to;
  while (start < end && /\s/.test(raw.charAt(start))) start++;
  while (end > start && /\s/.test(raw.charAt(end - 1))) end--;
  if (end - start < MIN_LEN) return;
  const text = raw.substring(start, end).replace(/\s+/g, ' ').trim();
  if (!text) return;
  out.push({ chapter: chapter, start: start, end: end, text: text });
}

/**
 * 从 fromOffset 开始切句。返回的 start/end 是原文字符偏移，供阅读器高亮和定位。
 */
export function splitSentences(text: string, chapter: number, fromOffset: number = 0): SpeechSentence[] {
  const out: SpeechSentence[] = [];
  if (!text) return out;
  const startAt = Math.max(0, Math.min(text.length, fromOffset));
  let sentenceStart = -1;
  let lastSoft = -1;
  let i = startAt;
  while (i < text.length) {
    const ch = text.charAt(i);
    if (sentenceStart < 0) {
      if (/\s/.test(ch)) {
        i++;
        continue;
      }
      sentenceStart = i;
      lastSoft = -1;
    }
    if (isHard(ch)) {
      // 句末引号 / 括号跟在本句里
      let end = i + 1;
      while (end < text.length && '”’」』）)》】'.indexOf(text.charAt(end)) >= 0) end++;
      pushSentence(out, text, chapter, sentenceStart, end);
      sentenceStart = -1;
      lastSoft = -1;
      i = end;
      continue;
    }
    if (isSoft(ch)) lastSoft = i + 1;
    if (i - sentenceStart + 1 >= MAX_LEN) {
      const end = lastSoft > sentenceStart ? lastSoft : i + 1;
      pushSentence(out, text, chapter, sentenceStart, end);
      sentenceStart = -1;
      lastSoft = -1;
      i = end;
      continue;
    }
    i++;
  }
  if (sentenceStart >= 0) pushSentence(out, text, chapter, sentenceStart, text.length);
  return out;
}

/** 一句话的估算朗读时长（毫秒），只用于阅读时长统计，不参与进度。 */
export function estimateSpeechMs(text: string): number {
  const n = Math.max(1, text.length);
  return Math.min(30000, Math.max(1200, Math.round(n * 180)));
}
