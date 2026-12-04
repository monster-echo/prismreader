import { pdfService } from '@kit.PDFKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'PrismPdf';

export interface PdfOutlineItem {
  title: string;
  page: number;
  level: number;
}

/** 内容包围盒（PDF 点，原点在页面左上角），「智能切白边」的结果。 */
export interface PdfCrop {
  x: number;
  y: number;
  w: number;
  h: number;
}

export interface PdfHitRect {
  left: number;
  top: number;
  right: number;
  bottom: number;
}

export interface PdfHit {
  page: number;
  context: string;
  /** 页面坐标系（点，原点左上） */
  rects: PdfHitRect[];
}

export interface PdfOpenResult {
  book: PdfBook | null;
  needPassword: boolean;
  error: string;
}

/**
 * PDF 书籍：PDF Kit（pdfService）负责渲染、大纲、取字与全文搜索。
 * 渲染是同步的，单页 5~25ms，所以在主线程按需渲染当前页，邻页在空闲时预渲染。
 * readPixelsToBuffer 很慢（2MB ≈ 150ms），只在 240px 宽的缩略图上做切白边分析。
 */
export class PdfBook {
  pageCount: number = 0;
  /** 源文件字节数：超大扫描件要降低渲染分辨率（见 PdfContent） */
  sizeBytes: number = 0;
  widths: number[] = [];
  heights: number[] = [];
  rotations: number[] = [];
  outline: PdfOutlineItem[] = [];
  title: string = '';
  author: string = '';
  /** subject + keywords，内容分类 */
  subjects: string[] = [];
  filePath: string = '';
  filePassword: string = '';
  private doc: pdfService.PdfDocument | null = null;
  private path: string = '';
  private crops: Map<number, PdfCrop | null> = new Map();

  static open(path: string, password: string): PdfOpenResult {
    const result: PdfOpenResult = { book: null, needPassword: false, error: '' };
    try {
      const doc = new pdfService.PdfDocument();
      const parsed = password ? doc.loadDocument(path, password) : doc.loadDocument(path);
      if (parsed !== pdfService.ParseResult.PARSE_SUCCESS) {
        result.needPassword = parsed === pdfService.ParseResult.PARSE_ERROR_PASSWORD;
        result.error = `PDF 解析失败（${parsed}）`;
        try {
          doc.releaseDocument();
        } catch (_e) {
          // ignore
        }
        return result;
      }
      const book = new PdfBook(doc, path);
      book.filePath = path;
      book.filePassword = password;
      try {
        book.sizeBytes = fs.statSync(path).size;
      } catch (_e) {
        book.sizeBytes = 0;
      }
      result.book = book;
      return result;
    } catch (e) {
      result.error = e instanceof Error ? e.message : JSON.stringify(e);
      hilog.warn(0x0001, TAG, 'open failed: %{public}s', result.error);
      return result;
    }
  }

  private constructor(doc: pdfService.PdfDocument, path: string) {
    this.doc = doc;
    this.path = path;
    this.pageCount = doc.getPageCount();
    for (let i = 0; i < this.pageCount; i++) {
      try {
        const page = doc.getPage(i);
        this.widths.push(page.getWidth());
        this.heights.push(page.getHeight());
        this.rotations.push(page.getRotation());
      } catch (_e) {
        this.widths.push(595);
        this.heights.push(842);
        this.rotations.push(0);
      }
    }
    try {
      const md = doc.getMetadata();
      this.title = md.title || '';
      this.author = md.author || '';
      const raw: string[] = [];
      if (md.subject) raw.push(md.subject);
      if (md.keywords) raw.push(md.keywords);
      this.subjects = raw;
    } catch (_e) {
      this.title = '';
      this.author = '';
      this.subjects = [];
    }
    try {
      const walk = (list: pdfService.Bookmark[], level: number): void => {
        for (let i = 0; i < list.length; i++) {
          const b = list[i];
          let page = -1;
          try {
            page = b.getDestInfo().pageIndex;
          } catch (_e) {
            page = -1;
          }
          let title = '';
          try {
            title = b.getBookmarkInfo().title;
          } catch (_e) {
            title = '';
          }
          this.outline.push({ title: title, page: page, level: level });
          try {
            walk(b.getChildren(), level + 1);
          } catch (_e) {
            // ignore
          }
        }
      };
      walk(doc.getRootBookmarks(), 0);
    } catch (e) {
      hilog.warn(0x0001, TAG, 'outline failed: %{public}s', JSON.stringify(e));
    }
    // 按文件名截断过长的目录（个别 PDF 的书签是整段正文）
    if (this.outline.length > 2000) {
      this.outline = this.outline.slice(0, 2000);
    }
  }

  release(): void {
    if (this.doc) {
      try {
        this.doc.releaseDocument();
      } catch (_e) {
        // ignore
      }
      this.doc = null;
    }
  }

  /**
   * 渲染一页（或页面上的一个区域）到指定像素尺寸。
   * outW / outH 是输出位图的像素尺寸；crop 为空表示整页。
   * 注意：PDFKit 的 PdfMatrix.width/height 表示缩放后的整页目标尺寸，
   * 必须与 bitmapWidth/bitmapHeight 对齐，否则只会裁切出左上角局部。
   */
  render(index: number, outW: number, outH: number, crop: PdfCrop | null): image.PixelMap | null {
    if (!this.doc || index < 0 || index >= this.pageCount) return null;
    try {
      const page = this.doc.getPage(index);
      const w = Math.max(1, Math.round(outW));
      const h = Math.max(1, Math.round(outH));
      if (!crop) {
        const matrix: pdfService.PdfMatrix = { x: 0, y: 0, width: w, height: h, rotate: 0 };
        return page.getAreaPixelMap(matrix, w, h, false, false);
      }
      const pw = Math.max(1, this.widths[index]);
      const ph = Math.max(1, this.heights[index]);
      const sx = w / Math.max(1, crop.w);
      const sy = h / Math.max(1, crop.h);
      const matrix: pdfService.PdfMatrix = {
        x: Math.round(crop.x * sx),
        y: Math.round(crop.y * sy),
        width: Math.max(w, Math.round(pw * sx)),
        height: Math.max(h, Math.round(ph * sy)),
        rotate: 0
      };
      return page.getAreaPixelMap(matrix, w, h, false, false);
    } catch (e) {
      hilog.warn(0x0001, TAG, 'render %{public}d failed: %{public}s', index, JSON.stringify(e));
      return null;
    }
  }

  /** 某一页的显示区域（点）：开了切白边就用内容包围盒。 */
  cropOf(index: number): PdfCrop | null {
    const hit = this.crops.get(index);
    return hit === undefined ? null : hit;
  }

  hasCropInfo(index: number): boolean {
    return this.crops.has(index);
  }

  /** 分析缩略图像素，找出内容所在区域；整页都是内容 / 空白页时返回 null。 */
  async computeCrop(index: number): Promise<PdfCrop | null> {
    if (!this.doc || index < 0 || index >= this.pageCount) return null;
    if (this.crops.has(index)) {
      return this.cropOf(index);
    }
    let pm: image.PixelMap | null = null;
    try {
      const pw = this.widths[index];
      const ph = this.heights[index];
      const tw = 240;
      const th = Math.max(1, Math.round(tw * ph / pw));
      pm = this.render(index, tw, th, null);
      if (!pm) {
        this.crops.set(index, null);
        return null;
      }
      const info = pm.getImageInfoSync();
      const w = info.size.width;
      const h = info.size.height;
      const buf = new ArrayBuffer(info.stride * h);
      await pm.readPixelsToBuffer(buf);
      const u8 = new Uint8Array(buf);
      // 页眉 / 页脚区域不参与：上下各让出 3.5%
      const top = Math.round(h * 0.035);
      const bottom = h - Math.round(h * 0.035);
      const rowDark: number[] = [];
      const colDark: number[] = [];
      for (let y = 0; y < h; y++) rowDark.push(0);
      for (let x = 0; x < w; x++) colDark.push(0);
      for (let y = top; y < bottom; y++) {
        const row = y * info.stride;
        for (let x = 0; x < w; x++) {
          const i = row + x * 4;
          // 非纯白像素（取三个通道的最小值）
          if (u8[i] < 225 || u8[i + 1] < 225 || u8[i + 2] < 225) {
            rowDark[y]++;
            colDark[x]++;
          }
        }
      }
      // 每行 / 每列至少 2 个像素才算内容，过滤孤立噪点
      let minY = -1;
      let maxY = -1;
      for (let y = 0; y < h; y++) {
        if (rowDark[y] >= 2) {
          if (minY < 0) minY = y;
          maxY = y;
        }
      }
      let minX = -1;
      let maxX = -1;
      for (let x = 0; x < w; x++) {
        if (colDark[x] >= 2) {
          if (minX < 0) minX = x;
          maxX = x;
        }
      }
      if (minX < 0 || minY < 0) {
        this.crops.set(index, null);
        return null;
      }
      const sx = pw / w;
      const sy = ph / h;
      const marginX = Math.max(5, pw * 0.012);
      const marginY = Math.max(5, ph * 0.012);
      let x = Math.max(0, minX * sx - marginX);
      let y = Math.max(0, minY * sy - marginY);
      let right = Math.min(pw, (maxX + 1) * sx + marginX);
      let bottomPt = Math.min(ph, (maxY + 1) * sy + marginY);
      // 已经几乎占满整页：不值得裁
      if ((right - x) / pw > 0.96 && (bottomPt - y) / ph > 0.9) {
        this.crops.set(index, null);
        return null;
      }
      // 裁完太小（水印 / 页码之类）：不裁
      if ((right - x) / pw < 0.3 || (bottomPt - y) / ph < 0.15) {
        this.crops.set(index, null);
        return null;
      }
      const crop: PdfCrop = { x: x, y: y, w: right - x, h: bottomPt - y };
      this.crops.set(index, crop);
      return crop;
    } catch (e) {
      hilog.warn(0x0001, TAG, 'crop %{public}d failed: %{public}s', index, JSON.stringify(e));
      return null;
    } finally {
      if (pm) {
        try {
          pm.release();
        } catch (_e) {
          // ignore
        }
      }
    }
  }

  /** 全文搜索（PDF Kit 内部逐页回调，这里汇总成列表）。 */
  async search(query: string): Promise<PdfHit[]> {
    const hits: PdfHit[] = [];
    if (!this.doc || !query) return hits;
    const opts: pdfService.SearchOptions = { isMatchCase: false, contextStringLength: 24 };
    try {
      await this.doc.searchKey(query, (results: pdfService.SearchResultData[]): boolean => {
        for (let i = 0; i < results.length; i++) {
          const r = results[i];
          const pageH = this.heights[r.pageIndex] || 0;
          const rects: PdfHitRect[] = [];
          for (let k = 0; k < r.rects.length; k++) {
            const q = r.rects[k];
            // PDF Kit 返回的是 PDF 坐标（原点左下、y 向上）：换算成左上原点
            rects.push({ left: q.left, top: pageH - q.top, right: q.right, bottom: pageH - q.bottom });
          }
          hits.push({ page: r.pageIndex, context: r.contextString, rects: rects });
        }
        return false;
      }, opts);
    } catch (e) {
      hilog.warn(0x0001, TAG, 'search failed: %{public}s', JSON.stringify(e));
    }
    return hits;
  }

  /** 某一页的可提取文字（扫描件可能为空），朗读用。 */
  pageText(index: number): string {
    if (!this.doc || index < 0 || index >= this.pageCount) return '';
    try {
      const content = this.doc.getPage(index).getTextContent();
      return content ? content.replace(/\s+/g, ' ').trim() : '';
    } catch (_e) {
      return '';
    }
  }
}
