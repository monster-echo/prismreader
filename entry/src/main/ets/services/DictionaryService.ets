import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  DictDefinition,
  VocabEntry,
  candidateStems,
  lookupOfflineDict,
  normalizeLookupWord,
  parseVocabList,
  serializeVocabList
} from '../book/DictionaryCore';
import { ReaderDatabase } from './ReaderDatabase';

const TAG = 'PrismDict';
const KEY_VOCAB = 'vocab_list';
const KEY_CACHE = 'dict_cache';
const MAX_CACHE = 200;

interface ApiPhonetic {
  text?: string;
}

interface ApiDef {
  definition?: string;
}

interface ApiMeaning {
  partOfSpeech?: string;
  definitions?: ApiDef[];
}

interface ApiDictEntry {
  word?: string;
  phonetic?: string;
  phonetics?: ApiPhonetic[];
  meanings?: ApiMeaning[];
}

interface CacheEntry {
  word: string;
  phonetic: string;
  meaning: string;
}

/**
 * 词典与生词本服务：内置离线英汉核心词库 + 词形还原 + 在线词典查询缓存 + RDB 生词本持久化。
 */
@ObservedV2
export class DictionaryService {
  private static instance: DictionaryService | null = null;

  @Trace vocabList: VocabEntry[] = [];

  private coreDict: Map<string, string> = new Map();
  private onlineCache: Map<string, CacheEntry> = new Map();
  private dictLoaded: boolean = false;
  private vocabLoaded: boolean = false;
  private decoder: util.TextDecoder = util.TextDecoder.create('utf-8');

  static getInstance(): DictionaryService {
    if (!DictionaryService.instance) {
      DictionaryService.instance = new DictionaryService();
    }
    return DictionaryService.instance;
  }

  async ensureLoaded(ctx: common.Context | null, db: ReaderDatabase): Promise<void> {
    if (!this.dictLoaded && ctx) {
      this.loadCoreDict(ctx);
    }
    if (!this.vocabLoaded) {
      this.vocabLoaded = true;
      try {
        const rawVocab = await db.getSetting(KEY_VOCAB);
        this.vocabList = parseVocabList(rawVocab);
        const rawCache = await db.getSetting(KEY_CACHE);
        if (rawCache) {
          const parsed = JSON.parse(rawCache) as CacheEntry[];
          if (Array.isArray(parsed)) {
            for (let i = 0; i < parsed.length; i++) {
              const c = parsed[i];
              if (c && c.word && c.meaning) this.onlineCache.set(c.word, c);
            }
          }
        }
      } catch (e) {
        hilog.warn(0x0001, TAG, 'load vocab/cache failed: %{public}s', e instanceof Error ? e.message : JSON.stringify(e));
      }
    }
  }

  private loadCoreDict(ctx: common.Context): void {
    this.dictLoaded = true;
    try {
      const raw = ctx.resourceManager.getRawFileContentSync('dict/en_zh_core.json');
      const jsonStr = this.decoder.decode(raw);
      const obj = JSON.parse(jsonStr) as Record<string, string>;
      const keys = Object.keys(obj);
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        const v = obj[k];
        if (typeof v === 'string' && v) {
          this.coreDict.set(k.toLowerCase(), v);
        }
      }
      hilog.info(0x0001, TAG, 'loaded core dict: %{public}d entries', this.coreDict.size);
    } catch (e) {
      hilog.warn(0x0001, TAG, 'load core dict failed: %{public}s', e instanceof Error ? e.message : JSON.stringify(e));
    }
  }

  /** 先查本地词库（含词形还原），再查缓存，最后尝试在线英语词典接口。 */
  async lookup(ctx: common.Context | null, db: ReaderDatabase, rawWord: string): Promise<DictDefinition> {
    await this.ensureLoaded(ctx, db);
    const norm = normalizeLookupWord(rawWord);
    if (!norm) {
      return { word: '', lemma: '', phonetic: '', meaning: '', source: 'miss' };
    }
    const offline = lookupOfflineDict(norm, this.coreDict);
    if (offline) {
      return offline;
    }

    const stems = /^[a-z]+$/.test(norm) ? candidateStems(norm) : [norm];
    for (let i = 0; i < stems.length; i++) {
      const hit = this.onlineCache.get(stems[i]);
      if (hit) {
        return {
          word: norm,
          lemma: stems[i],
          phonetic: hit.phonetic,
          meaning: hit.meaning,
          source: 'cache'
        };
      }
    }

    // 仅对纯英文单词请求在线免费词典补充；中文长短语引导走网页释义或直接收词
    if (/^[a-z]{2,28}$/.test(norm)) {
      const online = await this.fetchOnline(norm, stems, db);
      if (online) return online;
    }

    return { word: norm, lemma: norm, phonetic: '', meaning: '', source: 'miss' };
  }

  private async fetchOnline(word: string, stems: string[], db: ReaderDatabase): Promise<DictDefinition | null> {
    const req = http.createHttp();
    try {
      for (let i = 0; i < Math.min(2, stems.length); i++) {
        const query = stems[i];
        const url = `https://api.dictionaryapi.dev/api/v2/entries/en/${encodeURIComponent(query)}`;
        const resp = await req.request(url, {
          method: http.RequestMethod.GET,
          connectTimeout: 3000,
          readTimeout: 3500
        });
        if (resp.responseCode !== 200 || typeof resp.result !== 'string') continue;
        const parsed = JSON.parse(resp.result) as ApiDictEntry[];
        if (!Array.isArray(parsed) || parsed.length === 0) continue;
        const first = parsed[0];
        let phonetic = first.phonetic || '';
        if (!phonetic && Array.isArray(first.phonetics)) {
          for (let p = 0; p < first.phonetics.length; p++) {
            const pt = first.phonetics[p].text;
            if (pt) {
              phonetic = pt;
              break;
            }
          }
        }
        const lines: string[] = [];
        if (Array.isArray(first.meanings)) {
          for (let m = 0; m < Math.min(2, first.meanings.length); m++) {
            const mn = first.meanings[m];
            const pos = mn.partOfSpeech ? `${mn.partOfSpeech}. ` : '';
            const def = Array.isArray(mn.definitions) && mn.definitions.length > 0
              ? (mn.definitions[0].definition || '')
              : '';
            if (def) lines.push(`${pos}${def}`);
          }
        }
        const meaning = lines.join('\n');
        if (meaning) {
          this.putCache(query, phonetic, meaning, db);
          return { word: word, lemma: query, phonetic: phonetic, meaning: meaning, source: 'online' };
        }
      }
    } catch (_e) {
      // 离线或超时时静默降级为 miss
    } finally {
      req.destroy();
    }
    return null;
  }

  private putCache(word: string, phonetic: string, meaning: string, db: ReaderDatabase): void {
    if (this.onlineCache.size >= MAX_CACHE) {
      const firstKey = this.onlineCache.keys().next();
      if (!firstKey.done && firstKey.value) {
        this.onlineCache.delete(firstKey.value);
      }
    }
    this.onlineCache.set(word, { word: word, phonetic: phonetic, meaning: meaning });
    const list: CacheEntry[] = [];
    this.onlineCache.forEach((v: CacheEntry): void => {
      list.push(v);
    });
    db.setSetting(KEY_CACHE, JSON.stringify(list)).catch((): void => {});
  }

  isSaved(word: string): boolean {
    const norm = normalizeLookupWord(word).toLowerCase();
    if (!norm) return false;
    for (let i = 0; i < this.vocabList.length; i++) {
      if (this.vocabList[i].word.toLowerCase() === norm) return true;
    }
    return false;
  }

  async toggleSave(db: ReaderDatabase, entry: VocabEntry): Promise<boolean> {
    const norm = normalizeLookupWord(entry.word).toLowerCase();
    if (!norm) return false;
    const idx = this.vocabList.findIndex((v: VocabEntry): boolean => v.word.toLowerCase() === norm);
    if (idx >= 0) {
      const next = this.vocabList.slice();
      next.splice(idx, 1);
      this.vocabList = next;
      await db.setSetting(KEY_VOCAB, serializeVocabList(this.vocabList));
      return false;
    }
    const saved: VocabEntry = {
      id: entry.id || `v_${Date.now()}_${norm}`,
      word: norm,
      phonetic: entry.phonetic,
      meaning: entry.meaning,
      bookId: entry.bookId,
      bookTitle: entry.bookTitle,
      context: entry.context,
      createdAt: entry.createdAt || Date.now()
    };
    this.vocabList = [saved].concat(this.vocabList);
    await db.setSetting(KEY_VOCAB, serializeVocabList(this.vocabList));
    return true;
  }

  async removeVocab(db: ReaderDatabase, id: string): Promise<void> {
    this.vocabList = this.vocabList.filter((v: VocabEntry): boolean => v.id !== id);
    await db.setSetting(KEY_VOCAB, serializeVocabList(this.vocabList));
  }
}
