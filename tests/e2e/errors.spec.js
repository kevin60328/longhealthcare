/* 全域錯誤提示（2026/12/05 程式碼審查 架構-3）：事件裡沒被接住的非同步錯誤要顯示提示，不能靜默失敗。只讀。 */
import { test, expect } from '@playwright/test';
import { login } from './helpers.js';

test('登入頁：未處理的錯誤會顯示提示', async ({ page }) => {
  await page.goto('/login.html'); await page.locator('main').waitFor();
  await page.evaluate(() => { setTimeout(() => Promise.reject(new Error('測試用錯誤')), 0); });
  await expect(page.locator('.toast')).toContainText('操作沒有完成：測試用錯誤');
});
test('登入後的頁面：網路錯誤顯示白話訊息', async ({ page }) => {
  await login(page, 'staff@example.com');
  await page.evaluate(() => { setTimeout(() => Promise.reject(new TypeError('Failed to fetch')), 0); });
  await expect(page.locator('.toast')).toContainText('無法連線到伺服器');
});
