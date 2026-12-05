/* 內容安全政策（CSP）實測（2026/12/05 程式碼審查 資安-2）。
 * 正式網站的 CSP 寫在 netlify.toml；本機開發伺服器不會送這個標頭，所以這裡讀 netlify.toml 的 CSP，
 * 在每個頁面回應加上去，再用各角色打開主要頁面（含文件原始檔預覽、分頁），確認瀏覽器沒有擋下任何東西。
 * 只讀：不點會寫入資料的按鈕。種子案件沒有實際檔案，原始檔（圖片、PDF）預覽在 writes/csp-files.spec.js 用暫時案件測。 */
import { test, expect } from '@playwright/test';
import { withCsp } from './csp-lib.js';
import { login, service } from './helpers.js';

const docId = async (no, key) => {
  const c = (await service().from('cases').select('id').eq('no', no).single()).data.id;
  return (await service().from('documents').select('id').eq('case_id', c).eq('key', key).single()).data.id;
};
const visit = async (page, url) => { await page.goto(url); await page.locator('main h1, main h2').first().waitFor({ timeout: 30000 }); await page.waitForLoadState('networkidle').catch(() => {}); };

test.describe('CSP：各角色主要頁面沒有被擋下的資源', () => {
  test('登入頁、申請人', async ({ page }) => {
    const got = await withCsp(page);
    await visit(page, '/login.html');
    await login(page, 'family3@example.com');
    await visit(page, '/dashboard.html');
    const ta = (await service().from('cases').select('id').eq('no', 'T-A').single()).data.id;
    await visit(page, `/application.html?case=${ta}`);
    await visit(page, '/application.html?view=apply');
    expect(await got()).toEqual([]);
  });
  test('行政：案件詳情三個分頁、文件檢視頁', async ({ page }) => {
    const got = await withCsp(page);
    await login(page, 'staff@example.com');
    const ta = (await service().from('cases').select('id').eq('no', 'T-A').single()).data.id;
    for (const t of ['basic', 'docs', 'history']) await visit(page, `/cases.html?case=${ta}#tab=${t}`);
    await visit(page, `/documents.html?view=doc&item=${await docId('T-A', 'idcopy')}`);
    expect(await got()).toEqual([]);
  });
  test('護理：住民資料、文件核對頁', async ({ page }) => {
    const got = await withCsp(page);
    await login(page, 'nurse@example.com');
    const ta = (await service().from('cases').select('id').eq('no', 'T-A').single()).data.id;
    await visit(page, `/assessment.html?case=${ta}`);
    await visit(page, `/assessment.html?view=review&item=${await docId('T-A', 'summary')}&from=home`);
    expect(await got()).toEqual([]);
  });
  test('照服員、系統管理員', async ({ page }) => {
    const got = await withCsp(page);
    await login(page, 'care@example.com');
    await visit(page, '/dashboard.html');
    await page.getByRole('button', { name: '登出' }).click();
    await login(page, 'admin@example.com');
    for (const u of ['/settings.html?view=org', '/settings.html?view=accounts', '/settings.html?view=logs']) await visit(page, u);
    expect(await got()).toEqual([]);
  });
});

/* 對照組：確認 CSP 真的有套用。被注入的內嵌程式要被擋下（沒有執行、有違規紀錄），上面幾項「沒有被擋下」才有意義 */
test('CSP 有生效：注入的內嵌程式被擋下', async ({ page }) => {
  const got = await withCsp(page);
  await page.goto('/login.html'); await page.locator('main').waitFor();
  const ran = await page.evaluate(() => { const s = document.createElement('script'); s.textContent = 'window.__injected = 1'; document.head.appendChild(s); return window.__injected === 1; });
  expect(ran).toBe(false);
  await expect.poll(async () => (await got()).some(x => /script-src/.test(x))).toBe(true);
});
