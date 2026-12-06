import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AnnotationRecord, BookRecord } from '../book/Model';
import { ExportBookInfo, bookNotesToMarkdown } from '../book/NotesExport';

export interface NotesExportResult {
  ok: boolean;
  message: string;
}

/** 把一本书的划线 / 批注导出成标准 Markdown。文件名取书名，保存面板里可改。 */
export class NotesExportService {
  static markdownOf(book: BookRecord, annotations: AnnotationRecord[]): string {
    const info: ExportBookInfo = { id: book.id, title: book.title, author: book.author };
    return bookNotesToMarkdown(info, annotations,
      (chapter: number): string => book.format === 'pdf' ? `第 ${chapter + 1} 页` : `第 ${chapter + 1} 章`);
  }

  static fileNameOf(book: BookRecord): string {
    const safe = (book.title || '未命名')
      .replace(/[\\/:*?"<>|\r\n]/g, ' ')
      .replace(/\s+/g, ' ')
      .trim()
      .substring(0, 40);
    return `${safe || '阅读笔记'}_笔记.md`;
  }

  static async save(ctx: common.UIAbilityContext, book: BookRecord,
    annotations: AnnotationRecord[]): Promise<NotesExportResult> {
    const text = NotesExportService.markdownOf(book, annotations);
    try {
      const saver = new picker.DocumentViewPicker(ctx);
      const options = new picker.DocumentSaveOptions();
      options.newFileNames = [NotesExportService.fileNameOf(book)];
      options.fileSuffixChoices = ['.md'];
      const uris = await saver.save(options);
      if (!uris || uris.length === 0) {
        return { ok: false, message: '已取消' };
      }
      const file = await fs.open(uris[0], fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        await fs.write(file.fd, text);
      } finally {
        fs.closeSync(file.fd);
      }
      return { ok: true, message: `已导出 ${annotations.length} 条笔记` };
    } catch (e) {
      hilog.warn(0x0001, 'PrismNotesExport', 'save failed: %{public}s',
        e instanceof Error ? e.message : JSON.stringify(e));
      return { ok: false, message: '导出失败，请重试' };
    }
  }
}
