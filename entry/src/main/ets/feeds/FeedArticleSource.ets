/**
 * 一篇订阅文章 → 阅读器认识的 TextBookSource。
 * 只有一章：排版 / 翻页 / 划线 / 主题全部复用现有阅读器，不需要为文章再写一套。
 */
import { BookInfo, SectionRef, TextBookSource } from '../book/BookSource';
import { Block, SectionContent, TocEntry, flattenBlocks } from '../book/Blocks';

export class FeedArticleSource implements TextBookSource {
  info: BookInfo;
  sections: SectionRef[];
  toc: TocEntry[] = [];
  weights: number[] = [1];
  private blocks: Block[];
  private mediaDir: string;

  constructor(title: string, author: string, description: string, blocks: Block[], mediaDir: string) {
    this.info = {
      title: title,
      author: author,
      description: description,
      subjects: ['订阅']
    };
    this.sections = [{ index: 0, title: title }];
    this.blocks = blocks;
    this.mediaDir = mediaDir;
  }

  async loadSection(index: number): Promise<SectionContent> {
    // 复制一份：排版会把 start 写进块里，重复打开时不能越写越偏
    const copy = JSON.parse(JSON.stringify(this.blocks)) as Block[];
    const text = flattenBlocks(copy);
    return { index: index, title: this.info.title, blocks: copy, textLength: text.length };
  }

  anchorsOf(_index: number): Map<string, number> {
    return new Map<string, number>();
  }

  /** 远程图片已经下载到 mediaDir，这里给出解码用的绝对路径。 */
  imagePath(src: string): string {
    return `${this.mediaDir}/${src}`;
  }
}
