import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { formBindingData, formProvider } from '@kit.FormKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BookRecord } from '../book/Model';
import { AppConstants } from '../common/Constants';

const TAG = 'PrismReadingCard';
const SNAPSHOT_KEY = 'reading_card_snapshot';
const FORMS_KEY = 'reading_card_forms';

export interface ReadingCardSnapshot {
  bookId: string;
  title: string;
  chapter: string;
  progress: number;
}

export interface ReadingCardPayload {
  hasBook: boolean;
  title: string;
  chapter: string;
  progressText: string;
  progress: number;
  bookId: string;
}

/** 桌面阅读卡：主进程写快照并刷新卡片，FormAbility 只读快照。 */
export class ReadingCard {
  static empty(): ReadingCardSnapshot {
    return { bookId: '', title: '棱镜阅读器', chapter: '选一本书开始', progress: 0 };
  }

  private static prefs(ctx: common.Context): preferences.Preferences | null {
    try {
      return preferences.getPreferencesSync(ctx, { name: AppConstants.PREFS_NAME });
    } catch (_e) {
      return null;
    }
  }

  static toPayload(s: ReadingCardSnapshot): ReadingCardPayload {
    return {
      hasBook: s.bookId.length > 0,
      title: s.title || '棱镜阅读器',
      chapter: s.chapter || '选一本书开始',
      progressText: s.bookId ? `${Math.round(s.progress * 100)}%` : '',
      progress: Math.max(0, Math.min(100, Math.round(s.progress * 100))),
      bookId: s.bookId
    };
  }

  static read(ctx: common.Context): ReadingCardSnapshot {
    const p = ReadingCard.prefs(ctx);
    if (!p) return ReadingCard.empty();
    try {
      const raw = p.getSync(SNAPSHOT_KEY, '') as string;
      if (!raw) return ReadingCard.empty();
      const parsed = JSON.parse(raw) as ReadingCardSnapshot;
      if (!parsed || typeof parsed.title !== 'string') return ReadingCard.empty();
      return {
        bookId: typeof parsed.bookId === 'string' ? parsed.bookId : '',
        title: parsed.title || '棱镜阅读器',
        chapter: typeof parsed.chapter === 'string' ? parsed.chapter : '',
        progress: typeof parsed.progress === 'number' ? parsed.progress : 0
      };
    } catch (_e) {
      return ReadingCard.empty();
    }
  }

  static bindings(s: ReadingCardSnapshot): ReadingCardPayload {
    return ReadingCard.toPayload(s);
  }

  /** 主进程：进度变化时更新快照和桌面上所有阅读卡。 */
  static publish(ctx: common.Context, book: BookRecord, chapterTitle: string, progress: number): void {
    const p = ReadingCard.prefs(ctx);
    if (!p) return;
    const snapshot: ReadingCardSnapshot = {
      bookId: book.id,
      title: book.title,
      chapter: chapterTitle || book.chapterTitle,
      progress: Math.max(0, Math.min(1, progress))
    };
    try {
      p.putSync(SNAPSHOT_KEY, JSON.stringify(snapshot));
      p.flush().catch((): void => {});
    } catch (e) {
      hilog.warn(0x0001, TAG, 'save snapshot failed');
    }
    const ids = ReadingCard.formIds(ctx);
    const data = formBindingData.createFormBindingData(ReadingCard.toPayload(snapshot));
    for (let i = 0; i < ids.length; i++) {
      formProvider.updateForm(ids[i], data).catch((): void => {});
    }
  }

  static update(ctx: common.Context, formId: string): void {
    const snapshot = ReadingCard.read(ctx);
    const data = formBindingData.createFormBindingData(ReadingCard.toPayload(snapshot));
    formProvider.updateForm(formId, data).catch((e: Error): void => {
      hilog.warn(0x0001, TAG, 'update form failed: %{public}s', e.message);
    });
  }

  static track(ctx: common.Context, formId: string): void {
    if (!formId) return;
    const p = ReadingCard.prefs(ctx);
    if (!p) return;
    const ids = ReadingCard.formIds(ctx);
    if (ids.indexOf(formId) < 0) ids.push(formId);
    p.putSync(FORMS_KEY, JSON.stringify(ids));
    p.flush().catch((): void => {});
  }

  static forget(ctx: common.Context, formId: string): void {
    const ids = ReadingCard.formIds(ctx).filter((id: string): boolean => id !== formId);
    const p = ReadingCard.prefs(ctx);
    if (!p) return;
    p.putSync(FORMS_KEY, JSON.stringify(ids));
    p.flush().catch((): void => {});
  }

  private static formIds(ctx: common.Context): string[] {
    const p = ReadingCard.prefs(ctx);
    if (!p) return [];
    try {
      const raw = p.getSync(FORMS_KEY, '[]') as string;
      const parsed = JSON.parse(raw) as string[];
      return Array.isArray(parsed) ? parsed : [];
    } catch (_e) {
      return [];
    }
  }
}
