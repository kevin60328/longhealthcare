/* 補測：前端有呼叫、但之前沒有被自動化測試直接呼叫的 11 個 RPC（2026/12/05 程式碼審查 QA-2）。
 * 每個都測「誰可以呼叫、誰會被擋」；會改自己帳號資料的（通知已讀、通知 Email、手機、登入時間、改密碼）
 * 用測試中建立的暫時帳號，測完刪除，不改種子帳號。不會改到種子案件的資料：
 *   會寫案件資料的 RPC（dx_resync、close_request_fix、resend_apply_mail）只測被擋下或在權限檢查之後就因狀態不符停下的情況。 */
import { describe, it, expect, beforeAll, afterAll } from 'vitest';
import { createClient } from '@supabase/supabase-js';
import { as, anon, service, URL, ANON } from './helpers.js';

const PW = 'T-' + crypto.randomUUID();
let tmp, tmpId, TA, docTA;
const code = r => r.error?.code;

beforeAll(async () => {
  const email = `rls-rpc-${Date.now()}@example.com`;
  const { data, error } = await service().auth.admin.createUser({ email, password: PW, email_confirm: true, user_metadata: { name: 'RPC 測試', phone: '0912-000-321', want: 'family' } });
  if (error) throw error;
  tmpId = data.user.id;
  tmp = createClient(URL, ANON, { auth: { persistSession: false, autoRefreshToken: false } });
  const s = await tmp.auth.signInWithPassword({ email, password: PW }); if (s.error) throw s.error;
  TA = (await service().from('cases').select('id').eq('no', 'T-A').single()).data.id;
  docTA = (await service().from('documents').select('id').eq('case_id', TA).eq('key', 'summary').single()).data.id;
});
afterAll(async () => { if (tmpId){ await service().from('audit_logs').delete().eq('actor', tmpId); await service().auth.admin.deleteUser(tmpId); } });

describe('自己帳號的設定（暫時帳號）', () => {
  it('update_my_phone：格式錯擋下；正確時存成標準格式；未登入擋下', async () => {
    expect(code(await tmp.rpc('update_my_phone', { p_phone: '123' }))).toBe('23514');
    expect((await tmp.rpc('update_my_phone', { p_phone: '0912345678' })).error).toBeNull();
    expect((await service().from('profiles').select('phone').eq('id', tmpId).single()).data.phone).toMatch(/^09\d{2}-?\d{3}-?\d{3}$/);
    expect((await anon().rpc('update_my_phone', { p_phone: '0912345678' })).error).not.toBeNull();
  });
  it('set_notify_email：格式錯擋下；正確才儲存；未登入擋下', async () => {
    expect(code(await tmp.rpc('set_notify_email', { p_email: 'bad@' }))).toBe('23514');
    expect((await tmp.rpc('set_notify_email', { p_email: 'rpc-notify@example.com' })).error).toBeNull();
    expect((await service().from('profiles').select('notify_email').eq('id', tmpId).single()).data.notify_email).toBe('rpc-notify@example.com');
    expect((await anon().rpc('set_notify_email', { p_email: 'x@example.com' })).error).not.toBeNull();
  });
  it('mark_notices_read：只把自己的未讀通知標為已讀', async () => {
    const other = (await service().from('notices').select('id, read_at').is('read_at', null).neq('to', tmpId).limit(1)).data[0];
    const n = (await service().from('notices').insert({ case_id: TA, to: tmpId, text: 'RPC 測試通知' }).select('id').single()).data;
    const r = await tmp.rpc('mark_notices_read');
    expect(r.error).toBeNull(); expect(r.data).toBe(1);
    expect((await service().from('notices').select('read_at').eq('id', n.id).single()).data.read_at).not.toBeNull();
    if (other) expect((await service().from('notices').select('read_at').eq('id', other.id).single()).data.read_at).toBeNull();   // 別人的不受影響
    await service().from('notices').delete().eq('id', n.id);
    expect((await anon().rpc('mark_notices_read')).error).not.toBeNull();
  });
  it('record_login：記錄最後登入時間；未登入擋下', async () => {
    expect((await tmp.rpc('record_login')).error).toBeNull();
    expect((await service().from('profiles').select('last_login_at').eq('id', tmpId).single()).data.last_login_at).not.toBeNull();
    expect((await anon().rpc('record_login')).error).not.toBeNull();
  });
  it('password_changed：取消「必須改密碼」並留下操作紀錄；未登入擋下', async () => {
    await service().from('profiles').update({ must_change_password: true }).eq('id', tmpId);
    expect((await tmp.rpc('password_changed')).error).toBeNull();
    expect((await service().from('profiles').select('must_change_password').eq('id', tmpId).single()).data.must_change_password).toBe(false);
    expect((await service().from('audit_logs').select('action').eq('actor', tmpId).like('action', '%修改密碼%')).data.length).toBe(1);
    expect((await anon().rpc('password_changed')).error).not.toBeNull();
  });
});

describe('角色權限', () => {
  it('case_cards：只有承辦護理師可以看摘要卡內容', async () => {
    expect((await (await as('nurse@example.com')).rpc('case_cards', { p_case: TA })).error).toBeNull();
    expect(code(await (await as('nurse2@example.com')).rpc('case_cards', { p_case: TA }))).toBe('42501');
    expect(code(await (await as('family3@example.com')).rpc('case_cards', { p_case: TA }))).toBe('42501');
    expect(code(await (await as('staff@example.com')).rpc('case_cards', { p_case: TA }))).toBe('42501');
  });
  it('my_care_residents：照服員看得到開放給自己的住民；其他角色是空的；未登入擋下', async () => {
    const care = await (await as('care@example.com')).rpc('my_care_residents');
    expect(care.error).toBeNull(); expect(Array.isArray(care.data)).toBe(true);
    const fam = await (await as('family3@example.com')).rpc('my_care_residents');
    expect(fam.error).toBeNull(); expect(fam.data || []).toEqual([]);
    expect((await anon().rpc('my_care_residents')).error).not.toBeNull();
  });
  it('conflict_note：登入後可讀說明文字；未登入擋下', async () => {
    const r = await (await as('staff@example.com')).rpc('conflict_note');
    expect(r.error).toBeNull(); expect(typeof r.data).toBe('string');
    expect((await anon().rpc('conflict_note')).error).not.toBeNull();
  });
  it('dx_resync：申請人、非承辦護理師、未登入都擋下', async () => {
    expect((await (await as('family3@example.com')).rpc('dx_resync', { p_case: TA })).error).not.toBeNull();
    expect((await (await as('nurse2@example.com')).rpc('dx_resync', { p_case: TA })).error).not.toBeNull();
    expect((await anon().rpc('dx_resync', { p_case: TA })).error).not.toBeNull();
  });
  it('close_request_fix：申請人、非承辦護理師擋下（42501）；行政通過權限檢查，因沒有待關閉的補件而停下', async () => {
    expect(code(await (await as('family3@example.com')).rpc('close_request_fix', { p_doc: docTA }))).toBe('42501');
    expect(code(await (await as('nurse2@example.com')).rpc('close_request_fix', { p_doc: docTA }))).toBe('42501');
    const st = await (await as('staff@example.com')).rpc('close_request_fix', { p_doc: docTA });
    expect(code(st)).not.toBe('42501');
    expect((await anon().rpc('close_request_fix', { p_doc: docTA })).error).not.toBeNull();
  });
  it('resend_apply_mail：不能替別人的案件重寄；未登入擋下', async () => {
    expect((await (await as('family@example.com')).rpc('resend_apply_mail', { p_case: TA })).error).not.toBeNull();   // T-A 是 family3 的案件
    expect((await tmp.rpc('resend_apply_mail', { p_case: TA })).error).not.toBeNull();
    expect((await anon().rpc('resend_apply_mail', { p_case: TA })).error).not.toBeNull();
  });
});
