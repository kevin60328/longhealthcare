/* 輸入格式防護（2026/12/12，migrations/…000045）：角色情境測試報告「不用客戶決定、可以直接修」的資料庫端回歸測試。
 * 繞過畫面直接呼叫資料庫，確認格式不對的資料存不進去（畫面端的檢查另有單元測試 tests/unit/account.test.js）。
 *   報告 7  簽署人真實姓名「12」不能簽署同意書
 *   報告 8  緊急聯絡人電話「--------」「12345678」存不進去；市話含區碼、分機可以
 *   報告 12 機構名稱不能空白、機構電話要符合電話規則
 *   報告 13 不需要參訪卻選已完成、預約在過去的日期：擋下
 *   報告 15 病歷號只能有英文、數字、減號
 * 只用暫時帳號（e2e-fg-…@example.com），建立的資料在測試結束時由 tests/vitest-cleanup.js 清除；機構設定只測「被擋下」，不會真的改到。 */
import { describe, it, expect, beforeAll } from 'vitest';
import { createClient } from '@supabase/supabase-js';
import { as, service, URL as SB_URL, ANON, futureDate } from './helpers.js';

const PW = 'T-' + crypto.randomUUID();
let seq = 0;
const nid = () => 'Z2' + String(Date.now() * 10 + (++seq)).slice(-8);
const fmt = r => { expect(r.error?.code).toBe('23514'); expect(r.error?.message).toMatch(/_fmt"/); };
let fam, staff;

async function tempFamily(){
  const email = `e2e-fg-${Date.now()}-${++seq}@example.com`;
  const { error } = await service().auth.admin.createUser({ email, password: PW, email_confirm: true,
    user_metadata: { name: '格式測試家屬' + seq, phone: '0915' + String(100000 + seq * 17).slice(-6), want: 'family' } });
  if (error) throw error;
  const db = createClient(SB_URL, ANON, { auth: { persistSession: false, autoRefreshToken: false } });
  const s = await db.auth.signInWithPassword({ email, password: PW }); if (s.error) throw s.error;
  return db;
}
const apply = () => fam.rpc('create_application', { p_token: 'fg-' + Date.now() + '-' + (++seq), p_name: '格式測試住民', p_nid: nid(),
  p_birth: '1940-01-02', p_relation: '兒子', p_hospital: '', p_admit: futureDate() });

beforeAll(async () => { fam = await tempFamily(); staff = await as('staff@example.com'); }, 60000);

describe('報告 15：病歷號', () => {
  it('「!!!」擋下且整筆確認沒有生效；英文數字減號可以', async () => {
    const { data } = await apply();
    fmt(await staff.rpc('confirm_case', { p_case: data.case_id, p_called: true, p_chart: '!!!', p_admit: futureDate() }));
    const { data: c } = await service().from('cases').select('link_status').eq('id', data.case_id).single();
    expect(c.link_status).toBe('待確認');
    expect((await staff.rpc('confirm_case', { p_case: data.case_id, p_called: true, p_chart: 'MR-00123', p_admit: futureDate() })).error).toBeNull();
  });
});

describe('報告 7、8：同意書簽署人、緊急聯絡人', () => {
  let cid;
  beforeAll(async () => {
    cid = (await apply()).data.case_id;
    await service().from('cases').update({ link_status: '已確認', confirmed_at: new Date().toISOString() }).eq('id', cid);
  });
  it('簽署人「12」擋下，「王小明」可以', async () => {
    const sign = name => fam.rpc('sign_consent', { p_case: cid, p_signer: '本人', p_signer_name: name, p_agree: true, p_photo: false, p_emergency: false });
    fmt(await sign('12'));
    expect((await sign('王小明')).error).toBeNull();
  });
  it('電話「--------」「12345678」擋下；手機、市話含區碼與分機可以', async () => {
    const save = phone => fam.rpc('save_contacts', { p_case: cid, p_contacts: [{ name: '林小明', rel: '兒子', phone }] });
    fmt(await save('--------'));
    fmt(await save('12345678'));
    expect((await save('0912-345-678')).error).toBeNull();
    expect((await save('02-2345-6789#123')).error).toBeNull();
    expect((await save('(07) 123-4567')).error).toBeNull();
  });
});

describe('報告 13：參訪', () => {
  it('不需要參訪卻選已完成、新預約在過去：擋下；預約今天以後可以', async () => {
    const { data } = await apply();
    const visit = (needed, status, date) => staff.rpc('save_visit', { p_case: data.case_id, p_needed: needed, p_status: status, p_date: date, p_time: null,
      p_note: '', p_dep_app: '未確認', p_dep_status: '未確認', p_dep_note: '' });
    expect((await visit('不需要', '已完成', null)).error?.message).toMatch(/不需要參訪/);
    expect((await visit('需要', '已預約', '2001-01-01')).error?.message).toMatch(/不能早於今天/);
    expect((await visit('需要', '已預約', futureDate(5))).error).toBeNull();
  });
});

describe('報告 12：機構設定', () => {
  it('機構名稱空白、電話亂填：資料庫擋下（不會真的改到設定）', async () => {
    const svc = service();
    fmt(await svc.from('org_settings').update({ name: '  ' }).eq('id', 1));
    fmt(await svc.from('org_settings').update({ phone: '--------' }).eq('id', 1));
    const { data } = await svc.from('org_settings').select('name, phone').eq('id', 1).single();
    expect(data.name.trim()).not.toBe('');
  });
});
