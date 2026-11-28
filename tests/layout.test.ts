import { suite, ok, eq } from './harness';
import { Layout } from '../entry/src/main/ets/common/Layout';

suite('breakpoints', () => {
  eq(Layout.breakpointFor(360), 'sm', 'phone sm');
  eq(Layout.breakpointFor(600), 'md', '600 md');
  eq(Layout.breakpointFor(840), 'lg', '840 lg');
  eq(Layout.breakpointFor(1440), 'xl', '1440 xl');
  // 首次布局从 sm 直接到 1440：必须一次跨到 xl，不能停在 sm
  eq(Layout.resolveBreakpoint(1440, 'sm'), 'xl', 'initial jump sm -> xl');
  eq(Layout.resolveBreakpoint(600, 'sm'), 'sm', '600 boundary keeps sm (hysteresis)');
  // 边界附近保留当前值，避免折叠 / 拖拽抖动
  eq(Layout.resolveBreakpoint(590, 'md'), 'md', 'hysteresis keeps md at 590');
  eq(Layout.resolveBreakpoint(580, 'md'), 'sm', 'drops to sm at 580');
  eq(Layout.resolveBreakpoint(860, 'md'), 'lg', 'promotes to lg at 860');
  eq(Layout.resolveBreakpoint(830, 'lg'), 'lg', 'hysteresis keeps lg at 830');
});

suite('layout metrics', () => {
  eq(Layout.shelfColumns(328, 'sm'), 3, 'phone 3 columns');
  ok(Layout.shelfColumns(1000, 'md') >= 4, 'tablet at least 4 columns');
  ok(Layout.shelfColumns(1200, 'xl') >= 5, 'desktop at least 5 columns');
  eq(Layout.gutter('sm'), 16, 'phone gutter');
  eq(Layout.readingMax('xl'), 760, 'reading width cap');
  ok(Layout.contentMax('xl') > Layout.readingMax('xl'), 'content wider than reading text');
});
