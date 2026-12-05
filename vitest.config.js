/* Vitest 設定：單元測試（tests/unit）與 RLS 測試（tests/rls）共用。
 * RLS 測試會連本機 Supabase 並改動測試資料，所以不平行執行測試檔，避免互相干擾。 */
import { defineConfig } from 'vitest/config';

/* tests/e2e 是 Playwright 的測試，不由 Vitest 執行 */
export default defineConfig({ test: { include: ['tests/unit/**/*.test.js', 'tests/rls/**/*.test.js'], globalSetup: ['tests/vitest-cleanup.js'], testTimeout: 20000, hookTimeout: 30000, fileParallelism: false,
  /* 覆蓋率（npm run test:coverage，2026/12/05 程式碼審查 QA-3）：只量單元測試對業務規則與共用工具的覆蓋；
   * 報告輸出到 coverage/（不進 git）。model-build.js 主要由 E2E 在瀏覽器裡測到，單元覆蓋率偏低是預期的。 */
  coverage: { provider: 'v8', include: ['js/modules/rules/**', 'js/modules/services/model-build.js', 'js/ui.js'], reporter: ['text-summary', 'html'], reportsDirectory: 'coverage' } } });
