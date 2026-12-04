import { common, wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { textToSpeech } from '@kit.CoreSpeechKit';
import { connection } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BookRecord, ReadingLocator } from '../book/Model';
import { TextBookSource } from '../book/BookSource';
import { PdfBook } from '../book/PdfBook';
import { flattenBlocks } from '../book/Blocks';
import { SpeechSentence, splitSentences } from '../book/SpeechScript';
import { overallProgress } from '../book/Paginator';
import { AppConstants } from '../common/Constants';
import { AppStore } from './AppStore';
import { BookLoader, OpenedBook } from './BookLoader';
import { TtsSession } from './TtsSession';

const TAG = 'PrismTts';

export interface TtsVoice {
  person: number;
  label: string;
  language: string;
  style: string;
  installed: boolean;
}

function voiceLabel(person: number, description: string, gender: string): string {
  if (person === 13 || person === 0) return '聆小珊 · 女声';
  if (person === 21) return '凌飞哲 · 男声';
  if (person === 8) return 'Laura · 英文';
  const g = gender === 'Male' ? '男声' : '女声';
  return description ? `${description} · ${g}` : `${person} 号音色`;
}

/**
 * 全局朗读：和阅读页解耦，退出阅读器、切到后台都继续。
 *
 * - CoreSpeechKit 系统离线语音，按句合成；一句话读完再读下一句。
 * - AVSession 把书名 / 章节 / 当前句送到锁屏与控制中心，并接住播放控制。
 * - 后台音频任务 + isBackStage:true，让声音在后台不被杀。
 * - 阅读器只订阅 sentenceKey：高亮当前句、必要时自动翻页；退出阅读器不影响播放。
 */
@ObservedV2
export class TtsController {
  private static instance: TtsController | null = null;

  static getInstance(): TtsController {
    if (!TtsController.instance) TtsController.instance = new TtsController();
    return TtsController.instance;
  }

  @Trace active: boolean = false;
  @Trace playing: boolean = false;
  @Trace loading: boolean = false;
  @Trace supported: boolean = false;
  @Trace ready: boolean = false;
  @Trace error: string = '';
  @Trace bookId: string = '';
  @Trace bookTitle: string = '';
  @Trace coverPath: string = '';
  @Trace chapterIndex: number = 0;
  @Trace chapterTitle: string = '';
  @Trace sentenceText: string = '';
  @Trace sentenceStart: number = 0;
  @Trace sentenceEnd: number = 0;
  @Trace sentenceKey: string = '';
  @Trace sentenceIndex: number = 0;
  @Trace sentenceCount: number = 0;
  @Trace bookProgress: number = 0;
  @Trace voicePerson: number = 13;
  @Trace rate: number = 1;
  @Trace pitch: number = 1;
  @Trace voices: TtsVoice[] = [];
  @Trace voiceDownloading: boolean = false;
  @Trace voiceDownloadProgress: number = 0;
  @Trace voiceDownloadLabel: string = '';
  @Trace sleepMinutes: number = 0;
  @Trace sleepRemainSec: number = 0;

  private ctx: common.UIAbilityContext | null = null;
  private store: AppStore | null = null;
  private initialized: boolean = false;
  private engine: textToSpeech.TextToSpeechEngine | null = null;
  private enginePerson: number = -1;
  private book: BookRecord | null = null;
  private source: TextBookSource | null = null;
  private pdf: PdfBook | null = null;
  private queue: SpeechSentence[] = [];
  private token: number = 0;
  private requestId: string = '';
  private requestSeq: number = 0;
  private chapterLen: number = 0;
  private sentenceStartedAt: number = 0;
  private manualStop: boolean = false;
  private backgroundRunning: boolean = false;
  private session: TtsSession = new TtsSession();
  private sleepTimer: number = -1;
  private sleepDeadline: number = 0;
  private emptyPdfPages: number = 0;

  init(ctx: common.UIAbilityContext, store: AppStore): void {
    if (this.initialized) return;
    this.ctx = ctx;
    this.store = store;
    this.voicePerson = store.settings.ttsPerson > 0 ? store.settings.ttsPerson : 13;
    this.rate = store.settings.ttsRate || 1;
    this.pitch = store.settings.ttsPitch || 1;
    this.initialized = true;
    this.ensureEngine().catch((e: Error): void => {
      this.error = e.message;
    });
  }

  private async ensureEngine(): Promise<boolean> {
    if (!this.ctx) return false;
    if (this.engine && this.enginePerson === this.voicePerson) return true;
    if (!canIUse('SystemCapability.AI.TextToSpeech')) {
      this.supported = false;
      this.error = '朗读暂不可用';
      return false;
    }
    if (this.engine) {
      try {
        this.engine.stop();
        this.engine.shutdown();
      } catch (_e) {
        // ignore
      }
      this.engine = null;
    }
    try {
      const params: textToSpeech.CreateEngineParams = {
        language: 'zh-CN',
        person: this.voicePerson,
        online: 1,
        extraParams: { 'isBackStage': true }
      };
      const engine = await textToSpeech.createEngine(params);
      engine.setListener({
        onStart: (requestId: string, _response: textToSpeech.StartResponse): void => {
          if (requestId === this.requestId && !this.manualStop) {
            this.playing = true;
          }
        },
        onComplete: (requestId: string, response: textToSpeech.CompleteResponse): void => {
          // CoreSpeechKit 的 onComplete 会回调两次：type=0 仅代表音频合成完成（当前句仍在播放），
          // type=1 才是实际播报完毕。只在 type=1 且未被暂停时切到下一句，避免高亮超前或暂停后自动续播。
          if (requestId === this.requestId && !this.manualStop && this.playing && response && response.type === 1) {
            this.handleSentenceDone();
          }
        },
        onStop: (_requestId: string, _response: textToSpeech.StopResponse): void => {
          if (this.manualStop) this.manualStop = false;
        },
        onError: (requestId: string, code: number, message: string): void => {
          if (requestId !== this.requestId) return;
          this.playing = false;
          this.error = '朗读暂不可用';
          hilog.warn(0x0001, TAG, 'speak error code=%{public}d msg=%{public}s', code, message);
        }
      });
      this.engine = engine;
      this.enginePerson = this.voicePerson;
      this.supported = true;
      this.ready = true;
      await this.loadVoices(engine);
      return true;
    } catch (e) {
      hilog.warn(0x0001, TAG, 'create engine failed person=%{public}d: %{public}s', this.voicePerson,
        e instanceof Error ? e.message : JSON.stringify(e));
      // 某些音色（如凌飞哲）需要先下载；服务重启后可能不可用。
      // 回落到已安装的聆小珊，保证「点听书就能出声」，不让用户卡在错误里。
      if (this.voicePerson !== 13) {
        this.voicePerson = 13;
        this.engine = null;
        this.enginePerson = -1;
        if (this.store) {
          this.store.settings.ttsPerson = 13;
          this.store.settingsChanged();
        }
        return this.ensureEngine();
      }
      this.supported = false;
      this.ready = false;
      this.error = '朗读暂不可用';
      return false;
    }
  }

  private async loadVoices(engine: textToSpeech.TextToSpeechEngine): Promise<void> {
    let list: textToSpeech.VoiceInfo[] = [];
    try {
      list = await engine.listVoices({ requestId: 'prism_voices', online: 1 });
    } catch (_e) {
      list = [];
    }
    const out: TtsVoice[] = [];
    for (let i = 0; i < list.length; i++) {
      const v = list[i];
      if (v.language.indexOf('zh') !== 0) continue;
      if (v.status === 'EOM') continue;
      if (out.some((x: TtsVoice): boolean => x.person === v.person)) continue;
      out.push({
        person: v.person,
        label: voiceLabel(v.person, v.description, v.gender),
        language: v.language,
        style: v.style,
        installed: v.status === 'INSTALLED'
      });
    }
    if (out.length === 0) {
      out.push({ person: 13, label: '聆小珊 · 女声', language: 'zh-CN', style: 'interaction-broadcast', installed: true });
      out.push({ person: 21, label: '凌飞哲 · 男声', language: 'zh-CN', style: 'interaction-broadcast', installed: false });
    }
    this.voices = out;
    if (!out.some((x: TtsVoice): boolean => x.person === this.voicePerson)) {
      this.voicePerson = out[0].person;
    }
  }

  async startAt(book: BookRecord, chapter: number, start: number): Promise<void> {
    const ctx = this.ctx || (this.store ? this.store.getContext() : null);
    if (!ctx || !this.store) {
      this.error = '应用尚未准备好';
      return;
    }
    this.ctx = ctx;
    this.stopInternal();
    this.book = book;
    this.bookId = book.id;
    this.bookTitle = book.title;
    this.coverPath = book.coverPath;
    this.active = true;
    this.loading = true;
    this.error = '';
    this.emptyPdfPages = 0;
    this.bookProgress = 0;
    this.sentenceText = '';
    this.sentenceKey = '';
    this.sentenceCount = 0;
    this.sentenceIndex = 0;
    const token = ++this.token;
    const opened: OpenedBook = await BookLoader.open(ctx, book, '', null);
    if (token !== this.token) return;
    if (opened.error || (!opened.text && !opened.pdf)) {
      this.fail(opened.error || '这本书暂时无法朗读');
      return;
    }
    this.source = opened.text;
    this.pdf = opened.pdf;
    const ok = await this.ensureEngine();
    if (!ok || token !== this.token) {
      this.fail(this.error || '系统朗读引擎不可用');
      return;
    }
    await this.startBackground();
    await this.session.start(ctx, book.id, book.title, '听书', this.coverFile(), {
      onPlay: (): void => {
        this.resume();
      },
      onPause: (): void => {
        this.pause();
      },
      onNext: (): void => {
        this.nextChapter();
      },
      onPrevious: (): void => {
        this.previousChapter();
      },
      onStop: (): void => {
        this.stop();
      }
    });
    await this.loadChapter(chapter, start, true);
  }

  private coverFile(): string {
    return this.coverPath ? `file://${this.coverPath}` : '';
  }

  private fail(message: string): void {
    this.error = message;
    this.active = false;
    this.playing = false;
    this.loading = false;
    this.stopBackground();
    this.session.release().catch((): void => {});
  }

  private async loadChapter(chapter: number, start: number, autoplay: boolean): Promise<void> {
    if (!this.source && !this.pdf) return;
    const token = ++this.token;
    this.loading = true;
    this.error = '';
    let text = '';
    let title = '';
    let page = 0;
    if (this.source) {
      if (chapter < 0 || chapter >= this.source.sections.length) {
        this.finishBook();
        return;
      }
      try {
        const section = await this.source.loadSection(chapter);
        if (token !== this.token) return;
        text = flattenBlocks(section.blocks);
        title = this.source.sections[chapter].title || `第 ${chapter + 1} 章`;
        this.chapterLen = Math.max(1, text.length);
      } catch (e) {
        this.fail('这一章读取失败');
        return;
      }
    } else if (this.pdf) {
      const total = this.pdf.pageCount;
      if (chapter < 0 || chapter >= total) {
        this.finishBook();
        return;
      }
      text = this.pdf.pageText(chapter);
      title = `第 ${chapter + 1} 页`;
      this.chapterLen = Math.max(1, text.length);
      page = chapter;
      if (!text) {
        this.emptyPdfPages++;
        if (this.emptyPdfPages > 3) {
          this.fail('这本 PDF 没有可朗读的文字（可能是扫描件）');
          return;
        }
        await this.loadChapter(chapter + 1, 0, autoplay);
        return;
      }
      this.emptyPdfPages = 0;
    }
    this.chapterIndex = chapter;
    this.chapterTitle = title;
    this.queue = splitSentences(text, chapter, start);
    this.sentenceIndex = 0;
    this.sentenceCount = this.queue.length;
    this.loading = false;
    this.updateProgress();
    if (this.queue.length === 0) {
      await this.nextChapter();
      return;
    }
    if (autoplay) {
      this.speakCurrent();
    } else {
      const s = this.queue[0];
      this.setSentence(s);
    }
  }

  private setSentence(s: SpeechSentence): void {
    this.sentenceText = s.text;
    this.sentenceStart = s.start;
    this.sentenceEnd = s.end;
    this.sentenceKey = `${this.bookId}:${s.chapter}:${s.start}:${this.sentenceIndex}`;
    this.updateProgress();
    this.session.update(this.bookId, this.bookTitle, `${this.chapterTitle} · 听书`, this.coverFile(),
      this.playing).catch((): void => {});
  }

  private async speakCurrent(): Promise<void> {
    if (!this.active || this.queue.length === 0) return;
    const s = this.queue[Math.min(this.sentenceIndex, this.queue.length - 1)];
    this.setSentence(s);
    const ok = await this.ensureEngine();
    if (!ok) return;
    this.requestSeq++;
    this.requestId = `prism${Date.now()}${this.requestSeq}`;
    this.manualStop = false;
    this.playing = true;
    this.loading = false;
    this.sentenceStartedAt = Date.now();
    try {
      this.engine?.speak(s.text, {
        requestId: this.requestId,
        extraParams: { 'isBackStage': true, 'speed': this.rate, 'pitch': this.pitch }
      });
    } catch (e) {
      this.playing = false;
      this.error = '朗读启动失败';
      hilog.warn(0x0001, TAG, 'speak failed: %{public}s',
        e instanceof Error ? e.message : JSON.stringify(e));
    }
  }

  private handleSentenceDone(): void {
    if (!this.active) return;
    const elapsed = Math.max(300, Date.now() - this.sentenceStartedAt);
    this.saveProgress(elapsed);
    this.sentenceIndex++;
    if (this.sentenceIndex < this.queue.length) {
      this.speakCurrent();
      return;
    }
    this.nextChapter();
  }

  private saveProgress(elapsedMs: number): void {
    if (!this.book || !this.store) return;
    const page = this.pdf ? this.chapterIndex : 0;
    const locator: ReadingLocator = {
      chapter: this.chapterIndex,
      start: this.sentenceStart,
      page: page,
      excerpt: this.sentenceText.substring(0, 40)
    };
    this.store.reportProgress(this.book.id, locator, this.chapterTitle, this.bookProgress, elapsedMs);
  }

  private updateProgress(): void {
    if (this.source) {
      const s = this.queue.length > 0 ? this.queue[Math.min(this.sentenceIndex, this.queue.length - 1)] : null;
      const ratio = s ? s.start / this.chapterLen : 0;
      this.bookProgress = overallProgress(this.source.weights, this.chapterIndex, ratio);
    } else if (this.pdf) {
      this.bookProgress = Math.min(1, (this.chapterIndex + 1) / Math.max(1, this.pdf.pageCount));
    }
  }

  pause(): void {
    if (!this.active) return;
    this.manualStop = true;
    // 立刻作废当前 requestId，防止引擎 stop() 前后残余的 onStart / onComplete 回调把状态改回播放中
    this.requestSeq++;
    this.requestId = '';
    this.playing = false;
    try {
      this.engine?.stop();
    } catch (_e) {
      // ignore
    }
    this.session.update(this.bookId, this.bookTitle, `${this.chapterTitle} · 已暂停`, this.coverFile(), false)
      .catch((): void => {});
  }

  resume(): void {
    if (!this.active) return;
    if (this.queue.length === 0) {
      this.loadChapter(this.chapterIndex, this.sentenceStart, true).catch((): void => {});
      return;
    }
    this.speakCurrent();
  }

  toggle(): void {
    if (this.playing) this.pause();
    else this.resume();
  }

  nextChapter(): void {
    if (!this.active) return;
    const next = this.chapterIndex + 1;
    if (this.source && next >= this.source.sections.length) {
      this.stop();
      return;
    }
    if (this.pdf && next >= this.pdf.pageCount) {
      this.stop();
      return;
    }
    const wasPlaying = this.playing;
    this.loadChapter(next, 0, wasPlaying).catch((): void => {});
  }

  previousChapter(): void {
    if (!this.active) return;
    const wasPlaying = this.playing;
    this.loadChapter(Math.max(0, this.chapterIndex - 1), 0, wasPlaying).catch((): void => {});
  }

  private finishBook(): void {
    // 整本读完：把进度封顶，再停掉后台任务和媒体会话，避免空转
    if (this.book && this.store) {
      this.bookProgress = 1;
      const locator: ReadingLocator = {
        chapter: this.chapterIndex,
        start: this.chapterLen,
        page: this.pdf ? Math.max(0, this.pdf.pageCount - 1) : 0,
        excerpt: ''
      };
      this.store.reportProgress(this.book.id, locator, this.chapterTitle, 1, 0);
    }
    this.stop();
  }

  /** 语速/音调只影响之后的句子；正在朗读时在松手后从当前句重启。 */
  setRate(value: number, apply: boolean = true): void {
    const next = Math.min(1.6, Math.max(0.6, Math.round(value * 10) / 10));
    const changed = next !== this.rate;
    this.rate = next;
    if (changed && this.store) {
      this.store.settings.ttsRate = next;
      this.store.settingsChanged();
    }
    if (apply) this.reapplyProsody();
  }

  setPitch(value: number, apply: boolean = true): void {
    const next = Math.min(1.3, Math.max(0.7, Math.round(value * 20) / 20));
    const changed = next !== this.pitch;
    this.pitch = next;
    if (changed && this.store) {
      this.store.settings.ttsPitch = next;
      this.store.settingsChanged();
    }
    if (apply) this.reapplyProsody();
  }

  private reapplyProsody(): void {
    if (!this.active) return;
    try {
      this.engine?.stop();
    } catch (_e) {
      // ignore
    }
    this.speakCurrent();
  }

  setVoice(person: number): void {
    if (person === this.voicePerson || this.voiceDownloading) return;
    let target: TtsVoice | null = null;
    for (let i = 0; i < this.voices.length; i++) {
      if (this.voices[i].person === person) target = this.voices[i];
    }
    if (target && !target.installed) {
      this.downloadVoice(target);
      return;
    }
    this.applyVoice(person);
  }

  /** 把某个音色标记为已安装并切过去；下载回调与「已下载」错误共用。 */
  private applyDownloaded(person: number): void {
    const next: TtsVoice[] = [];
    for (let i = 0; i < this.voices.length; i++) {
      const x = this.voices[i];
      next.push({
        person: x.person, label: x.label, language: x.language, style: x.style,
        installed: x.person === person ? true : x.installed
      });
    }
    this.voices = next;
    this.applyVoice(person);
  }

  private logDownloadError(err: BusinessError): void {
    hilog.warn(0x0001, TAG, 'download voice failed code=%{public}d msg=%{public}s',
      err.code, err.message);
  }

  /** 系统音色需要先下载（凌飞哲 / Laura）。下载完再切，播放不中断。 */
  private downloadVoice(v: TtsVoice): void {
    if (!connection.hasDefaultNetSync()) {
      this.error = '需要联网下载音色';
      return;
    }
    this.voiceDownloading = true;
    this.voiceDownloadProgress = 0;
    this.voiceDownloadLabel = v.label;
    this.error = '';
    const params: textToSpeech.VoiceDownload = {
      requestId: `prismdl${Date.now()}`,
      language: v.language || 'zh-CN',
      person: v.person,
      style: v.style || 'interaction-broadcast'
    };
    try {
      textToSpeech.downloadVoice(params, (err: BusinessError, resp: textToSpeech.DownloadResponse): void => {
        if (err) {
          this.voiceDownloading = false;
          this.logDownloadError(err);
          // 1002300010：音色已在系统里下载过，直接切过去，不当作失败
          if (err.code === 1002300010) {
            this.applyDownloaded(v.person);
            return;
          }
          this.error = '音色下载失败';
          return;
        }
        resp.on('progress', (p: string): void => {
          const n = parseInt(p, 10);
          if (!isNaN(n)) this.voiceDownloadProgress = Math.max(0, Math.min(100, n));
        });
        resp.on('complete', (info: textToSpeech.VoiceInfo): void => {
          this.voiceDownloading = false;
          this.voiceDownloadProgress = 100;
          this.applyDownloaded(info && info.person ? info.person : v.person);
        });
        resp.on('cancel', (_msg: string): void => {
          this.voiceDownloading = false;
          this.voiceDownloadProgress = 0;
        });
        resp.on('error', (e: BusinessError): void => {
          this.voiceDownloading = false;
          this.logDownloadError(e);
          this.error = '音色下载失败';
        });
      });
    } catch (e) {
      this.voiceDownloading = false;
      this.error = '音色下载失败';
      hilog.warn(0x0001, TAG, 'download voice failed: %{public}s',
        e instanceof Error ? e.message : JSON.stringify(e));
    }
  }

  private applyVoice(person: number): void {
    if (person === this.voicePerson) return;
    const wasPlaying = this.playing;
    this.voicePerson = person;
    if (this.store) {
      this.store.settings.ttsPerson = person;
      this.store.settingsChanged();
    }
    if (!this.active) {
      this.engine = null;
      this.enginePerson = -1;
      this.ensureEngine().catch((): void => {});
      return;
    }
    this.pause();
    this.engine = null;
    this.enginePerson = -1;
    this.ensureEngine().then((ok: boolean): void => {
      if (ok && wasPlaying) this.speakCurrent();
    }).catch((): void => {});
  }

  setSleep(minutes: number): void {
    this.clearSleep();
    this.sleepMinutes = minutes;
    if (minutes <= 0) {
      this.sleepRemainSec = 0;
      return;
    }
    this.sleepDeadline = Date.now() + minutes * 60000;
    this.sleepRemainSec = minutes * 60;
    this.sleepTimer = setInterval((): void => {
      const remain = Math.max(0, Math.round((this.sleepDeadline - Date.now()) / 1000));
      this.sleepRemainSec = remain;
      if (remain <= 0) {
        this.clearSleep();
        this.sleepMinutes = 0;
        this.pause();
      }
    }, 1000);
  }

  private clearSleep(): void {
    if (this.sleepTimer >= 0) {
      clearInterval(this.sleepTimer);
      this.sleepTimer = -1;
    }
    this.sleepRemainSec = 0;
  }

  stop(): void {
    this.stopInternal();
    this.active = false;
    this.playing = false;
    this.loading = false;
    this.sentenceText = '';
    this.sentenceKey = '';
    this.chapterTitle = '';
    this.bookProgress = 0;
    this.book = null;
    this.bookId = '';
    this.bookTitle = '';
    this.coverPath = '';
    this.clearSleep();
    this.sleepMinutes = 0;
  }

  private stopInternal(): void {
    this.token++;
    this.requestId = '';
    this.manualStop = true;
    try {
      this.engine?.stop();
    } catch (_e) {
      // ignore
    }
    this.playing = false;
    this.loading = false;
    this.queue = [];
    this.sentenceCount = 0;
    this.sentenceIndex = 0;
    this.source = null;
    if (this.pdf) {
      try {
        this.pdf.release();
      } catch (_e) {
        // ignore
      }
      this.pdf = null;
    }
    this.stopBackground();
    this.session.release().catch((): void => {});
  }

  private async startBackground(): Promise<void> {
    if (this.backgroundRunning || !this.ctx) return;
    try {
      const info: wantAgent.WantAgentInfo = {
        wants: [{ bundleName: AppConstants.BUNDLE_NAME, abilityName: 'EntryAbility' }],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent = await wantAgent.getWantAgent(info);
      await backgroundTaskManager.startBackgroundRunning(this.ctx,
        backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK, agent);
      this.backgroundRunning = true;
    } catch (e) {
      hilog.warn(0x0001, TAG, 'background task failed: %{public}s',
        e instanceof Error ? e.message : JSON.stringify(e));
    }
  }

  private stopBackground(): void {
    if (!this.backgroundRunning || !this.ctx) return;
    backgroundTaskManager.stopBackgroundRunning(this.ctx).catch((): void => {});
    this.backgroundRunning = false;
  }
}
