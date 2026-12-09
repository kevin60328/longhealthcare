/* 2026/12/09 同事回饋後的兩項改善（只讀，不寫入資料）：
 *   1. 護理住民資料「診斷與照護需求」分頁：最上方「已確認的醫療資料｜照護文件需求確認」並排，診斷清單在下面
 *   2. 申請人上傳前預覽（每頁縮圖、點了放大）、上傳後可以查看自己送出的檔案（js/modules/page-picker.js、application.js） */
import { test, expect } from '@playwright/test';
import { login, service } from './helpers.js';

const IMG = ['reference/sample_docs/01_身分證影本_張秀英.png', 'reference/sample_docs/08_體檢報告_張秀英.png'];
const caseIdOf = async no => (await service().from('cases').select('id').eq('no', no).single()).data.id;

test('護理：照護需求分頁最上方是醫療資料與需求確認，診斷清單在下面', async ({ page }) => {
  await page.setViewportSize({ width: 1366, height: 900 });
  await login(page, 'nurse@example.com');
  await page.goto(`/assessment.html?case=${await caseIdOf('T-A')}#tab=care`);
  const med = page.locator('#panel-care #needMed'), need = page.locator('#panel-care #needCard'), dx = page.locator('#panel-care #sec-dx');
  await expect(med).toBeVisible(); await expect(need).toBeVisible(); await expect(dx).toBeVisible();
  await expect(med).toContainText('管路'); await expect(med).toContainText('藥物過敏'); await expect(med).toContainText('DNR');
  /* 寬螢幕左右並排、在診斷清單上面 */
  const [m, n, d] = await Promise.all([med, need, dx].map(l => l.boundingBox()));
  expect(m.x).toBeLessThan(n.x); expect(Math.abs(m.y - n.y)).toBeLessThan(2); expect(d.y).toBeGreaterThan(Math.max(m.y + m.height, n.y + n.height));
  /* 總覽照舊保留同一份資料 */
  await page.getByRole('tab', { name: '總覽' }).click();
  await expect(page.locator('#sec-med')).toBeVisible();
  /* 較窄時上下排列 */
  await page.setViewportSize({ width: 900, height: 900 });
  await page.getByRole('tab', { name: '診斷與照護需求' }).click();
  const [m2, n2] = await Promise.all([med, need].map(l => l.boundingBox()));
  expect(n2.y).toBeGreaterThan(m2.y + m2.height - 1);
});

/* 申請人的案件裡找：可以上傳的文件、已上傳可以查看的文件（依目前資料，不寫死） */
async function familyPages(page){
  await page.goto('/dashboard.html?view=mycases'); await page.locator('main h1').waitFor();
  const cases = await page.locator('main a[href*="application.html?case="]').evaluateAll(as => [...new Set(as.map(a => a.getAttribute('href')))]);
  let up = null, view = null;
  for (const h of cases){
    await page.goto('/' + h); await page.locator('main h1').waitFor(); await page.locator('#docGroups, .hero').first().waitFor();
    up ||= await page.locator('main a[href*="view=upload"]').evaluateAll(as => as.length ? as[0].getAttribute('href') : null);
    if (!view && await page.locator('[data-view-file]').count()) view = h;
  }
  return { up, view };
}

test('申請人：上傳前每頁有縮圖、點了放大；送出後可以查看自己上傳的檔案', async ({ page }) => {
  await page.setViewportSize({ width: 1366, height: 900 });
  await login(page, 'family3@example.com');
  const { up, view } = await familyPages(page);
  expect(up, '找不到可以上傳的文件').toBeTruthy(); expect(view, '找不到已上傳的文件').toBeTruthy();

  await page.goto('/' + up); await page.locator('#file').waitFor();
  await page.locator('#file').setInputFiles(IMG[0]);
  await expect(page.locator('#picked')).toContainText('已選擇：01_身分證影本_張秀英.png');
  await expect(page.locator('#picked .pg-thumb img')).toHaveCount(1);
  await page.locator('#file').setInputFiles(IMG[1]);
  await expect(page.locator('#picked .pg-thumb img')).toHaveCount(2);
  expect(await page.locator('#picked .pg-thumb img').evaluateAll(is => is.every(i => i.complete && i.naturalWidth > 0))).toBe(true);
  await page.getByRole('button', { name: '放大查看第 2 頁' }).click();
  await expect(page.getByRole('dialog')).toContainText('第 2 頁：08_體檢報告_張秀英.png');
  await expect(page.locator('#modal .file-view img')).toBeVisible();
  await page.getByRole('dialog').getByRole('button', { name: '關閉' }).click();
  await expect(page.getByRole('dialog')).toHaveCount(0);
  /* 移除一頁後縮圖跟著少一張（暫存網址釋放） */
  await page.getByRole('button', { name: '移除第 1 頁' }).click();
  await expect(page.locator('#picked .pg-thumb img')).toHaveCount(1);

  await page.goto('/' + view); await page.locator('#docGroups').waitFor();
  const btn = page.locator('[data-view-file]').first();
  const name = await btn.locator('xpath=ancestor::div[contains(@class,"todo")]').locator('.t-name').innerText();
  await btn.click();
  const dlg = page.getByRole('dialog');
  await expect(dlg).toContainText(name); await expect(dlg).toContainText('只能查看');
  await expect(dlg.locator('.file-view img, .file-view iframe.pdfview').first()).toBeVisible({ timeout: 15000 });
  await expect(dlg).not.toContainText('無法開啟檔案');
  await dlg.getByRole('button', { name: '關閉' }).click();
  await expect(page.getByRole('dialog')).toHaveCount(0);
});
