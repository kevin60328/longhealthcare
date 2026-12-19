/* 多裝置與輸入防護的畫面行為（2026/12/07 第二輪程式碼審查 QA R2-1）：
 *   4 個缺口（migrations/…000043、000044）在資料庫層已由 tests/rls/input-guard.test.js 測試；這裡測使用者在畫面上看到的結果：
 *   1. 管理員重設臨時密碼後，舊裝置開下一頁就回到登入頁並說明原因
 *   2. 自己改密碼後，另一台裝置開下一頁就回到登入頁
 *   3. 兩個分頁改同一區習慣卡：後存的分頁顯示「已在其他裝置或分頁儲存過」，不默默蓋掉
 *   4. 文字超過資料庫上限：顯示中文訊息，不顯示英文的技術訊息
 * 只用暫時帳號（e2e-…@example.com），建立的資料在測試結束時由 globalTeardown 清除。 */
import { test, expect } from '@playwright/test';
import { createClient } from '@supabase/supabase-js';
import { login, tempUser, service, env, signIn, PASSWORD, futureDate } from '../helpers.js';

const opts = { auth: { persistSession: false, autoRefreshToken: false } };
let seq = 0;
/* 暫時申請人＋一筆已確認、授權有效的案件 */
async function famCase(profile = {}){
  const u = await tempUser({ role: 'family', ...profile });
  const c = createClient(env.SUPABASE_URL, env.SUPABASE_ANON_KEY, opts);
  await signIn(c, { email: u.email, password: u.password });
  const { data, error } = await c.rpc('create_application', { p_token: 'md-' + Date.now() + '-' + (++seq), p_name: '多裝置測試住民',
    p_nid: 'Z2' + String(Date.now() * 10 + seq).slice(-8), p_birth: '1940-01-02', p_relation: '兒子', p_hospital: '', p_admit: futureDate() });
  if (error) throw error;
  await service().from('cases').update({ link_status: '已確認', confirmed_at: new Date().toISOString() }).eq('id', data.case_id);
  const s = await c.rpc('sign_consent', { p_case: data.case_id, p_signer: '本人', p_signer_name: '王小明', p_agree: true, p_photo: false, p_emergency: false });
  if (s.error) throw s.error;
  return { u, cid: data.case_id };
}
const revokedNotice = '這台裝置的登入已失效';

test('管理員重設臨時密碼後：舊裝置開下一頁就回到登入頁並說明原因', async ({ page }) => {
  const u = await tempUser({ role: 'family' });
  await login(page, u.email, { password: u.password });
  await expect(page).toHaveURL(/dashboard\.html/);
  const admin = createClient(env.SUPABASE_URL, env.SUPABASE_ANON_KEY, opts);
  await signIn(admin, { email: 'admin@example.com', password: PASSWORD });
  const { data } = await admin.functions.invoke('admin-users', { body: { action: 'reset', user_id: u.id } });
  expect(data.ok).toBe(true);
  await page.goto('/dashboard.html?view=notices');
  await expect(page).toHaveURL(/login\.html\?msg=revoked/);
  await expect(page.locator('main')).toContainText(revokedNotice);
});

test('自己改密碼後：另一台裝置開下一頁就回到登入頁', async ({ page, browser }) => {
  const u = await tempUser({ role: 'family', must_change_password: true });
  const other = await browser.newContext(), page2 = await other.newPage();
  await login(page2, u.email, { password: u.password });          // 另一台裝置（停在改密碼畫面也算已登入）
  await login(page, u.email, { password: u.password });
  await expect(page).toHaveURL(/view=password/);
  await page.locator('input[name=pw]').fill('New-pass-2026');
  await page.locator('input[name=pw2]').fill('New-pass-2026');
  await page.getByRole('button', { name: '儲存新密碼' }).click();
  await expect(page).toHaveURL(/dashboard\.html$/);
  await page.goto('/dashboard.html?view=notices');                 // 改密碼的這台照常使用
  await expect(page.locator('main h1')).toHaveText('通知');
  await page2.goto('/dashboard.html');
  await expect(page2).toHaveURL(/login\.html\?msg=revoked/);
  await expect(page2.locator('main')).toContainText(revokedNotice);
  await other.close();
});

test('兩個分頁改同一區習慣卡：後存的分頁被擋下並說明，填的內容還在', async ({ page, context }) => {
  const { u, cid } = await famCase();
  await login(page, u.email, { password: u.password });
  const url = `/application.html?view=habit&case=${cid}&sec=0`;
  const tab2 = await context.newPage();
  await page.goto(url); await tab2.goto(url);
  await tab2.locator('[name=call]').fill('分頁二');
  await tab2.getByRole('button', { name: '儲存草稿' }).click();
  await expect(tab2.locator('.toast')).toContainText('已儲存草稿');
  await page.locator('[name=call]').fill('分頁一');
  await page.getByRole('button', { name: '儲存草稿' }).click();
  await expect(page.locator('#hbErr')).toContainText('已在其他裝置或分頁儲存過');
  await expect(page.locator('[name=call]')).toHaveValue('分頁一');
  const { data } = await service().from('cases').select('habit_draft').eq('id', cid).single();   // 2026/12/19 草稿存在 cases.habit_draft
  expect(data.habit_draft.call).toBe('分頁二');
});

test('文字超過資料庫上限：顯示中文訊息，不顯示英文的技術訊息', async ({ page }) => {
  const { u, cid } = await famCase();
  await login(page, u.email, { password: u.password });
  await page.goto(`/application.html?view=contacts&case=${cid}`);
  /* 畫面有 maxlength 擋著；拿掉它模擬繞過畫面限制（例如舊版網頁、外掛），確認資料庫擋下時的訊息 */
  await page.locator('input[name=name0]').evaluate(el => el.removeAttribute('maxlength'));
  await page.locator('input[name=name0]').fill('名'.repeat(101));
  await page.getByRole('button', { name: '儲存' }).click();
  await expect(page.locator('#ctErr')).toContainText('輸入的文字太長，請縮短後再送出');
  await expect(page.locator('#ctErr')).not.toContainText('violates');
});
