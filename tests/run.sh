#!/bin/bash
# 纯逻辑模块的宿主机单测：用 DevEco 自带的 TypeScript 编译到 .test-out，再用 node 跑 tests/*.test.ts。
# 不依赖模拟器 / 真机，几秒钟出结果。用法：tests/run.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NODE="${NODE:-/Applications/DevEco-Studio.app/Contents/tools/node/bin/node}"
TSC="/Applications/DevEco-Studio.app/Contents/tools/ohpm/node_modules/typescript/lib/tsc.js"
[ -x "$NODE" ] || NODE="$(command -v node)"
cd "$ROOT"
rm -rf .test-out
"$NODE" "$TSC" -p tests/tsconfig.json
echo "== compiled =="
STATUS=0
for t in tests/*.test.ts; do
  name="$(basename "$t" .test.ts)"
  echo "--- $name ---"
  if ! "$NODE" ".test-out/tests/$name.test.js"; then STATUS=1; fi
done
rm -rf .test-out
if [ $STATUS -eq 0 ]; then echo "✅ all host tests passed"; else echo "❌ some host tests failed"; fi
exit $STATUS
