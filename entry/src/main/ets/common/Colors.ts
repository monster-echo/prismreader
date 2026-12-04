/**
 * 棱镜阅读器语义色板。
 *
 * 所有 UI 只引用这里的命名色，不再在页面里写 literal hex。渐变、Canvas 绘制和
 * 动态主题需要字符串，不能全部走 ResourceColor，所以集中在这里作为单一色板源。
 * 对比度门禁审计时把本文件视作 token 表，不把色板定义本身算作硬编码。
 */
export class Colors {
  static readonly white: string = '#FFFFFF';
  static readonly black: string = '#000000';

  // 墨色（浅色主题文字）
  static readonly ink: string = '#16181D';
  static readonly inkDeep: string = '#1A1D24';
  static readonly inkSlate: string = '#111827';
  static readonly inkOnNight: string = '#F3F4F6';
  static readonly slate700: string = '#334155';
  static readonly slate600: string = '#475569';
  static readonly slate500: string = '#4B5563';
  static readonly slate450: string = '#525B6B';
  static readonly slate400: string = '#6B7280';
  static readonly slate350: string = '#868E9E';
  static readonly slate300: string = '#9AA2B0';
  static readonly slate200: string = '#C8CDD6';

  // 纸色 / 背景
  static readonly paperWhite: string = '#F9FAFB';
  static readonly paper: string = '#F1F3F6';
  static readonly paperMuted: string = '#EDF0F4';
  static readonly line: string = '#E5E7EB';
  static readonly lineSoft: string = '#E3E7ED';
  static readonly night: string = '#0B0C10';
  static readonly nightPaper: string = '#0D0F14';
  static readonly nightBar: string = '#151822';
  static readonly nightCard: string = '#14161D';
  static readonly nightElevated: string = '#20242E';
  static readonly nightLine: string = '#242938';
  static readonly nightLineSoft: string = '#262A33';

  // 品牌蓝
  static readonly blue: string = '#2563EB';
  static readonly blueStrong: string = '#1D4ED8';
  static readonly blueDeep: string = '#1E3A8A';
  static readonly blueBright: string = '#3B82F6';
  static readonly blueLight: string = '#60A5FA';
  static readonly blueLighter: string = '#93C5FD';
  static readonly blueSoft: string = '#7FA8F8';
  static readonly blueMuted: string = '#5B9BF5';
  static readonly bluePressed: string = '#3B6FD9';
  static readonly bluePale: string = '#F1F5FF';
  static readonly navyDeep: string = '#182442';
  static readonly navy: string = '#25428A';

  // 金色 / 强调
  static readonly goldDeep: string = '#7C4A08';
  static readonly goldDarker: string = '#92400E';
  static readonly gold: string = '#9A6A12';
  static readonly goldText: string = '#B45309';
  static readonly goldLight: string = '#FDE68A';
  static readonly markYellow: string = '#F2C14E';

  // 状态
  static readonly danger: string = '#C81E1E';
  static readonly roseDeep: string = '#9F1239';
  static readonly rose: string = '#BE123C';
  static readonly teal: string = '#0F766E';
  static readonly cyan: string = '#0E7490';
  static readonly rust: string = '#7C2D12';
  static readonly violet: string = '#5B21B6';
  static readonly violetLight: string = '#6D28D9';

  // 阅读纸色
  static readonly parchment: string = '#F4ECD8';
  static readonly parchmentLine: string = '#DFD1B4';
  static readonly parchmentBar: string = '#EFE4CA';
  static readonly parchmentInk: string = '#3B2F22';
  static readonly parchmentSub: string = '#6E5B45';
  static readonly greenPaper: string = '#E3EFE4';
  static readonly greenInk: string = '#1E3324';
  static readonly greenSub: string = '#4A6652';
  static readonly greenBar: string = '#D7E7D9';
  static readonly greenLine: string = '#C2D9C5';

  // 划线色
  static readonly markGreen: string = '#5FBF7A';
  static readonly markBlue: string = '#5B9BF5';
  static readonly markPink: string = '#EE7FA4';

  // 半透明遮罩 / 玻璃
  static readonly scrim40: string = '#66000000';
  static readonly scrim20: string = '#33000000';
  static readonly scrim33: string = '#55000000';
  static readonly glassInk: string = '#E61A1D24';
  static readonly glassNight: string = '#EE151822';
  static readonly glassWhite: string = '#EEFFFFFF';
  static readonly dangerGlass: string = '#CCB3261E';
}
