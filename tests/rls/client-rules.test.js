/* 客戶規則（2026/12/12，migrations/…000046）：角色情境測試報告「請客戶決定的規則」照建議做的資料庫端回歸測試。
 * 繞過畫面直接呼叫資料庫，確認規則不只靠畫面檢查（畫面端的日期與年齡規則另有單元測試 tests/unit/apply-rules.test.js）。
 *   報告 3  可收年齡 18～120 歲
 *   報告 4  預計入住日 7 天後～6 個月內
 *   報告 6  姓名至少 2 個字、要有中文或英文字（預計入住者、緊急聯絡人、帳號）
 *   報告 9  行政修改預計入住日不能早於今天
 *   報告 16 按「我不同意」後可以改回同意（案件重新開啟，操作紀錄保留）
 *   報告 20 延長保存最長 10 年（只測「被擋下」，不會真的新增延長保存）
 * 只用暫時帳號（e2e-cr-…@example.com），建立的資料在測試結束時由 tests/vitest-cleanup.js 清除。 */
import { describe, it, expect, beforeAll } from 'vitest';
import { createClient } from '@supabase/supabase-js';
import { as, service, URL as SB_URL, ANON, futureDate } from './helpers.js';

const PW = 'T-' + crypto.randomUUID();
let seq = 0;
const nid = () => 'X1' + String(Date.now() * 10 + (++seq)).slice(-8);
const fmt = r => { expect(r.error?.code).toBe('23514'); expect(r.error?.message).toMatch(/_fmt"/); };
/* 台灣今天往前推 n 年的日期（+d 天） */
const yearsAgo = (n, d = 0) => { const t = new Date(Date.now() + 8 * 3600e3); t.setUTCFullYear(t.getUTCFullYear() - n); t.setUTCDate(t.getUTCDate() + d); return t.toISOString().slice(0, 10); };
let fam, fam2, staff, admin;

async function tempFamily(){
  const email = `e2e-cr-${Date.now()}-${++seq}@example.com`;
  const { error } = await service().auth.admin.createUser({ email, password: PW, email_confirm: true,
    user_metadata: { name: '規則測試家屬' + seq, phone: '0916' + String(100000 + seq * 17).slice(-6), want: 'family' } });
  if (error) throw error;
  const db = createClient(SB_URL, ANON, { auth: { persistSession: false, autoRefreshToken: false } });
  const s = await db.auth.signInWithPassword({ email, password: PW }); if (s.error) throw s.error;
  return db;
}
const apply = (db, x = {}) => db.rpc('create_application', { p_token: 'cr-' + Date.now() + '-' + (++seq), p_name: '規則測試住民', p_nid: nid(),
  p_birth: '1940-01-02', p_relation: '兒子', p_hospital: '', p_admit: futureDate(), ...x });

beforeAll(async () => {
  [fam, fam2, staff, admin] = await Promise.all([tempFamily(), tempFamily(), as('staff@example.com'), as('admin@example.com')]);
}, 60000);

describe('報告 3、4：年齡與預計入住日', () => {
  it('未滿 18 歲、超過 120 歲擋下；18 歲與 120 歲可以', async () => {
    expect((await apply(fam, { p_birth: yearsAgo(18, 1) })).error?.message).toMatch(/未滿 18 歲/);
    expect((await apply(fam, { p_birth: yearsAgo(121) })).error?.message).toMatch(/超過 120 歲/);
    expect((await apply(fam, { p_birth: yearsAgo(121, 1) })).error).toBeNull();
    expect((await apply(fam, { p_birth: yearsAgo(18) })).error).toBeNull();
  });
  it('入住日不到 7 天、超過 6 個月擋下；7 天後可以', async () => {
    expect((await apply(fam, { p_admit: futureDate(6) })).error?.message).toMatch(/最早是 7 天後/);
    expect((await apply(fam, { p_admit: futureDate(200) })).error?.message).toMatch(/最遠是 6 個月內/);
    expect((await apply(fam, { p_admit: futureDate(7) })).error).toBeNull();
  });
});

describe('報告 6：姓名', () => {
  it('預計入住者姓名「12」「王」擋下', async () => {
    expect((await apply(fam, { p_name: '12' })).error?.message).toMatch(/至少 2 個字/);
    expect((await apply(fam, { p_name: '王' })).error?.message).toMatch(/至少 2 個字/);
  });
  it('緊急聯絡人姓名「1」存不進去', async () => {
    const { data } = await apply(fam);
    fmt(await fam.rpc('save_contacts', { p_case: data.case_id, p_contacts: [{ name: '王大明', rel: '兒子', phone: '0912345678' }, { name: '1', rel: '朋友', phone: '0912345679' }] }));
    expect((await fam.rpc('save_contacts', { p_case: data.case_id, p_contacts: [{ name: 'Mary Lin', rel: '朋友', phone: '0912345678' }] })).error).toBeNull();
  });
  it('註冊姓名「12」：帳號建立不成功', async () => {
    const r = await service().auth.admin.createUser({ email: `e2e-cr-bad-${Date.now()}@example.com`, password: PW, email_confirm: true,
      user_metadata: { name: '12', phone: '0912000777', want: 'family' } });
    if (r.data?.user) await service().auth.admin.deleteUser(r.data.user.id);     // 萬一沒擋下，也不要留下帳號
    expect(r.error).not.toBeNull();
  });
});

describe('報告 9：行政修改預計入住日', () => {
  it('改成過去的日期擋下；改成未來可以', async () => {
    const { data } = await apply(fam);
    expect((await staff.rpc('confirm_case', { p_case: data.case_id, p_called: true, p_chart: '', p_admit: futureDate() })).error).toBeNull();
    expect((await staff.rpc('update_admit', { p_case: data.case_id, p_date: futureDate(-1), p_expired: [] })).error?.message).toMatch(/不能早於今天/);
    expect((await staff.rpc('update_admit', { p_case: data.case_id, p_date: futureDate(40), p_expired: [] })).error).toBeNull();
  });
});

describe('報告 16：不同意後改回同意', () => {
  let cid;
  beforeAll(async () => {
    const { data } = await apply(fam); cid = data.case_id;
    expect((await staff.rpc('confirm_case', { p_case: cid, p_called: true, p_chart: '', p_admit: futureDate() })).error).toBeNull();
    expect((await fam.rpc('decline_consent', { p_case: cid })).error).toBeNull();
  });
  it('別人的申請不能改回', async () => {
    expect((await fam2.rpc('reopen_declined', { p_case: cid })).error).not.toBeNull();
    expect((await staff.rpc('reopen_declined', { p_case: cid })).error).not.toBeNull();
  });
  it('報告 20：延長保存超過 10 年、期限是今天、「其他」沒填說明都擋下（000046、000047）', async () => {
    const t = new Date(Date.now() + 8 * 3600e3); t.setUTCFullYear(t.getUTCFullYear() + 10); t.setUTCDate(t.getUTCDate() + 1);
    const hold = (x) => admin.rpc('add_retention_hold', { p_case: cid, p_type: '爭議處理中', p_note: '', p_until: futureDate(30), ...x });
    expect((await hold({ p_until: t.toISOString().slice(0, 10) })).error?.message).toMatch(/最長 10 年/);
    expect((await hold({ p_until: futureDate(0) })).error?.message).toMatch(/至少要到明天/);
    expect((await hold({ p_type: '其他', p_note: '  ' })).error?.message).toMatch(/請填寫說明/);
  });
  it('本人改回：案件重新開啟、留下紀錄，之後可以簽署同意書；不能再改第二次', async () => {
    expect((await fam.rpc('reopen_declined', { p_case: cid })).error).toBeNull();
    const { data: c } = await service().from('cases').select('closed_at, closed_type').eq('id', cid).single();
    expect(c).toEqual({ closed_at: null, closed_type: null });
    const { data: logs } = await service().from('audit_logs').select('action').eq('case_id', cid);
    expect(logs.map(l => l.action).join('\n')).toMatch(/不同意[\s\S]*改回同意|改回同意[\s\S]*不同意/);
    expect((await fam.rpc('reopen_declined', { p_case: cid })).error?.message).toMatch(/不能改回同意/);
    expect((await fam.rpc('sign_consent', { p_case: cid, p_signer: '本人', p_signer_name: '規則測試住民', p_agree: true, p_photo: false, p_emergency: false })).error).toBeNull();
  });
});
