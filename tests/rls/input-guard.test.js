/* 輸入防護與多裝置（2026/12/07，migrations/…000043）：情境測試發現的 4 個小缺口改善後的回歸測試。
 *   1. 文字長度上限（資料庫 CHECK，名稱以 _len 結尾）
 *   2. 入住申請的預計入住日不能早於今天
 *   3. 改密碼（自己改：登出其他裝置；管理員重設：作廢全部登入）後，其他裝置向伺服器確認登入時失效；
 *      舊裝置手上的存取權杖也不能再呼叫資料 API 與 Storage（第二輪審查 資安 R2-1，migrations/…000044）
 *   4. 兩台裝置同時改同一份草稿（習慣卡分區、護理核對草稿）：後存的被擋下，不默默蓋掉
 * 只用暫時帳號（e2e-ig-…@example.com），建立的資料在測試結束時由 tests/vitest-cleanup.js 清除。 */
import { describe, it, expect, beforeAll } from 'vitest';
import { readFileSync } from 'node:fs';
import { createClient } from '@supabase/supabase-js';
import { as, service, URL as SB_URL, ANON, PASSWORD, futureDate, assignRow } from './helpers.js';

const PW = 'T-' + crypto.randomUUID();
const opts = { auth: { persistSession: false, autoRefreshToken: false } };
const PNG = readFileSync(new URL('../../reference/sample_docs/03_出院病歷摘要_張秀英.png', import.meta.url));
let seq = 0;
const nid = () => 'Z2' + String(Date.now() * 10 + (++seq)).slice(-8);
/* 暫時家屬帳號＋一個登入的用戶端 */
async function tempFamily(){
  const email = `e2e-ig-${Date.now()}-${++seq}@example.com`;
  const { data, error } = await service().auth.admin.createUser({ email, password: PW, email_confirm: true,
    user_metadata: { name: '防護測試家屬' + seq, phone: '0914' + String(100000 + seq * 13).slice(-6), want: 'family' } });
  if (error) throw error;
  return { id: data.user.id, email, db: await device(email) };
}
async function device(email, password = PW){
  const c = createClient(SB_URL, ANON, opts);
  const { error } = await c.auth.signInWithPassword({ email, password });
  if (error) throw new Error(`${email} 登入失敗：${error.message}`);
  return c;
}
const apply = (db, over = {}) => db.rpc('create_application', { p_token: 'ig-' + Date.now() + '-' + (++seq), p_name: '防護測試住民', p_nid: nid(),
  p_birth: '1940-01-02', p_relation: '兒子', p_hospital: '測試醫院', p_admit: futureDate(), ...over });
/* 已確認、授權有效的案件 */
async function readyCase(fam){
  const { data, error } = await apply(fam.db); if (error) throw error;
  await service().from('cases').update({ link_status: '已確認', confirmed_at: new Date().toISOString() }).eq('id', data.case_id);
  const s = await fam.db.rpc('sign_consent', { p_case: data.case_id, p_signer: '本人', p_signer_name: '王小明', p_agree: true, p_photo: false, p_emergency: false });
  if (s.error) throw s.error;
  return data.case_id;
}
/* 向伺服器確認登入是否還有效（js/auth.js 的 sessionAlive 也用 getUser；這裡沒有網路錯誤的情況，有錯誤就當作失效） */
const alive = async c => { const { error } = await c.auth.getUser(); return !error; };

let fam, staff;
beforeAll(async () => { fam = await tempFamily(); staff = await as('staff@example.com'); }, 60000);

describe('1. 文字長度上限', () => {
  it('入住申請：姓名超過 100 字、醫院超過 100 字被擋下（中文訊息）；100 字整剛好可以', async () => {
    expect((await apply(fam.db, { p_name: '名'.repeat(101) })).error?.message).toMatch(/姓名太長/);
    expect((await apply(fam.db, { p_hospital: '院'.repeat(101) })).error?.message).toMatch(/醫院名稱太長/);
    expect((await apply(fam.db, { p_name: '名'.repeat(100) })).error).toBeNull();
  });
  it('習慣卡 20 萬字、緊急聯絡人姓名 101 字、結案說明 3000 字：資料庫擋下（23514，限制名稱 _len）', async () => {
    const cid = await readyCase(fam);
    const h = await fam.db.rpc('save_habit_section', { p_case: cid, p_sec: 'A', p_vals: { call: 'x'.repeat(200000) } });
    expect(h.error?.code).toBe('23514'); expect(h.error?.message).toMatch(/_len"/);
    const ct = await fam.db.rpc('save_contacts', { p_case: cid, p_contacts: [{ name: '名'.repeat(101), rel: '兒子', phone: '0912-345-678' }] });
    expect(ct.error?.code).toBe('23514');
    const cl = await staff.rpc('close_case', { p_case: cid, p_type: '取消入住', p_note: '說'.repeat(3000) });
    expect(cl.error?.code).toBe('23514');
    expect((await staff.rpc('close_case', { p_case: cid, p_type: '取消入住', p_note: '正常長度的說明' })).error).toBeNull();
  });

  it('第二輪審查補上的上限（migrations/…000044）：通知 Email 超過 254 字被擋下；正常長度可以', async () => {
    const r = await fam.db.rpc('set_notify_email', { p_email: 'a'.repeat(250) + '@example.com' });
    expect(r.error?.code).toBe('23514'); expect(r.error?.message).toMatch(/_len"/);
    expect((await fam.db.rpc('set_notify_email', { p_email: 'ok@example.com' })).error).toBeNull();
  });
});

describe('2. 入住申請的預計入住日', () => {
  it('早於今天被擋下；2026/12/12 起最早 7 天後（000046）', async () => {
    expect((await apply(fam.db, { p_admit: '2000-01-01' })).error?.message).toMatch(/不能早於今天/);
    expect((await apply(fam.db, { p_admit: futureDate(-1) })).error?.message).toMatch(/不能早於今天/);
    expect((await apply(fam.db, { p_admit: futureDate(0) })).error?.message).toMatch(/最早是 7 天後/);
    expect((await apply(fam.db, { p_admit: futureDate(7) })).error).toBeNull();
  });
  it('2026/12/12 起行政修改入住日也不能早於今天（客戶決定，000046）；沿用原日期可以', async () => {
    const { data } = await apply(fam.db);
    expect((await staff.rpc('confirm_case', { p_case: data.case_id, p_called: true, p_chart: '', p_admit: futureDate(-3) })).error?.message).toMatch(/不能早於今天/);
    expect((await staff.rpc('confirm_case', { p_case: data.case_id, p_called: true, p_chart: '', p_admit: futureDate() })).error).toBeNull();
  });
});

describe('3. 改密碼後其他裝置失效', () => {
  it('自己改密碼並登出其他裝置：這台還能用，另一台向伺服器確認時失效', async () => {
    const u = await tempFamily(), b = await device(u.email), NEW = 'T-' + crypto.randomUUID();
    expect(await alive(b)).toBe(true);
    expect((await u.db.auth.updateUser({ password: NEW })).error).toBeNull();
    expect((await u.db.auth.signOut({ scope: 'others' })).error).toBeNull();
    expect(await alive(u.db)).toBe(true);
    expect(await alive(b)).toBe(false);
  });
  it('管理員重設臨時密碼：這個帳號所有裝置的登入都作廢', async () => {
    const u = await tempFamily(), b = await device(u.email);
    const admin = await as('admin@example.com');
    const { data, error } = await admin.functions.invoke('admin-users', { body: { action: 'reset', user_id: u.id } });
    expect(error).toBeNull(); expect(data.ok).toBe(true); expect(data.warn).toBeUndefined();
    expect(await alive(u.db)).toBe(false);
    expect(await alive(b)).toBe(false);
  });
  it('作廢後舊裝置手上的存取權杖：資料表、RPC、檔案都不能再用（401）；正常登入不受影響', async () => {
    const u = await tempFamily(), cid = await readyCase(u);
    const doc = (await service().from('documents').select('id').eq('case_id', cid).eq('key', 'idcopy').single()).data.id;
    const path = `${cid}/idcopy/v1-${crypto.randomUUID()}.png`;
    let x = await u.db.storage.from('case-files').upload(path, PNG, { contentType: 'image/png' }); if (x.error) throw x.error;
    x = await u.db.rpc('submit_version', { p_doc: doc, p_path: path, p_file_name: 'id.png', p_user_date: null }); if (x.error) throw x.error;
    expect((await u.db.storage.from('case-files').createSignedUrl(path, 60)).error).toBeNull();
    const admin = await as('admin@example.com');
    expect((await admin.functions.invoke('admin-users', { body: { action: 'reset', user_id: u.id } })).data.ok).toBe(true);
    const t = await u.db.from('cases').select('id').eq('id', cid);
    expect(t.status).toBe(401); expect(t.error?.code).toBe('PT401'); expect(t.error?.message).toMatch(/登入已失效/);
    expect((await u.db.rpc('save_contacts', { p_case: cid, p_contacts: [{ name: '王', rel: '兒子', phone: '0912-345-678' }] })).error?.code).toBe('PT401');
    expect((await u.db.storage.from('case-files').createSignedUrl(path, 60)).error).toBeTruthy();
    expect((await u.db.storage.from('case-files').upload(`${cid}/idcopy/v2-${crypto.randomUUID()}.png`, PNG, { contentType: 'image/png' })).error).toBeTruthy();
    expect((await staff.from('cases').select('id').eq('id', cid)).error).toBeNull();
  }, 60000);
  it('自己按登出（只登出這台）：這台的舊權杖直接呼叫也失效', async () => {
    const u = await tempFamily(), tok = (await u.db.auth.getSession()).data.session.access_token;
    const call = () => fetch(SB_URL + '/rest/v1/profiles?select=id&id=eq.' + u.id, { headers: { apikey: ANON, Authorization: 'Bearer ' + tok } });
    expect((await call()).status).toBe(200);
    await u.db.auth.signOut({ scope: 'local' });
    expect((await call()).status).toBe(401);
  });
  it('作廢登入的函式只有 service role 能用', async () => {
    expect((await fam.db.rpc('revoke_user_sessions', { p_id: fam.id })).error).toBeTruthy();
    expect((await staff.rpc('revoke_user_sessions', { p_id: fam.id })).error).toBeTruthy();
  });
});

describe('4. 兩台裝置同時改同一份草稿', () => {
  it('習慣卡分區：都以「還沒存過」為前提時，後存的被擋下；重新載入時間後可以再存', async () => {
    const cid = await readyCase(fam), b = await device(fam.email);
    expect((await fam.db.rpc('save_habit_section', { p_case: cid, p_sec: 'A', p_vals: { call: '裝置A' }, p_expect: '-infinity' })).error).toBeNull();
    const r = await b.rpc('save_habit_section', { p_case: cid, p_sec: 'A', p_vals: { call: '裝置B' }, p_expect: '-infinity' });
    expect(r.error?.message).toMatch(/其他裝置或分頁儲存過/);
    const s = (await service().from('cases').select('habit_sections').eq('id', cid).single()).data.habit_sections.A;   // 2026/12/19 各區修改時間存在 cases.habit_sections
    expect((await b.rpc('save_habit_section', { p_case: cid, p_sec: 'A', p_vals: { call: '裝置B' }, p_expect: s.updated_at })).error).toBeNull();
    expect((await service().from('cases').select('habit_draft').eq('id', cid).single()).data.habit_draft.call).toBe('裝置B');
    /* 不同分區互不影響 */
    expect((await fam.db.rpc('save_habit_section', { p_case: cid, p_sec: 'D', p_vals: { wake: '06:30' }, p_expect: '-infinity' })).error).toBeNull();
  });
  it('習慣卡分區：兩台同時送出（同一個前提），只有一台成功', async () => {
    const cid = await readyCase(fam), b = await device(fam.email);
    const rs = await Promise.all([fam.db, b].map((d, i) => d.rpc('save_habit_section', { p_case: cid, p_sec: 'B', p_vals: { famAllergy: '裝置' + i }, p_expect: '-infinity' })));
    expect(rs.filter(r => !r.error).length).toBe(1);
  });
  it('護理核對草稿：另一台已存過，以舊時間儲存被擋下；用最新時間可以存', async () => {
    const nurse = await as('nurse@example.com'), nurse2dev = await device('nurse@example.com', PASSWORD);
    const cid = await readyCase(fam);
    const ids = Object.fromEntries((await service().from('profiles').select('id, email').in('email', ['nurse@example.com', 'staff@example.com'])).data.map(p => [p.email, p.id]));
    let x = await service().from('audit_logs').insert(assignRow({ case_id: cid, nurse_id: ids['nurse@example.com'], by: ids['staff@example.com'], at: new Date().toISOString() }));
    if (x.error) throw x.error;
    const doc = (await service().from('documents').select('id').eq('case_id', cid).eq('key', 'summary').single()).data.id;
    const path = `${cid}/summary/v1-${crypto.randomUUID()}.png`;
    x = await fam.db.storage.from('case-files').upload(path, PNG, { contentType: 'image/png' }); if (x.error) throw x.error;
    x = await fam.db.rpc('submit_version', { p_doc: doc, p_path: path, p_file_name: 'summary.png', p_user_date: null }); if (x.error) throw x.error;
    x = await staff.rpc('staff_receipt', { p_doc: doc, p_v: 1, p_how: '必要欄位全部相符', p_detail: {} }); if (x.error) throw x.error;
    const a = await nurse.rpc('save_review_draft', { p_doc: doc, p_v: 1, p_data: { fields: { stype: { val: 'A' } } }, p_expect: '-infinity' });
    expect(a.error).toBeNull();
    const b = await nurse2dev.rpc('save_review_draft', { p_doc: doc, p_v: 1, p_data: { fields: { stype: { val: 'B' } } }, p_expect: '-infinity' });
    expect(b.error?.message).toMatch(/其他裝置或分頁儲存過/);
    const a2 = await nurse.rpc('save_review_draft', { p_doc: doc, p_v: 1, p_data: { fields: { stype: { val: 'A2' } } }, p_expect: a.data });
    expect(a2.error).toBeNull();
    /* 舊的呼叫方式（不帶 p_expect）照舊可以存 */
    expect((await nurse.rpc('save_review_draft', { p_doc: doc, p_v: 1, p_data: {} })).error).toBeNull();
  }, 60000);
});
