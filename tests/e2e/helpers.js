/* E2E 共用：測試專案連線、登入、建立／刪除暫時帳號。
 * 會改密碼或改帳號狀態的測試一律用暫時帳號，不動 seed 的測試帳號。
 * 暫時帳號用 Admin API 建立（不寄信），測試結束後刪除。 */
import { createClient } from '@supabase/supabase-js';
import { expect } from '@playwright/test';
import { loadEnv, assertTestTarget } from '../../scripts/load-env.mjs';

export const env = loadEnv();
assertTestTarget(env);
export const PASSWORD = env.SEED_PASSWORD;

const opts = { auth: { persistSession: false, autoRefreshToken: false } };
export const service = () => createClient(env.SUPABASE_URL, env.SUPABASE_SERVICE_ROLE_KEY, opts);

/* 從指定入口登入（portal：applicant／staff） */
export async function login(page, email, { portal, password = PASSWORD, next } = {}){
  const q = new URLSearchParams({ view: 'login', portal: portal || (/^(family|e2e-)/.test(email) ? 'applicant' : 'staff') });
  if (next) q.set('next', next);
  /* 測試常常按「登出」後馬上呼叫 login()：網站的登出要等 Supabase 回應後才轉到入口頁（js/auth.js logout），
   * 這個轉址可能打斷這裡的 goto（ERR_ABORTED），或在 goto 之後蓋掉登入頁（停在入口選擇）。
   * 本機很少遇到，連線上網站（Netlify，階段 10）時常出現，所以被打斷就重新開登入頁，最多 3 次。 */
  for (let i = 0; ; i++){
    try { await page.goto('/login.html?' + q); await page.getByLabel('電子郵件').waitFor({ timeout: 5000 }); break; }
    catch (e){ if (i >= 2) throw e; }
  }
  await page.getByLabel('電子郵件').fill(email);
  await page.getByRole('textbox', { name: '密碼', exact: true }).fill(password);
  await page.getByRole('button', { name: '登入' }).click();
  /* 等登入結果：離開登入畫面（成功導頁），或出現錯誤訊息。避免下一個 goto 跟登入後的導頁互相搶 */
  await Promise.race([
    page.waitForURL(u => !/view=login/.test(u.search), { timeout: 15000 }),
    page.locator('#loginErr:not(:empty)').waitFor({ timeout: 15000 })
  ]);
}

/* 導覽列：選取中的分頁必須剛好一個，回傳它的名稱 */
export async function currentTab(page){
  const cur = page.locator('nav.subnav [aria-current="page"]');
  await expect(cur).toHaveCount(1);
  return (await cur.getAttribute('data-tab'));
}

/* 暫時帳號：profile 欄位直接用 service role 設定（role、status、phone、must_change_password…） */
const made = [];
export async function tempUser(profile = {}, password = 'T-' + crypto.randomUUID()){   // 暫時帳號密碼每次隨機（2026/12/05 程式碼審查 資安-5）
  const svc = service();
  const email = `e2e-${Date.now()}-${Math.random().toString(36).slice(2, 6)}@example.com`;
  const { data, error } = await svc.auth.admin.createUser({
    email, password, email_confirm: true,
    user_metadata: { name: 'E2E 測試', phone: '0912-000-111', want: profile.role || 'family' },
    app_metadata: { role: profile.role || 'family' }      // 有 app_metadata 角色時，觸發器不檢查電話（才能測缺電話的舊帳號）
  });
  if (error) throw error;
  made.push(data.user.id);
  const r = await svc.from('profiles').update({ role: 'family', status: '啟用', name: 'E2E 測試', ...profile }).eq('id', data.user.id);
  if (r.error) throw r.error;
  return { id: data.user.id, email, password };
}

export async function cleanupUsers(){
  const svc = service();
  while (made.length){
    const id = made.pop();
    await svc.auth.admin.deleteUser(id);
  }
}

/* 專案是否關閉了「Confirm email」（關閉時註冊會直接登入，不寄驗證信） */
export async function autoConfirm(){
  const r = await fetch(env.SUPABASE_URL + '/auth/v1/settings', { headers: { apikey: env.SUPABASE_ANON_KEY } });
  return (await r.json()).mailer_autoconfirm === true;
}

/* 用 supabase-js 用戶端登入並檢查結果（2026/12/05 架構-2 步驟 1 的完整測試中發現）：
 * 原本直接 await x.auth.signInWithPassword(…) 不看結果，登入被 Supabase 頻率限制擋下時，
 * 後面的呼叫會變成「未登入」，錯誤訊息是 permission denied，看不出真正原因。改成登入失敗就直接報錯。 */
export async function signIn(client, creds){
  const { error } = await client.auth.signInWithPassword(creds);
  if (error) throw new Error(`測試帳號 ${creds.email} 登入失敗：${error.message}`);
}

/* 今天之後 N 天的日期（YYYY-MM-DD，台灣時間）。2026/12/07 起入住申請的預計入住日不能早於今天（migrations/…000043），
 * 建立申請時不能再寫死日期，否則過了那天測試就會失敗 */
export const futureDate = (days = 30) => new Date(Date.now() + 8 * 3600e3 + days * 86400e3).toISOString().slice(0, 10);

/* 指定主責護理師（測試用，配合 service role 寫入 audit_logs）。
 * 2026/12/18 資料表合併（migration 000048）：分配歷程改成 detail.type＝'分配' 的操作紀錄，資料庫觸發器會檢查護理師並同步 cases.nurse_id。
 * 用法：await service().from('audit_logs').insert(assignRow({ case_id, nurse_id, by, at, from_nurse_id, reason })) */
export const assignRow = ({ case_id, nurse_id, by = null, at, from_nurse_id, reason }) => ({ case_id, actor: by, actor_name: '', action: '主責護理師分配紀錄（測試）',
  family_visible: false, ...(at ? { at } : {}), detail: { type: '分配', nurse_id, ...(from_nurse_id ? { from_nurse_id } : {}), ...(reason ? { reason } : {}) } });
