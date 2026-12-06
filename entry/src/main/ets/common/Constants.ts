export type BreakpointType = 'sm' | 'md' | 'lg' | 'xl';

export class AppConstants {
  static readonly BUNDLE_NAME: string = 'tech.zhongbei.prismreader';
  static readonly DB_NAME: string = 'prism_reader.db';
  static readonly PREFS_NAME: string = 'prism_reader_prefs';
  static readonly APP_LABEL: string = '棱镜阅读器';
  static readonly APP_LABEL_EN: string = 'Prism Reader';

  /** 随包内置的唯一一本示例书：原创《棱镜阅读器使用指南》，不预置任何有版权争议的内容。 */
  static readonly GUIDE_BOOK_RAWFILE: string = 'books/prism_reader_guide.epub';
  static readonly GUIDE_BOOK_ID: string = 'guide_prism_reader';

  static readonly BOOK_EXTENSIONS: string[] = ['.epub', '.txt', '.pdf', '.md', '.markdown', '.cbz', '.mobi'];
  /** 文件夹索引时可识别的扩展名（含日志里常见的大写后缀，比较时统一转小写）。 */
  static readonly PICKER_SUFFIX_FILTER: string =
    '电子书|.epub,.txt,.pdf,.md,.markdown,.cbz,.mobi,application/epub+zip,application/pdf';

  /** 单次文件选择器最多可选的本数。 */
  static readonly MAX_PICK_COUNT: number = 200;
  /** 文件夹扫描的最大深度与文件数，防止选到「我的手机」根目录后卡死。 */
  static readonly FOLDER_MAX_DEPTH: number = 8;
  static readonly FOLDER_MAX_FILES: number = 5000;

  // IAP 商品 ID：上架前必须与 AppGallery Connect 里配置的非消耗型商品一致
  static readonly IAP_PRO: string = 'prismreader_pro_lifetime';
  static readonly PRO_PRICE_TEXT: string = '¥28';

  /** 合规联系邮箱（AGC / 隐私政策 / 用户协议统一使用）。 */
  static readonly SUPPORT_EMAIL: string = 'hello@zhongbei.tech';
  static readonly POLICY_UPDATED_DATE: string = '2026年11月30日';
  static readonly STORE_DETAIL_URL: string =
    'store://appgallery.huawei.com/app/detail?id=tech.zhongbei.prismreader';
}
