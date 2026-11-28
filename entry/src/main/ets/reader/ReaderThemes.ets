import { common2D } from '@kit.ArkGraphics2D';
import { hexToRgb, rgbaHex } from '../book/ColorUtil';
import { ReaderTheme } from '../common/Types';

/**
 * 阅读页的 4 套护眼主题（features.md P2&P3）。文字 / 背景对比度均 ≥ 10:1。
 * 这是阅读器自己的常量色板，与 App 深浅色（资源限定词）互不影响。
 */
export class ReaderThemes {
  static readonly WHITE: string = 'white';
  static readonly PAPER: string = 'paper';
  static readonly GREEN: string = 'green';
  static readonly DARK: string = 'dark';

  static readonly ALL: ReaderTheme[] = [
    { id: 'white', name: '素白', paper: '#F9FAFB', ink: '#1A1D24', sub: '#525B6B', bar: '#FFFFFF', line: '#E5E7EB', dark: false },
    { id: 'paper', name: '羊皮', paper: '#F4ECD8', ink: '#3B2F22', sub: '#6E5B45', bar: '#EFE4CA', line: '#DFD1B4', dark: false },
    { id: 'green', name: '淡绿', paper: '#E3EFE4', ink: '#1E3324', sub: '#4A6652', bar: '#D7E7D9', line: '#C2D9C5', dark: false },
    { id: 'dark', name: '夜间', paper: '#0D0F14', ink: '#C8CDD6', sub: '#868E9E', bar: '#151822', line: '#242938', dark: true }
  ];


  static byId(id: string): ReaderTheme {
    for (let i = 0; i < ReaderThemes.ALL.length; i++) {
      if (ReaderThemes.ALL[i].id === id) return ReaderThemes.ALL[i];
    }
    return ReaderThemes.ALL[1];
  }

  /** 选中 / 高亮等强调色：浅色纸用棱镜蓝，深色纸用亮一点的蓝。 */
  static accent(theme: ReaderTheme): string {
    return theme.dark ? '#7FA8F8' : '#2563EB';
  }

  /** 划线底色（带透明度，叠加在文字下面）。 */
  static markColor(themeId: string, colorId: string): string {
    return rgbaHex(ReaderThemes.markSwatch(colorId), themeId === ReaderThemes.DARK ? 0x66 : 0x78);
  }

  /** 划线四色的基色（UI 上的色点、绘制时的底色都取这里）。 */
  static markSwatch(colorId: string): string {
    if (colorId === 'green') return '#5FBF7A';
    if (colorId === 'blue') return '#5B9BF5';
    if (colorId === 'pink') return '#EE7FA4';
    return '#F2C14E';
  }

  /** 划线四色，固定顺序。 */
  static readonly MARK_IDS: string[] = ['yellow', 'green', 'blue', 'pink'];

  static toColor(hex: string, alpha: number = 255): common2D.Color {
    const rgb = hexToRgb(hex);
    const c: common2D.Color = { alpha: alpha, red: rgb[0], green: rgb[1], blue: rgb[2] };
    return c;
  }
}
