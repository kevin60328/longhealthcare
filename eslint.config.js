/* ESLint 設定（2026/12/05 程式碼審查 審查-3）：用法 npm run lint。
 * 範圍：前端 js/（瀏覽器環境）與 scripts/、tests/（Node 環境）。規則用官方建議（recommended），
 * 未使用的函式參數不檢查（事件處理常保留參數方便閱讀）。supabase/functions 是 Deno＋TypeScript，不在這裡檢查。 */
import js from '@eslint/js';
import globals from 'globals';

export default [
  { ignores: ['dist/**', 'coverage/**', 'test-results/**', 'playwright-report/**', 'supabase/**', 'reference/**', 'demo-shots/**', 'node_modules/**', 'tests/e2e/zz-*'] },
  js.configs.recommended,
  /* 中文畫面文字裡的全形空白「　」是刻意的排版，字串、樣板、註解裡不檢查 */
  { rules: { 'no-irregular-whitespace': ['error', { skipStrings: true, skipTemplates: true, skipComments: true, skipRegExps: true }] } },
  { files: ['js/**/*.js'], languageOptions: { ecmaVersion: 2024, sourceType: 'module', globals: globals.browser }, rules: { 'no-unused-vars': ['error', { args: 'none' }] } },
  { files: ['scripts/**/*.{js,mjs}', 'tests/**/*.js', '*.config.js', 'eslint.config.js'], languageOptions: { ecmaVersion: 2024, sourceType: 'module', globals: { ...globals.node, ...globals.browser } }, rules: { 'no-unused-vars': ['error', { args: 'none' }] } },
  /* 這兩個測試把程式放進原型頁面裡執行（page.evaluate），用到的是原型頁面自己的全域變數 */
  { files: ['tests/parity/gen.spec.js', 'tests/visual/compare.spec.js'], rules: { 'no-undef': 'off' } }
];
