/* 內容安全政策（CSP）實測：原始檔預覽（2026/12/05 程式碼審查 資安-2）。
 * 種子案件沒有實際檔案，所以建立暫時案件，上傳一張圖片（身分證明）與一份 PDF（用藥清單），
 * 在套用 netlify.toml 的 CSP 下打開行政文件檢視頁與護理核對頁，確認圖片、PDF 都顯示，瀏覽器沒有擋下任何東西。
 * 暫時帳號與案件由 globalTeardown 清除。 */
import { test, expect } from '@playwright/test';
import { readFileSync } from 'node:fs';
import { createClient } from '@supabase/supabase-js';
import { PDFDocument } from 'pdf-lib';
import { login, service, env, futureDate, assignRow } from '../helpers.js';
import { withCsp } from '../csp-lib.js';

const PW = 'T-' + crypto.randomUUID(), IMG = 'reference/sample_docs/01_身分證影本_張秀英.png';

test('CSP：圖片與 PDF 原始檔預覽沒有被擋下', async ({ page }) => {
  const email = `e2e-csp-${Date.now()}@example.com`, opts = { auth: { persistSession: false } };
  const u = await service().auth.admin.createUser({ email, password: PW, email_confirm: true, user_metadata: { name: 'CSP家屬', phone: '0912000888', want: 'family' } }); if (u.error) throw u.error;
  const fam = createClient(env.SUPABASE_URL, env.SUPABASE_ANON_KEY, opts), staff = createClient(env.SUPABASE_URL, env.SUPABASE_ANON_KEY, opts);
  const ok = r => { if (r.error) throw r.error; return r.data; };
  ok(await fam.auth.signInWithPassword({ email, password: PW }));
  ok(await staff.auth.signInWithPassword({ email: 'staff@example.com', password: env.SEED_PASSWORD }));
  const cid = ok(await fam.rpc('create_application', { p_token: 'csp-' + Date.now(), p_name: 'CSP住民', p_nid: 'Y2' + String(Date.now()).slice(-8), p_birth: '1940-06-12', p_relation: '兒子', p_hospital: '', p_admit: futureDate() })).case_id;
  ok(await staff.rpc('confirm_case', { p_case: cid, p_called: true, p_chart: '', p_admit: '2026-12-29' }));
  ok(await fam.rpc('sign_consent', { p_case: cid, p_signer: '本人', p_signer_name: 'CSP住民', p_agree: true, p_photo: false, p_emergency: false }));
  const pid = async m => (await service().from('profiles').select('id').eq('email', m).single()).data.id;
  ok(await service().from('audit_logs').insert(assignRow({ case_id: cid, nurse_id: await pid('nurse@example.com'), by: await pid('staff@example.com'), at: new Date().toISOString() })));
  const doc = async k => (await service().from('documents').select('id').eq('case_id', cid).eq('key', k).single()).data.id;
  /* 圖片：身分證明 */
  const dId = await doc('idcopy'), p1 = `${cid}/idcopy/v1-${crypto.randomUUID()}.png`;
  ok(await fam.storage.from('case-files').upload(p1, readFileSync(IMG), { contentType: 'image/png' }));
  ok(await fam.rpc('submit_version', { p_doc: dId, p_path: p1, p_file_name: 'id.png', p_user_date: null }));
  /* PDF：用藥清單（把範例圖片包成一頁 PDF），行政收件後護理才能核對 */
  const pdf = await PDFDocument.create(), png = await pdf.embedPng(readFileSync(IMG)), pg = pdf.addPage([png.width, png.height]);
  pg.drawImage(png, { x: 0, y: 0, width: png.width, height: png.height });
  const dMeds = await doc('meds'), p2 = `${cid}/meds/v1-${crypto.randomUUID()}.pdf`;
  ok(await fam.storage.from('case-files').upload(p2, Buffer.from(await pdf.save()), { contentType: 'application/pdf' }));
  ok(await fam.rpc('submit_version', { p_doc: dMeds, p_path: p2, p_file_name: 'meds.pdf', p_user_date: null }));
  ok(await staff.rpc('staff_receipt', { p_doc: dMeds, p_v: 1, p_how: '必要欄位全部相符', p_detail: {} }));

  const got = await withCsp(page);
  await login(page, 'staff@example.com');
  await page.goto(`/documents.html?view=doc&item=${dId}`);
  await expect(page.locator('.doc img').first()).toBeVisible({ timeout: 30000 });
  await expect.poll(() => page.locator('.doc img').first().evaluate(i => i.naturalWidth)).toBeGreaterThan(0);   // 圖片真的載入（不是被擋成破圖）
  await page.getByRole('button', { name: '登出' }).click();
  await login(page, 'nurse@example.com');
  await page.goto(`/assessment.html?view=review&item=${dMeds}&from=home`);
  await expect(page.locator('.doc iframe.pdfview')).toBeVisible({ timeout: 30000 });
  await page.waitForTimeout(1500);
  expect(await got()).toEqual([]);
});
