import { Colors } from '../common/Colors';
/** 颜色小工具（纯 TS）：主题色板与划线色都用 '#RRGGBB' / '#AARRGGBB' 字符串，绘制前再转成数值。 */

export function hexToRgb(hex: string): number[] {
  let h = (hex || '').replace('#', '').trim();
  if (h.length === 3) h = h[0] + h[0] + h[1] + h[1] + h[2] + h[2];
  if (h.length === 8) h = h.substring(2);
  if (h.length !== 6) return [0, 0, 0];
  return [parseInt(h.substring(0, 2), 16) || 0, parseInt(h.substring(2, 4), 16) || 0, parseInt(h.substring(4, 6), 16) || 0];
}

export function rgbToHex(r: number, g: number, b: number): string {
  const c = (v: number): string => Math.max(0, Math.min(255, Math.round(v))).toString(16).padStart(2, '0');
  return `#${c(r)}${c(g)}${c(b)}`;
}

/** #AARRGGBB（alpha 0~255）。 */
export function argb(hex: string, alpha: number): number {
  const rgb = hexToRgb(hex);
  return ((Math.round(alpha) & 0xFF) << 24) | ((rgb[0] & 0xFF) << 16) | ((rgb[1] & 0xFF) << 8) | (rgb[2] & 0xFF);
}

export function rgbaHex(hex: string, alpha: number): string {
  const a = Math.max(0, Math.min(255, Math.round(alpha))).toString(16).padStart(2, '0');
  return `#${a}${(hex || '').replace('#', '')}`;
}

/** 相对亮度（WCAG），用来判断纸色深浅 / 文字对比度。 */
export function luminance(hex: string): number {
  const rgb = hexToRgb(hex);
  const f = (v: number): number => {
    const c = v / 255;
    return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
  };
  return 0.2126 * f(rgb[0]) + 0.7152 * f(rgb[1]) + 0.0722 * f(rgb[2]);
}

export function contrastRatio(a: string, b: string): number {
  const la = luminance(a);
  const lb = luminance(b);
  const hi = Math.max(la, lb);
  const lo = Math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

/** 线性插值两个颜色（t=0 → a）。 */
export function mix(a: string, b: string, t: number): string {
  const x = hexToRgb(a);
  const y = hexToRgb(b);
  return rgbToHex(x[0] + (y[0] - x[0]) * t, x[1] + (y[1] - x[1]) * t, x[2] + (y[2] - x[2]) * t);
}

/** 由字符串稳定地挑一个颜色（书封兜底配色）。 */
export function pickPaletteColor(key: string, palette: string[]): string {
  if (palette.length === 0) return Colors.blue;
  let h = 0;
  for (let i = 0; i < key.length; i++) {
    h = (h * 31 + key.charCodeAt(i)) >>> 0;
  }
  return palette[h % palette.length];
}
