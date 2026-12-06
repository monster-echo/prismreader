import { suite, ok, eq } from './harness';
import {
  VocabEntry,
  candidateStems,
  exportVocabMarkdown,
  lookupOfflineDict,
  normalizeLookupWord,
  parseVocabList,
  serializeVocabList
} from '../entry/src/main/ets/book/DictionaryCore';

suite('dictionary core', () => {
  eq(normalizeLookupWord('  "Curious!" '), 'curious', 'strips quotes and punctuation');
  eq(normalizeLookupWord("Alice's"), 'alice', 'strips possessive apostrophe');
  eq(normalizeLookupWord('wonderland adventure'), 'wonderland', 'extracts leading word from phrase');
  eq(normalizeLookupWord('  春风十里 '), '春风十里', 'preserves CJK short phrase');

  const stems = candidateStems('running');
  ok(stems.indexOf('run') >= 0, 'doubled consonant ing stem -> run');
  ok(candidateStems('stories').indexOf('story') >= 0, 'ies -> y stem');
  ok(candidateStems('stopped').indexOf('stop') >= 0, 'doubled consonant ed stem -> stop');
  ok(candidateStems('quickly').indexOf('quick') >= 0, 'ly -> base stem');

  const dict = new Map<string, string>([
    ['curious', '/ˈkjʊəriəs/|adj. 好奇的'],
    ['run', '/rʌn/|v. 奔跑；运行'],
    ['wonderland', '/ˈwʌndəlænd/|n. 仙境']
  ]);

  const exact = lookupOfflineDict('Wonderland.', dict);
  ok(exact !== null && exact.lemma === 'wonderland' && exact.source === 'offline', 'exact offline match');
  eq(exact ? exact.phonetic : '', '/ˈwʌndəlænd/', 'phonetic parsed');

  const inflected = lookupOfflineDict('running', dict);
  ok(inflected !== null && inflected.lemma === 'run' && inflected.word === 'running', 'inflection stem hit');
  eq(lookupOfflineDict('unlistedxyz', dict), null, 'unknown word returns null');

  const sampleList: VocabEntry[] = [
    {
      id: 'v1',
      word: 'curious',
      phonetic: '/ˈkjʊəriəs/',
      meaning: 'adj. 好奇的',
      bookId: 'b1',
      bookTitle: 'Alice',
      context: '',
      createdAt: 1700000000000
    }
  ];
  const round = parseVocabList(serializeVocabList(sampleList));
  eq(round.length, 1, 'vocab serialize/parse roundtrip');
  eq(round[0].word, 'curious', 'vocab word preserved');
  const md = exportVocabMarkdown(round);
  ok(md.indexOf('## curious /ˈkjʊəriəs/') >= 0 && md.indexOf('《Alice》') >= 0, 'vocab markdown export');
});
