/** 极简断言与汇总，避免引入测试框架。 */
declare const require: any;

interface Suite {
  name: string;
  passed: number;
  failed: number;
}

let current: Suite | null = null;

export function suite(name: string, body: () => void): void {
  current = { name: name, passed: 0, failed: 0 };
  body();
  const s = current as Suite;
  const mark = s.failed === 0 ? '✅' : '❌';
  console.log(`${mark} ${s.name}: ${s.passed} passed, ${s.failed} failed`);
  if (s.failed > 0) {
    process.exitCode = 1;
  }
}

export function ok(cond: boolean, label: string): void {
  if (cond) {
    (current as Suite).passed++;
  } else {
    (current as Suite).failed++;
    console.log(`   ✗ ${label}`);
  }
}

export function eq(actual: unknown, expected: unknown, label: string): void {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a === e) {
    (current as Suite).passed++;
  } else {
    (current as Suite).failed++;
    console.log(`   ✗ ${label}\n     expected: ${e}\n     actual:   ${a}`);
  }
}
