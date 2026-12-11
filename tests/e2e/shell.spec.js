/* 階段 0、2：8 頁都能開啟、共用頁首頁尾與字級設定；未登入打開受保護頁面會被導回登入頁 */
import { test, expect } from '@playwright/test';

const PROTECTED = ['dashboard', 'application', 'cases', 'documents', 'assessment', 'care-summary', 'settings'];

test('login.html 能開啟，有機構名稱、兩個入口；頁尾只在有設定環境說明時顯示', async ({ page }) => {
  const errors = [];
  page.on('pageerror', e => errors.push(e.message));
  await page.goto('/login.html');
  await expect(page.locator('#top .brand')).toHaveText('康和長照中心');
  await expect(page.getByRole('link', { name: /一般申請人/ })).toBeVisible();
  await expect(page.getByRole('link', { name: /機構工作人員/ })).toBeVisible();
  /* 2026/12/12 使用者決定頁尾不顯示環境說明（VITE_ENV_NOTE 留空）：沒有文字時整個頁尾隱藏 */
  const note = await page.locator('#siteFoot').textContent();
  if (note) await expect(page.locator('#siteFoot')).toBeVisible(); else await expect(page.locator('#siteFoot')).toBeHidden();
  expect(errors).toEqual([]);
});

for (const p of PROTECTED){
  test(`未登入打開 ${p}.html 會導回登入頁並記住原本網址`, async ({ page }) => {
    await page.goto(`/${p}.html?view=x`);
    await expect(page).toHaveURL(new RegExp(`login\\.html\\?next=${p}\\.html%3Fview%3Dx$`));
    await expect(page.getByText('請選擇登入入口')).toBeVisible();
  });
}

test('字級設定記在 localStorage，換頁後保留', async ({ page }) => {
  await page.goto('/login.html');
  await page.getByRole('button', { name: /字級設定/ }).click();
  await page.getByRole('menuitemradio', { name: /特大/ }).click();
  await expect(page.locator('html')).toHaveClass(/fs-xl/);
  await expect(page.locator('.toast')).toHaveText('字級：特大');
  await page.goto('/login.html?view=login&portal=staff');
  await expect(page.locator('html')).toHaveClass(/fs-xl/);
});

test('index.html 轉到 login.html', async ({ page }) => {
  await page.goto('/');
  await expect(page).toHaveURL(/login\.html$/);
});

/* 2026/12/09 使用者決定：機構名稱只留在左側選單。寬螢幕（1200 以上，有左側選單）頁首顯示目前位置；
 * 窄螢幕沒有左側選單，頁首照舊顯示機構名稱；申請人沒有左側選單，頁首一律顯示機構名稱 */
test('頁首：寬螢幕顯示目前位置、機構名稱只在左側選單；窄螢幕與申請人照舊顯示機構名稱', async ({ page }) => {
  const { login } = await import('./helpers.js');
  await page.setViewportSize({ width: 1366, height: 800 });
  await login(page, 'nurse@example.com');
  await page.goto('/assessment.html?view=residents'); await page.locator('main h1').waitFor();
  await expect(page.locator('#top .brand')).toHaveText('負責住民', { useInnerText: true });
  await expect(page.locator('#top .brand-org')).toBeHidden();
  /* 同一頁重畫出新標題（例如送出後換成結果畫面）：目前位置跟著換 */
  await page.locator('main h1').evaluate(h => { h.textContent = '換了標題'; });
  await expect(page.locator('#top .brand')).toHaveText('負責住民／換了標題', { useInnerText: true });
  expect(await page.locator('nav.subnav').evaluate(n => getComputedStyle(n, '::before').content)).toBe('"康和長照中心"');
  await page.setViewportSize({ width: 1199, height: 800 });
  await expect(page.locator('#top .brand')).toHaveText('康和長照中心', { useInnerText: true });
  await expect(page.locator('#top .brand-here')).toBeHidden();
  expect(await page.locator('nav.subnav').evaluate(n => getComputedStyle(n, '::before').content)).toBe('none');
  await page.setViewportSize({ width: 1366, height: 800 });
  await page.goto('/login.html?view=password'); await page.locator('main h1').waitFor();
  await expect(page.locator('#top .brand')).toHaveText('修改密碼', { useInnerText: true });
  await page.getByRole('button', { name: '登出' }).click(); await page.waitForURL(/login\.html/);
  await login(page, 'family3@example.com');
  await expect(page.locator('#top .brand')).toHaveText('康和長照中心', { useInnerText: true });
});
