/* E2E 測試結果摘要（2026/12/05 程式碼審查 QA-4）：讀 test-results/report.json（playwright.config.js 的 json 報告），
 * 分開列出：通過、失敗、重跑才通過（flaky）、略過的數量，並列出失敗與 flaky 的測試名稱，回報時照這個分開寫。
 * 用法：npm run test:e2e 之後執行 npm run test:summary */
import { readFileSync, existsSync } from 'node:fs';
const f = 'test-results/report.json';
if (!existsSync(f)){ console.log('找不到 ' + f + '，請先執行 npm run test:e2e'); process.exit(1); }
const r = JSON.parse(readFileSync(f, 'utf8'));
const out = { expected: [], unexpected: [], flaky: [], skipped: [] };
const walk = (suite, path) => {
  for (const s of suite.suites || []) walk(s, path.concat(s.title).filter(Boolean));
  for (const sp of suite.specs || []) for (const t of sp.tests || []) (out[t.status] || (out[t.status] = [])).push(`[${t.projectName}] ${path.concat(sp.title).join(' › ')}`);
};
for (const s of r.suites || []) walk(s, [s.title]);
console.log(`通過 ${out.expected.length}　失敗 ${out.unexpected.length}　重跑才通過（flaky）${out.flaky.length}　略過 ${out.skipped.length}`);
for (const [k, label] of [['unexpected', '失敗'], ['flaky', '重跑才通過（要追查原因）']]) if (out[k].length){ console.log('\n' + label + '：'); out[k].forEach(x => console.log('  ' + x)); }
