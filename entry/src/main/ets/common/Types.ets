import { CustomFont, PageMode, PdfDirection, ShelfSort, TextAlignMode, ThemeMode } from '../book/Model';
import { VariantMode } from '../book/Variant';

/**
 * 领域模型（BookRecord / AnnotationRecord / 各种字面量联合类型）统一放在 book/Model.ts，
 * 那是纯 TypeScript，备份 / 导出 / 单测共用。这里只放带装饰器的设置类和页面参数。
 */

/** 阅读主题色板（阅读页常量，不走资源限定词）。 */
export interface ReaderTheme {
  id: string;
  name: string;
  paper: string;
  ink: string;
  sub: string;
  bar: string;
  line: string;
  /** 纸色是否为深色（决定系统栏字色） */
  dark: boolean;
}

/** 载入阅读器的启动参数；chapter / start 用于从笔记或搜索结果精确跳转。 */
export interface ReaderLaunchParams {
  bookId: string;
  chapter: number;
  start: number;
  /** 订阅文章：有值时忽略 bookId，走 FeedStore 的正文 */
  articleId?: string;
}

export interface LegalDocParams {
  docType: 'privacy' | 'agreement';
}

/** 诊断页里每条自检的结果。 */
export interface DiagItem {
  name: string;
  ok: boolean;
  detail: string;
  ms: number;
}

/** 反序列化用的宽松结构：全部可选，缺字段走默认值。 */
interface RawPrefs {
  themeMode?: ThemeMode;
  fontSizeVp?: number;
  lineHeight?: number;
  paragraphSpacingVp?: number;
  marginHVp?: number;
  marginVVp?: number;
  fontFamily?: string;
  align?: TextAlignMode;
  variant?: VariantMode;
  pageMode?: PageMode;
  readerTheme?: string;
  followSystemTheme?: boolean;
  indent?: boolean;
  twoPage?: boolean;
  shelfGrid?: boolean;
  shelfSort?: ShelfSort;
  pdfDirection?: PdfDirection;
  pdfNight?: boolean;
  pdfCrop?: boolean;
  pdfFitWidth?: boolean;
  volumeKeys?: boolean;
  ttsPerson?: number;
  ttsRate?: number;
  ttsPitch?: number;
  customFonts?: CustomFont[];
}

/**
 * 应用设置：@ObservedV2 + @Trace，逐字段观察、逐字段修改。
 * 这样新增字段只改这一处，不会出现「漏写一个字段就被存成默认值」的问题。
 */
@ObservedV2
export class ReaderSettings {
  @Trace themeMode: ThemeMode = 'system';

  // —— 阅读排版（EPUB / TXT）——
  @Trace fontSizeVp: number = 18;
  @Trace lineHeight: number = 1.7;
  @Trace paragraphSpacingVp: number = 8;
  @Trace marginHVp: number = 20;
  @Trace marginVVp: number = 14;
  /** 排版引擎里的字体族名；空串 = 系统默认 */
  @Trace fontFamily: string = '';
  @Trace align: TextAlignMode = 'justify';
  /** 繁简转换：原文 / 繁转简 / 简转繁（只影响显示，不改文件与笔记） */
  @Trace variant: VariantMode = 'off';
  @Trace pageMode: PageMode = 'cover';
  /** white / paper / green / dark */
  @Trace readerTheme: string = 'paper';
  /** 阅读主题跟随系统深浅色：系统深色时自动用夜间主题 */
  @Trace followSystemTheme: boolean = true;
  /** 段首缩进两字 */
  @Trace indent: boolean = true;
  /** 平板 / 鸿蒙电脑横屏双页对开（免费） */
  @Trace twoPage: boolean = true;

  // —— 书架 ——
  @Trace shelfGrid: boolean = true;
  @Trace shelfSort: ShelfSort = 'recent';

  // —— PDF ——
  @Trace pdfDirection: PdfDirection = 'vertical';
  @Trace pdfNight: boolean = false;
  @Trace pdfCrop: boolean = false;
  /** PDF 默认适应宽度（竖屏读文字版 PDF 更舒服）；关闭则整页适应 */
  @Trace pdfFitWidth: boolean = true;

  /** 音量键翻页（平板 / 2in1 与手机均可用；关闭后音量键只调系统音量） */
  @Trace volumeKeys: boolean = true;

  /** 系统朗读音色（CoreSpeechKit person） */
  @Trace ttsPerson: number = 13;
  /** 语速 0.6~1.6；音调 0.7~1.3 */
  @Trace ttsRate: number = 1;
  @Trace ttsPitch: number = 1;

  // —— Pro：自定义字体 ——
  @Trace customFonts: CustomFont[] = [];

  static clampFontSize(v: number): number {
    return Math.min(32, Math.max(14, Math.round(v)));
  }

  static clampLineHeight(v: number): number {
    return Math.min(2.2, Math.max(1.3, Math.round(v * 100) / 100));
  }

  /**
   * 显式列字段，不能写 JSON.stringify(this)：
   * @Trace 字段是访问器，不是自有可枚举属性，直接 stringify 会得到 {}，
   * 结果就是「主题 / 音量键」每次启动都被重置。
   */
  toJson(): string {
    const raw: RawPrefs = {
      themeMode: this.themeMode,
      fontSizeVp: this.fontSizeVp,
      lineHeight: this.lineHeight,
      paragraphSpacingVp: this.paragraphSpacingVp,
      marginHVp: this.marginHVp,
      marginVVp: this.marginVVp,
      fontFamily: this.fontFamily,
      align: this.align,
      variant: this.variant,
      pageMode: this.pageMode,
      readerTheme: this.readerTheme,
      followSystemTheme: this.followSystemTheme,
      indent: this.indent,
      twoPage: this.twoPage,
      shelfGrid: this.shelfGrid,
      shelfSort: this.shelfSort,
      pdfDirection: this.pdfDirection,
      pdfNight: this.pdfNight,
      pdfCrop: this.pdfCrop,
      pdfFitWidth: this.pdfFitWidth,
      volumeKeys: this.volumeKeys,
      ttsPerson: this.ttsPerson,
      ttsRate: this.ttsRate,
      ttsPitch: this.ttsPitch,
      customFonts: this.customFonts
    };
    return JSON.stringify(raw);
  }

  static fromJson(raw: string): ReaderSettings {
    const s = new ReaderSettings();
    if (!raw) return s;
    let o: RawPrefs | null = null;
    try {
      o = JSON.parse(raw) as RawPrefs;
    } catch (_e) {
      return s;
    }
    if (!o) return s;
    if (o.themeMode === 'light' || o.themeMode === 'dark' || o.themeMode === 'system') s.themeMode = o.themeMode;
    if (typeof o.fontSizeVp === 'number') s.fontSizeVp = ReaderSettings.clampFontSize(o.fontSizeVp);
    if (typeof o.lineHeight === 'number') s.lineHeight = ReaderSettings.clampLineHeight(o.lineHeight);
    if (typeof o.paragraphSpacingVp === 'number') {
      s.paragraphSpacingVp = Math.min(24, Math.max(0, o.paragraphSpacingVp));
    }
    if (typeof o.marginHVp === 'number') s.marginHVp = Math.min(48, Math.max(8, o.marginHVp));
    if (typeof o.marginVVp === 'number') s.marginVVp = Math.min(48, Math.max(4, o.marginVVp));
    if (typeof o.fontFamily === 'string') s.fontFamily = o.fontFamily;
    if (o.align === 'justify' || o.align === 'left') s.align = o.align;
    if (o.variant === 't2s' || o.variant === 's2t' || o.variant === 'off') s.variant = o.variant;
    if (o.pageMode === 'cover' || o.pageMode === 'slide' || o.pageMode === 'curl' || o.pageMode === 'scroll') {
      s.pageMode = o.pageMode;
    }
    if (typeof o.readerTheme === 'string') s.readerTheme = o.readerTheme;
    s.followSystemTheme = o.followSystemTheme !== false;
    s.indent = o.indent !== false;
    s.twoPage = o.twoPage !== false;
    s.shelfGrid = o.shelfGrid !== false;
    if (o.shelfSort === 'recent' || o.shelfSort === 'added' || o.shelfSort === 'title') s.shelfSort = o.shelfSort;
    if (o.pdfDirection === 'vertical' || o.pdfDirection === 'horizontal') s.pdfDirection = o.pdfDirection;
    s.pdfNight = o.pdfNight === true;
    s.pdfCrop = o.pdfCrop === true;
    s.pdfFitWidth = o.pdfFitWidth !== false;
    s.volumeKeys = o.volumeKeys !== false;
    if (typeof o.ttsPerson === 'number' && isFinite(o.ttsPerson)) s.ttsPerson = Math.round(o.ttsPerson);
    if (typeof o.ttsRate === 'number' && isFinite(o.ttsRate)) s.ttsRate = Math.min(1.6, Math.max(0.6, Math.round(o.ttsRate * 10) / 10));
    if (typeof o.ttsPitch === 'number' && isFinite(o.ttsPitch)) s.ttsPitch = Math.min(1.3, Math.max(0.7, Math.round(o.ttsPitch * 20) / 20));
    if (o.customFonts && Array.isArray(o.customFonts)) s.customFonts = o.customFonts;
    return s;
  }
}
