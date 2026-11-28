import { SectionContent, TocEntry } from './Blocks';

/**
 * 文字类书籍（EPUB / TXT）的统一来源接口：阅读会话只认这个，不关心具体格式。
 * PDF 走独立的翻页器，不实现它。
 */
export interface BookInfo {
  title: string;
  author: string;
  description: string;
}

export interface SectionRef {
  index: number;
  title: string;
}

export interface TextBookSource {
  info: BookInfo;
  sections: SectionRef[];
  /** 目录（已对应到章节序号） */
  toc: TocEntry[];
  /** 各章权重（字节数 / 字数），用于全书进度 */
  weights: number[];
  /** 读取一章的内容块（已 flatten） */
  loadSection(index: number): Promise<SectionContent>;
  /** 章内锚点：元素 id → 扁平偏移 */
  anchorsOf(index: number): Map<string, number>;
}
